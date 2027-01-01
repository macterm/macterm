import Foundation
import GhosttyKit
@testable import Macterm
import Testing

/// Pins the `macterm-overrides.conf` wire contract with libghostty — most
/// importantly the fork's `background-default-transparent` key (patch 0004),
/// which is what lets `background-opacity` carry the real window opacity
/// without double-tinting. If these lines drift, translucency breaks in ways
/// that only show up visually.
@MainActor
struct MactermConfigTests {
    // MARK: - defaultsBody: Macterm's defaults for the ghostty keys it applies

    /// The folders of a new tab and a new split are settings now
    /// (`TerminalBehavior`), lines of the overrides, so the defaults layer
    /// does not have them.
    @Test
    func the_folder_keys_are_not_defaults() {
        #expect(!MactermConfig.defaultsBody.contains("tab-inherit-working-directory"))
        #expect(!MactermConfig.defaultsBody.contains("split-inherit-working-directory"))
    }

    /// Secure input at a password prompt stays on; only ghostty's lock badge
    /// is off.
    @Test
    func secure_input_badge_is_off_by_default() {
        #expect(MactermConfig.defaultsBody.contains("macos-secure-input-indication = false\n"))
        #expect(!MactermConfig.defaultsBody.contains("macos-auto-secure-input"))
    }

    /// Cell backgrounds that a program paints follow the window opacity, so a
    /// translucent window stays translucent inside a TUI.
    @Test
    func painted_cell_backgrounds_follow_window_opacity_by_default() {
        #expect(MactermConfig.defaultsBody.contains("background-opacity-cells = true\n"))
    }

    /// Macterm's notification, scrollback and paste defaults.
    /// `no-bell` is needed: ghostty's flags start with `bell` on.
    @Test
    func notification_scrollback_and_paste_defaults() {
        for line in [
            "desktop-notifications = true",
            "notify-on-command-finish = unfocused",
            "notify-on-command-finish-action = no-bell,notify",
            "scrollback-limit-bytes = 500000000",
            "clipboard-paste-protection = false",
        ] {
            #expect(MactermConfig.defaultsBody.contains("\(line)\n"), "missing: \(line)")
        }
    }

    /// libghostty takes each default line, so no key is unknown or renamed
    /// and no value is bad.
    @Test
    func libghostty_reads_every_default_with_no_diagnostic() throws {
        let file = TestRunFolder.url
            .appendingPathComponent("macterm-defaults-\(UUID().uuidString).conf")
        try MactermConfig.defaultsBody.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let config = try #require(ghostty_config_new())
        defer { ghostty_config_free(config) }
        ghostty_config_load_file(config, file.path)
        ghostty_config_finalize(config)
        #expect(ghostty_config_diagnostics_count(config) == 0)
    }

    /// Macterm loads its own files only.
    @Test
    func no_code_loads_the_files_of_ghostty() throws {
        let body = MactermConfig.defaultsBody + MactermConfig.overridesBody(windowOpacity: 1, shimDirectory: "/x")
        #expect(!body.contains("config-file"))
        #expect(!body.contains("config-default-files"))
        let sources = try ["Macterm/Ghostty/GhosttyApp.swift", "Macterm/Config/MactermConfig.swift"].map { path in
            try String(contentsOf: Self.repository.appendingPathComponent(path), encoding: .utf8)
                .split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
        }
        for name in ["ghostty_config_load_default_files", "ghostty_config_load_recursive_files", "ghostty_config_open_path"] {
            #expect(!sources.contains { $0.contains(name) }, "\(name)")
        }
    }

    /// libghostty looks for a theme name in the folder of Ghostty first, and a
    /// theme file there can set any key. It opens an absolute path as it
    /// is. A test cannot make that folder: libghostty keeps the environment of
    /// its start.
    @Test(arguments: ["Dracula", "Not Here", ".hidden", "", "../Dracula", "/not/here"])
    func libghostty_gets_a_path_for_each_theme(name: String) throws {
        let root = TestRunFolder.url.appendingPathComponent("theme-paths-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let copies = root.appendingPathComponent("copies")
        // A file has the place of the folder in the second one, so no copy
        // can be written.
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let noFolder = root.appendingPathComponent("file")
        try Data().write(to: noFolder)
        var settings = TerminalSettings.defaults
        settings.lightTheme = name
        settings.darkTheme = name
        for folder in [copies, noFolder] {
            let files = TerminalThemeFiles(directories: TerminalThemeCatalog.directories, copies: folder)
            let shown = settings.onThisMac().withThemeFiles(files)
            for path in [shown.lightTheme, shown.darkTheme] {
                #expect(path.hasPrefix("/") && FileManager.default.fileExists(atPath: path), "\(path)")
            }
        }
    }

    private static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Scrolling is libghostty's on every path (the #102 accumulator is gone),
    /// so `mouse-scroll-multiplier` keeps ghostty's own default — and
    /// `macos-shortcuts` defaults to `ask` in both. A pin would be noise.
    @Test
    func keys_that_share_ghosttys_default_are_not_pinned() {
        #expect(!MactermConfig.defaultsBody.contains("mouse-scroll-multiplier"))
        #expect(!MactermConfig.defaultsBody.contains("macos-shortcuts"))
    }

    /// No line sets the dim of an unfocused split (issue 1575), so a pin that
    /// changes ghostty's default fails here.
    @Test
    func an_unfocused_split_dims_with_ghosttys_default() throws {
        #expect(!MactermConfig.defaultsBody.contains("unfocused-split-opacity"))
        #expect(!TerminalBehavior.defaults.overrideLines.contains { $0.contains("unfocused-split-opacity") })
        let config = try #require(ghostty_config_new())
        defer { ghostty_config_free(config) }
        ghostty_config_finalize(config)
        #expect(GhosttyConfigKey.double("unfocused-split-opacity").read(from: config) == 0.7)
    }

    // MARK: - overridesBody: the translucency contract

    @Test
    func never_paints_default_background() {
        let body = MactermConfig.overridesBody(windowOpacity: 1.0, shimDirectory: "/tmp/shim")
        #expect(body.contains("background-default-transparent = true"))
    }

    @Test
    func window_opacity_is_the_real_background_opacity() {
        let body = MactermConfig.overridesBody(windowOpacity: 0.85, shimDirectory: "/tmp/shim")
        #expect(body.contains("background-opacity = 0.85"))
    }

    @Test
    func full_opacity_is_written_as_one_not_the_old_zero_pin() {
        // The pre-fork contract pinned `background-opacity = 0`, which
        // `background-opacity-cells` multiplies into every painted cell —
        // turning them invisible. The pin must never resurface.
        let body = MactermConfig.overridesBody(windowOpacity: 1.0, shimDirectory: "/tmp/shim")
        #expect(body.contains("background-opacity = 1.0"))
        #expect(!body.contains("background-opacity = 0\n"))
    }

    @Test
    func ghostty_blur_stays_off() {
        // Macterm calls the CGS blur SPI itself; ghostty's blur would
        // compose on top of it.
        let body = MactermConfig.overridesBody(windowOpacity: 0.5, shimDirectory: "/tmp/shim")
        #expect(body.contains("background-blur = 0"))
    }

    // MARK: - overridesBody: ssh shim plumbing

    @Test
    func shim_directory_feeds_ghostty_bin_dir_and_the_ssh_features_are_off() {
        let body = MactermConfig.overridesBody(windowOpacity: 1.0, shimDirectory: "/tmp/shim")
        #expect(body.contains("env = GHOSTTY_BIN_DIR=/tmp/shim"))
        #expect(body.contains("shell-integration-features = no-path,cursor\n"))
        #expect(!body.contains("no-ssh-env"))
    }

    /// The cursor shape setting owns the `cursor` flag: a chosen shape turns
    /// the prompt's bar off.
    @Test
    func the_cursor_shape_owns_the_cursor_flag() {
        var behavior = TerminalBehavior.defaults
        behavior.cursorShape = .underline
        let chosen = MactermConfig.overridesBody(windowOpacity: 1.0, shimDirectory: "/tmp/shim", behavior: behavior)
        #expect(chosen.contains("shell-integration-features = no-path,no-cursor\n"))
        #expect(chosen.contains("cursor-style = \"underline\"\n"))
    }

    // MARK: - overridesBody: animations

    @Test
    func smooth_scrolling_is_the_fork_key() {
        let body = MactermConfig.overridesBody(
            windowOpacity: 1.0, shimDirectory: "/tmp/shim",
            animations: .init(smoothScrolling: true)
        )
        #expect(body.contains("smooth-scroll = true\n"))
        #expect(!body.contains("custom-shader"))
    }

    @Test
    func snap_to_whole_row_is_the_forks_rows_mode_of_smooth_scrolling() {
        let body = MactermConfig.overridesBody(
            windowOpacity: 1.0, shimDirectory: "/tmp/shim",
            animations: .init(smoothScrolling: true, smoothScrollRows: true)
        )
        #expect(body.contains("smooth-scroll = true\n"))
        #expect(body.contains("smooth-scroll-rows = true\n"))
        // Pixel smooth scrolling alone writes no rows key.
        let pixels = MactermConfig.overridesBody(
            windowOpacity: 1.0, shimDirectory: "/tmp/shim",
            animations: .init(smoothScrolling: true)
        )
        #expect(!pixels.contains("smooth-scroll-rows"))
    }

    @Test
    func snap_to_whole_row_without_smooth_scrolling_writes_nothing() {
        let body = MactermConfig.overridesBody(
            windowOpacity: 1.0, shimDirectory: "/tmp/shim",
            animations: .init(smoothScrolling: false, smoothScrollRows: true)
        )
        #expect(!body.contains("smooth-scroll"))
    }

    @Test
    func smooth_scrolling_off_writes_no_key() {
        let body = MactermConfig.overridesBody(windowOpacity: 1.0, shimDirectory: "/tmp/shim")
        #expect(!body.contains("smooth-scroll"))
    }

    @Test
    func cursor_effects_off_emit_nothing() {
        let body = MactermConfig.overridesBody(
            windowOpacity: 1.0, shimDirectory: "/tmp/shim",
            animations: .init(smoothCursor: false, trail: false)
        )
        #expect(!body.contains("smooth-cursor"))
        #expect(!body.contains("cursor-trail"))
        #expect(!body.contains("custom-shader"))
        #expect(!body.contains("cursor-opacity"))
    }

    @Test
    func smooth_cursor_is_the_forks_key_and_touches_no_shader_or_opacity() {
        let body = MactermConfig.overridesBody(
            windowOpacity: 1.0, shimDirectory: "/tmp/shim",
            animations: .init(smoothCursor: true, trail: false)
        )
        #expect(body.contains("smooth-cursor = true\n"))
        #expect(!body.contains("cursor-trail"))
        #expect(!body.contains("custom-shader"))
        #expect(!body.contains("cursor-opacity"))
    }

    @Test
    func cursor_trail_is_the_forks_key_with_or_without_the_glide() {
        let both = MactermConfig.overridesBody(
            windowOpacity: 1.0, shimDirectory: "/tmp/shim",
            animations: .init(smoothCursor: true, trail: true)
        )
        #expect(both.contains("smooth-cursor = true\ncursor-trail = true\n"))
        let alone = MactermConfig.overridesBody(
            windowOpacity: 1.0, shimDirectory: "/tmp/shim",
            animations: .init(smoothCursor: false, trail: true)
        )
        #expect(alone.contains("cursor-trail = true\n"))
        #expect(!alone.contains("smooth-cursor"))
        #expect(!alone.contains("custom-shader"))
    }

    @Test
    func cursor_morph_is_the_forks_mode_of_smooth_cursor() {
        let both = MactermConfig.overridesBody(
            windowOpacity: 1.0, shimDirectory: "/tmp/shim",
            animations: .init(smoothCursor: true, cursorMorph: true)
        )
        #expect(both.contains("smooth-cursor = true\ncursor-morph = true\n"))
        // The glide alone writes no morph key.
        let glide = MactermConfig.overridesBody(
            windowOpacity: 1.0, shimDirectory: "/tmp/shim",
            animations: .init(smoothCursor: true)
        )
        #expect(!glide.contains("cursor-morph"))
    }

    @Test
    func cursor_morph_without_smooth_cursor_writes_nothing() {
        let body = MactermConfig.overridesBody(
            windowOpacity: 1.0, shimDirectory: "/tmp/shim",
            animations: .init(smoothCursor: false, cursorMorph: true, trail: true)
        )
        #expect(!body.contains("cursor-morph"))
        #expect(!body.contains("smooth-cursor"))
    }
}
