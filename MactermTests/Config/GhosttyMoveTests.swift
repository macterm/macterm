import Foundation
import GhosttyKit
@testable import Macterm
import Testing

/// The one-time move of the Ghostty config (issue 1432). Every config is
/// made up and is in a temporary folder.
@MainActor
struct GhosttyMoveTests {
    /// The folders of one user.
    private struct Home {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-tests-move-\(UUID().uuidString)", isDirectory: true)
        let defaults = IsolatedDefaults.make()

        var ghostty: URL { folder.appendingPathComponent("xdg/ghostty", isDirectory: true) }
        var appSupport: URL { folder.appendingPathComponent("app-support", isDirectory: true) }
        var ownThemes: URL { folder.appendingPathComponent("macterm/themes", isDirectory: true) }
        var record: URL { folder.appendingPathComponent("data/ghostty-move.json") }
        var location: SettingsFileLocation {
            SettingsFileLocation(
                file: folder.appendingPathComponent("macterm/settings.yaml"),
                lastGood: folder.appendingPathComponent("data/last-good.yaml")
            )
        }

        init() throws {
            for folder in [ghostty, appSupport, location.file.deletingLastPathComponent(), record.deletingLastPathComponent()] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
        }

        func write(_ text: String, to path: String) throws {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }

        func read(_ path: String) -> String? {
            try? String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)
        }

        var settings: String { read("macterm/settings.yaml") ?? "" }

        @MainActor
        func launch() -> Preferences {
            let preferences = Preferences(defaults: defaults, location: location)
            preferences.reloadConfig = {}
            preferences.keybinds.didChange = {}
            return preferences
        }

        @MainActor
        func run(
            _ preferences: Preferences, customPaths: [String] = [], loadsDefaultFiles: Bool = true, bundled: String? = nil
        ) -> GhosttyMoveRun {
            GhosttyMoveRun(
                source: GhosttyConfigSource(
                    selection: GhosttyConfigSelection(loadsDefaultFiles: loadsDefaultFiles, customPaths: customPaths),
                    applicationSupportConfigDirectory: appSupport.path,
                    xdgConfigDirectory: ghostty.path
                ),
                preferences: preferences,
                themes: GhosttyMoveThemes(
                    userDirectory: ghostty.appendingPathComponent("themes").path,
                    bundledDirectory: bundled ?? folder.appendingPathComponent("bundle").path,
                    ownDirectory: ownThemes.path,
                    rejectedLines: GhosttyMoveLine.rejectedLines
                ),
                record: record
            )
        }

        func remove() {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// A move of one config file, with the themes `Day` and `Night` in the
    /// bundle.
    private func move(_ text: String, in home: Home) throws -> GhosttyMoveRecord {
        try home.write("background = #ffffff\npalette = 0=#101010\n", to: "bundle/Day")
        try home.write("background = #000000\n", to: "bundle/Night")
        try home.write("background = #111111\n", to: "bundle/eyesclosed")
        try home.write(text, to: "xdg/ghostty/config")
        return home.run(home.launch()).runOnce()
    }

    /// The lines of `settings.yaml` after its version.
    private func settingLines(_ home: Home) -> [String] {
        home.settings.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.hasPrefix("#") && !$0.hasPrefix("version") && !$0.hasSuffix(":") }
    }

    private struct Entry: Equatable, CustomStringConvertible {
        var line: Int?
        var key: String?
        var value: String?
        var reason: GhosttyMoveItem.Reason

        init(_ line: Int?, _ key: String?, _ value: String?, _ reason: GhosttyMoveItem.Reason) {
            (self.line, self.key, self.value, self.reason) = (line, key, value, reason)
        }

        init(_ item: GhosttyMoveItem) {
            self.init(item.line, item.key, item.value, item.reason)
        }

        var description: String { "\(line ?? 0) \(key ?? "-") = \(value ?? "-") \(reason)" }
    }

    // MARK: - What goes over

    @Test
    func each_line_with_a_setting_goes_into_the_settings_file() throws {
        let home = try Home()
        defer { home.remove() }
        let record = try move("""
        # A comment
        theme = light:Day,dark:Night
        font-family = "Menlo"
        font-family = Apple SD Gothic Neo
        font-family-bold = Monaco
        font-size = 14.5
        window-padding-x = 4,8
        window-padding-y = 6
        confirm-close-surface = always
        cursor-style = bar
        cursor-style-blink = false
        macos-option-as-alt = left
        bell-features = system,no-attention
        unfocused-split-opacity = 1
        tab-inherit-working-directory = true
        split-inherit-working-directory = false
        copy-on-select = false
        mouse-scroll-multiplier = precision:2
        mouse-scroll-multiplier = discrete:5
        adjust-cell-height = 20%
        font-feature = -calt
        focus-follows-mouse = true
        window-colorspace = display-p3
        smooth-cursor = true
        cursor-trail
        """, in: home)
        #expect(record.outcome == .done)
        #expect(record.items.isEmpty)
        #expect(settingLines(home) == [
            "confirm-close: always", "light-theme: Day", "dark-theme: Night", "font-family: [Menlo, Apple SD Gothic Neo]",
            "font-family-bold: Monaco", "font-size: 14.5", "padding-x: \"4,8\"", "padding-y: 6", "cursor-shape: bar",
            "cursor-blink: false", "option-as-alt: left", "bell: [sound]", "dim-unfocused-splits: false", "new-tab-folder: pane",
            "new-split-folder: project", "copy-on-select: false", "trackpad-speed: 2", "mouse-wheel-speed: 5", "line-height: 120",
            "font-ligatures: false", "focus-follows-mouse: true", "display-p3-colors: true", "smooth-cursor: true",
            "cursor-trail: true",
        ])
        #expect(home.launch().terminalSettings.onlyInFile.fallbackFonts == ["Apple SD Gothic Neo"])
    }

    @Test
    func a_later_line_wins_and_an_empty_value_is_a_reset() throws {
        let home = try Home()
        defer { home.remove() }
        let record = try move("""
        font-size = 10
        font-size = 20
        font-family = Monaco
        font-family =
        font-family = Menlo
        window-padding-x = 30
        window-padding-x =
        keybind = ctrl+a=new_tab
        keybind =
        term = old
        term =
        """, in: home)
        #expect(settingLines(home) == ["font-family: Menlo", "font-size: 20"])
        #expect(record.items.isEmpty)
    }

    /// One theme name gives both sides. A pair can have its sides in any
    /// order, with spaces and quotes.
    @Test(arguments: [
        ("Day", "Day", "Day"),
        ("light:Day,dark:Night", "Day", "Night"),
        ("dark: \"Night\" , light: Day", "Day", "Night"),
        ("light:Paper Crane: Ink,dark:Night", "Paper Crane: Ink", "Night"),
    ])
    func a_theme_value_has_two_sides(value: String, light: String, dark: String) {
        #expect(GhosttyMove.themeSides(value) == ThemeResolver.Sides(light: light, dark: dark))
    }

    @Test(arguments: ["light:Day", "Day,Night", "", "a=b"])
    func a_value_that_is_no_pair_has_no_sides(value: String) {
        #expect(GhosttyMove.themeSides(value) == nil)
    }

    // MARK: - The files

    @Test
    func the_files_and_their_includes_load_in_ghosttys_order() throws {
        let home = try Home()
        defer { home.remove() }
        try home.write("font-size = 11\nconfig-file = more/fonts\nconfig-file = ?gone", to: "xdg/ghostty/config.ghostty")
        try home.write("font-size = 12", to: "app-support/config")
        try home.write("font-size = 13\nconfig-file = missing", to: "custom")
        try home.write("font-size = 14\r\nfont-family = Menlo\r\nenv = A=b\r\n", to: "xdg/ghostty/more/fonts")
        let custom = home.folder.appendingPathComponent("custom").path
        let gone = home.folder.appendingPathComponent("not-there").path
        let record = home.run(home.launch(), customPaths: [custom, gone]).runOnce()
        #expect(settingLines(home) == ["font-family: Menlo", "font-size: 14"])
        #expect(record.items.map { ($0.file as NSString).lastPathComponent } == ["not-there", "fonts", "missing"])
        #expect(record.items.map(\.reason) == [.fileNotRead, .noSetting, .fileNotRead])
        #expect(record.items.map(\.line) == [nil, 3, nil])
    }

    @Test
    func the_default_files_do_not_load_when_the_user_turned_them_off() throws {
        let home = try Home()
        defer { home.remove() }
        try home.write("font-size = 11", to: "xdg/ghostty/config")
        let record = home.run(home.launch(), loadsDefaultFiles: false).runOnce()
        #expect(settingLines(home).isEmpty)
        #expect(!record.hasNews)
    }

    @Test
    func the_move_changes_and_makes_no_file_of_ghostty() throws {
        let home = try Home()
        defer { home.remove() }
        #expect(!home.run(home.launch()).runOnce().hasNews)
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.ghostty.path).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.appSupport.path).isEmpty)

        let other = try Home()
        defer { other.remove() }
        let text = "theme = Day\nbackground = #222222\nfont-size = 9\n"
        _ = try move(text, in: other)
        #expect(other.read("xdg/ghostty/config") == text)
        #expect(try FileManager.default.contentsOfDirectory(atPath: other.ghostty.path) == ["config"])
    }

    @Test
    func a_config_with_comments_only_gives_nothing_to_say() throws {
        let home = try Home()
        defer { home.remove() }
        #expect(try !move("# This is the template\n\n  # font-size = 13\n", in: home).hasNews)
    }

    // MARK: - The list

    @Test
    func the_list_has_the_key_the_value_and_the_reason() throws {
        let home = try Home()
        defer { home.remove() }
        let record = try move("""
        background-image = /pictures/a.png
        window-decoration = none
        clipboard-read = ask
        cursor-opacity = 1.0
        scrollback-limit = 1000
        scrollback-limit = 2000
        font-size = 300
        window-padding-x = 99
        adjust-cell-height = 3
        cursor-style = block_hollow
        unfocused-split-opacity = 0.5
        mouse-scroll-multiplier = 50
        bell-features = audio
        font-feature = ss01, -calt
        shell-integration-features = sudo
        background-opacity = 0.5
        font-size = big
        not-a-key = something
        some text of the user
        theme = Gone
        """, in: home)
        #expect(record.items.map(Entry.init) == [
            Entry(1, "background-image", "/pictures/a.png", .noSetting),
            Entry(2, "window-decoration", "none", .noEffect),
            Entry(6, "scrollback-limit", "2000", .noSetting),
            Entry(7, "font-size", "300", .nearest(used: "128")),
            Entry(8, "window-padding-x", "99", .nearest(used: "40")),
            Entry(9, "adjust-cell-height", "3", .nearest(used: "0%")),
            Entry(10, "cursor-style", "block_hollow", .nearest(used: "block")),
            Entry(11, "unfocused-split-opacity", "0.5", .nearest(used: "0.7")),
            Entry(12, "mouse-scroll-multiplier", "50", .nearest(used: "precision:10,discrete:10")),
            Entry(13, "bell-features", "audio", .onlyPart),
            Entry(14, "font-feature", "ss01, -calt", .onlyPart),
            Entry(15, "shell-integration-features", "sudo", .onlyPart),
            Entry(16, "background-opacity", "0.5", .settingStays),
            Entry(17, "font-size", nil, .rejected),
            Entry(18, "not-a-key", nil, .rejected),
            Entry(19, nil, nil, .rejected),
            Entry(20, "theme", "Gone", .noTheme),
        ])
        #expect(settingLines(home).contains("font-size: 128"))
        #expect(settingLines(home).contains("light-theme: Gone"))
    }

    @Test(arguments: ["allow", "deny", "ask"])
    func an_answer_for_shortcuts_is_on_the_list(value: String) throws {
        let home = try Home()
        let record = try move("macos-shortcuts = \(value)", in: home)
        #expect(record.items.map(Entry.init) == (value == "ask" ? [] : [Entry(1, "macos-shortcuts", value, .shortcutsAsk)]))
    }

    /// The list is on the disk and on the screen.
    @Test
    func the_list_has_no_secret() throws {
        let home = try Home()
        defer { home.remove() }
        let record = try move("""
        env = API_TOKEN=SECRET
        command = login SECRET
        initial-command = login SECRET
        input = raw:SECRET
        keybind = ctrl+a=text:SECRET
        keybind = ctrl+==csi:SECRET
        keybind = ctrl+b=new_tab
        title = SECRET
        unknown = SECRET
        env SECRET
        SECRET
        cursor-style = SECRET
        """, in: home)
        #expect(record.items.count == 12)
        #expect(try !String(decoding: Data(contentsOf: home.record), as: UTF8.self).contains("SECRET"))
        #expect(record.items.filter { $0.key == "env" }.map(\.value) == ["API_TOKEN"])
        #expect(record.items.filter { $0.key == "keybind" }.map(\.value) == ["ctrl+a=text:…", "ctrl+==csi:…", "ctrl+b=new_tab"])
        let mode = try FileManager.default.attributesOfItem(atPath: home.record.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    /// The table of the keys is the one of the GhosttyKit pin: libghostty
    /// knows each key.
    @Test
    func libghostty_knows_each_key_of_the_table() throws {
        let home = try Home()
        defer { home.remove() }
        let keys = Set(GhosttyMoveKeys.fixed.keys).union(GhosttyMoveKeys.noUse.keys).union(GhosttyMoveKeys.settings)
            .union(GhosttyMoveKeys.colors).union(GhosttyMoveKeys.newNames.keys).sorted()
        // An empty value resets a key, except of the old names and `theme`.
        try home.write(keys.map { "\($0) =" }.joined(separator: "\n"), to: "all")
        let config = try #require(ghostty_config_new())
        defer { ghostty_config_free(config) }
        ghostty_config_load_file(config, home.folder.appendingPathComponent("all").path)
        let messages = (0 ..< ghostty_config_diagnostics_count(config)).map {
            String(cString: ghostty_config_get_diagnostic(config, $0).message)
        }
        #expect(!messages.contains { $0.contains("unknown field") })
    }

    // MARK: - Colors

    @Test
    func color_lines_go_into_a_theme_file_for_each_side() throws {
        let home = try Home()
        defer { home.remove() }
        let record = try move("theme = light:Day,dark:Night\npalette = 1=#ff0000\nbackground = \"#222222\"", in: home)
        #expect(record.items.isEmpty)
        #expect(home.read("macterm/themes/Day (my colors)") ==
            "background = #ffffff\npalette = 0=#101010\npalette = 1=#ff0000\nbackground = #222222\n")
        #expect(home.read("macterm/themes/Night (my colors)") ==
            "background = #000000\npalette = 1=#ff0000\nbackground = #222222\n")
        #expect(settingLines(home) == ["light-theme: Day (my colors)", "dark-theme: Night (my colors)"])
    }

    @Test
    func colors_with_no_theme_line_go_over_the_default_theme() throws {
        let home = try Home()
        defer { home.remove() }
        _ = try move("foreground = #abcdef", in: home)
        #expect(home.read("macterm/themes/eyesclosed (my colors)") == "background = #111111\nforeground = #abcdef\n")
        #expect(settingLines(home) == ["light-theme: eyesclosed (my colors)", "dark-theme: eyesclosed (my colors)"])
    }

    /// Only its colors: a theme file can set any key of ghostty.
    @Test
    func a_theme_file_of_the_user_gives_its_colors_only() throws {
        let home = try Home()
        defer { home.remove() }
        try home.write("background = #333333\ncommand = SECRET\nfont-size = 9\n", to: "xdg/ghostty/themes/Mine")
        try home.write("background = #444444\n", to: "elsewhere/Other, one")
        let path = home.folder.appendingPathComponent("elsewhere/Other, one").path
        let record = try move("theme = Mine\n", in: home)
        #expect(home.read("macterm/themes/Mine") == "background = #333333\n")
        #expect(record.items.map(Entry.init) == [Entry(2, "command", nil, .notAColor), Entry(3, "font-size", "9", .notAColor)])

        var themes = home.run(home.launch()).themes
        #expect(themes.source(of: path)?.isUsers == true)
        #expect(themes.add("background = #444444\n", name: path) == "Other- one")
    }

    @Test
    func a_theme_file_that_is_there_stays() throws {
        let home = try Home()
        defer { home.remove() }
        try home.write("background = #999999\n", to: "macterm/themes/Day (my colors)")
        _ = try move("theme = Day\nforeground = #000000", in: home)
        #expect(home.read("macterm/themes/Day (my colors)") == "background = #999999\n")
        #expect(home.read("macterm/themes/Day (my colors) 2")?.hasSuffix("foreground = #000000\n") == true)
        #expect(settingLines(home) == ["light-theme: Day (my colors) 2", "dark-theme: Day (my colors) 2"])
    }

    // MARK: - One time

    @Test
    func a_second_launch_moves_nothing() throws {
        let home = try Home()
        defer { home.remove() }
        _ = try move("font-size = 20", in: home)
        let before = home.settings
        let record = try move("font-size = 30\nfont-family = Menlo", in: home)
        #expect(home.settings == before)
        #expect(record.copied == ["terminal.font-size"])
    }

    /// The app stopped after the write of the settings and before "done".
    @Test
    func a_move_that_stopped_runs_again_with_the_same_result() throws {
        let home = try Home()
        defer { home.remove() }
        let config = "theme = Day\nforeground = #000000\nfont-size = 20\ncursor-trail = true"
        _ = try move(config, in: home)
        let settings = home.settings
        var state = GhosttyMoveRecord()
        state.attempts = 1
        try state.write(to: home.record)
        for flag in [
            "macterm.terminal.copiedWholeGhosttyConfig",
            "macterm.closing.copiedGhosttyConfig",
            "macterm.terminal.copiedGhosttyConfigFields",
        ] {
            home.defaults.removeObject(forKey: flag)
        }
        let record = try move(config, in: home)
        #expect(record.outcome == .done)
        #expect(home.settings == settings)
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.ownThemes.path) == ["Day (my colors)"])
    }

    @Test
    func a_move_that_stops_two_times_does_not_run_again() throws {
        let home = try Home()
        defer { home.remove() }
        var state = GhosttyMoveRecord()
        state.attempts = 2
        try state.write(to: home.record)
        let record = try move("font-size = 20", in: home)
        #expect(record.outcome == .gaveUp)
        #expect(record.hasNews)
        #expect(settingLines(home).isEmpty)
    }

    /// While the settings file has an error, the move waits, and does not
    /// count the start.
    @Test
    func the_move_waits_for_a_settings_file_that_reads() throws {
        let home = try Home()
        defer { home.remove() }
        // This Mac made the file.
        home.defaults.set(0.5, forKey: "macterm.window.opacity")
        _ = home.launch()
        let good = home.settings
        try home.write("terminal: [", to: "macterm/settings.yaml")
        #expect(try move("font-size = 20", in: home).attempts == 0)
        try home.write(good, to: "macterm/settings.yaml")
        #expect(try move("font-size = 20", in: home).outcome == .done)
        #expect(settingLines(home).contains("font-size: 20"))
    }

    // MARK: - Settings that are there

    /// The file of another Mac wins, also at a later launch.
    @Test
    func a_settings_file_from_elsewhere_gets_nothing() throws {
        let home = try Home()
        defer { home.remove() }
        let text = "version: 1\nterminal:\n  font-size: 18\n"
        try home.write(text, to: "macterm/settings.yaml")
        _ = home.launch()
        #expect(home.launch().file.cameFromElsewhere)
        let record = try move("font-size = 20\nfont-family = Menlo", in: home)
        #expect(record.outcome == .settingsFromElsewhere)
        #expect(record.hasNews)
        #expect(home.settings == text)
    }

    /// A build of version 2 before the move made the file, with no mark.
    @Test
    func a_file_with_no_mark_gets_the_missing_keys_only() throws {
        let home = try Home()
        defer { home.remove() }
        try home.write(
            "version: 1\nterminal:\n  font-size: 18 # mine\n  dark-theme: Night\nanimations:\n  smooth-cursor: false\n",
            to: "macterm/settings.yaml"
        )
        try JSONEncoder().encode(["terminal.font-size"]).write(to: home.location.copied)
        home.defaults.set(true, forKey: "macterm.terminal.copiedGhosttyConfig")
        let record = try move("font-size = 20\nfont-family = Menlo\ntheme = Day\nsmooth-cursor = true", in: home)
        #expect(record.outcome == .done)
        #expect(home.settings.contains("font-size: 18 # mine"))
        #expect(Set(settingLines(home)) == [
            "font-size: 18 # mine", "dark-theme: Night", "smooth-cursor: false", "font-family: Menlo", "light-theme: Day",
        ])
        #expect(record.items.map(Entry.init) == [
            Entry(1, "font-size", "20", .settingStays), Entry(3, "theme", "Day", .settingStays),
            Entry(4, "smooth-cursor", "true", .settingStays),
        ])
    }

    /// After the copies of an earlier build, Settings wins, also for a
    /// setting with its default. The color lines still had an effect.
    @Test
    func after_an_earlier_copy_only_the_colors_go_over() throws {
        let home = try Home()
        defer { home.remove() }
        home.defaults.set(true, forKey: "macterm.terminal.copiedWholeGhosttyConfig")
        home.defaults.set(true, forKey: "macterm.closing.copiedGhosttyConfig")
        home.defaults.set(TerminalBehavior.fields.map(\.name), forKey: "macterm.terminal.copiedGhosttyConfigFields")
        let config = "font-size = 20\ntheme = Day\ncursor-style = bar\nconfirm-close-surface = true\nforeground = #000000"
        let record = try move(config, in: home)
        #expect(settingLines(home) == ["light-theme: eyesclosed (my colors)", "dark-theme: eyesclosed (my colors)"])
        #expect(record.items.isEmpty)
    }

    @Test
    func a_theme_in_the_file_stays_and_the_list_names_the_new_one() throws {
        let home = try Home()
        defer { home.remove() }
        home.defaults.set(true, forKey: "macterm.terminal.copiedWholeGhosttyConfig")
        home.defaults.set("Day", forKey: "macterm.terminal.lightTheme")
        home.defaults.set("Day", forKey: "macterm.terminal.darkTheme")
        let record = try move("foreground = #000000", in: home)
        #expect(settingLines(home) == ["light-theme: Day", "dark-theme: Day"])
        #expect(record.items.map(Entry.init) == [Entry(1, "foreground", "#000000", .themeToChoose(name: "Day (my colors)"))])
        #expect(home.read("macterm/themes/Day (my colors)") != nil)
    }

    /// In 1.33.2 a toggle that was off did not stop a line that says `true`.
    @Test
    func an_animation_of_version_1_is_on_when_the_toggle_or_the_line_is_on() throws {
        let home = try Home()
        defer { home.remove() }
        home.defaults.set(false, forKey: "macterm.terminal.smoothScrolling")
        home.defaults.set(false, forKey: Preferences.Keys.smoothScrolling.name)
        _ = try move("smooth-scroll = true", in: home)
        #expect(home.launch().smoothScrolling)
    }

    // MARK: - The look, before and after

    /// `<Name>` in a config is a theme of the bundle.
    nonisolated static let looks = [
        "",
        "theme = <Catppuccin Mocha>\nfont-size = 15\nwindow-padding-x = 3,9",
        "theme = light:<Catppuccin Latte>,dark:<Catppuccin Mocha>\nbackground = #101820\npalette = 3=#ffcc00\ncursor-color = #ff0000",
        "foreground = #ffeedd\nselection-background = #334455\nselection-foreground = cell-foreground\nbold-is-bright = true",
        "background = #123456\nbackground =\nunfocused-split-fill = #ff00ff\nsplit-divider-color = #00ff00",
        "cursor-style = underline\ncursor-style-blink = true\nmacos-option-as-alt = right\nunfocused-split-opacity = 0.4",
        "cursor-style = bar\nshell-integration-features = no-cursor,sudo\nbell-features = system,border",
        "adjust-cell-height = 15%\nadjust-cell-width = 1\nfont-feature = -calt\nfont-feature = ss02\nfont-thicken = true",
        "window-colorspace = display-p3\nfocus-follows-mouse = true\ntab-inherit-working-directory = true\ncopy-on-select = clipboard",
        "minimum-contrast = 1.5\nmouse-hide-while-typing = true\nwindow-theme = light\nmacos-hidden = always\nscroll-to-bottom = output",
        "smooth-cursor = true\ncursor-morph = true\ncursor-trail = true\ncursor-opacity = 0.5\nsearch-background = #00ff00",
        "confirm-close-surface = true\nscrollback-limit = 100\ndesktop-notifications = false\nnotify-on-command-finish = never",
    ]

    /// Each config gives libghostty the same values as in 1.33.2, except the
    /// keys on the list.
    @Test(arguments: looks)
    func the_look_is_the_same_as_in_version_1(config: String) throws {
        let home = try Home()
        defer { home.remove() }
        let bundled = try #require(TerminalThemeCatalog.directories.last)
        try #require(FileManager.default.fileExists(atPath: "\(bundled)/eyesclosed"), "run `mise run setup`")
        func named(_ text: String, by path: (String) -> String) -> String {
            text.replacing(/<([^>]+)>/) { path(String($0.1)) }
        }
        try home.write(named(config) { $0 }, to: "xdg/ghostty/config")
        let preferences = home.launch()
        let record = home.run(preferences, bundled: bundled).runOnce()
        #expect(record.outcome == .done)

        /// libghostty looks for a name in the user's own themes folder, so
        /// each theme is a path here.
        func path(_ name: String) -> String {
            let own = home.ownThemes.appendingPathComponent(name).path
            return FileManager.default.fileExists(atPath: own) ? own : "\(bundled)/\(name)"
        }
        var terminal = preferences.terminalSettings
        terminal.lightTheme = path(terminal.lightTheme)
        terminal.darkTheme = path(terminal.darkTheme)
        let old = [Self.defaultsOf1_33_2(theme: "\(bundled)/eyesclosed"), named(config) { "\(bundled)/\($0)" }, Self.overridesOf1_33_2]
        let new = [MactermConfig.defaultsBody, MactermConfig.overridesBody(
            windowOpacity: 0.8, shimDirectory: "/shim",
            animations: .init(
                smoothScrolling: preferences.smoothScrolling, smoothScrollRows: preferences.snapScrollToRow,
                smoothCursor: preferences.smoothCursor, cursorMorph: preferences.cursorMorph, trail: preferences.cursorTrail
            ),
            terminal: terminal, behavior: preferences.terminalBehavior, confirmCloseSurface: preferences.confirmCloseSurface
        )]
        let listed = Set(record.items.compactMap(\.key).map { GhosttyMoveKeys.newNames[$0] ?? $0 })
        // The defaults that version 2 changed (issue 1024), when the user
        // wrote no line for them.
        let written = Set(GhosttyMoveLine.parse(config, file: "").map(\.currentKey))
        let changed: Set<String> = Set([
            "confirm-close-surface", "scrollback-limit-bytes", "clipboard-paste-protection", "notify-on-command-finish",
            "notify-on-command-finish-action",
        ]).subtracting(written)
        for isDark in [false, true] {
            let before = try values(of: old, isDark: isDark, in: home)
            let after = try values(of: new, isDark: isDark, in: home)
            #expect(before.count > 100)
            for (key, value) in before where after[key] != value {
                #expect(listed.contains(key) || changed.contains(key), "\(key) changed, and is not on the list")
            }
        }
    }

    private static func defaultsOf1_33_2(theme: String) -> String {
        """
        theme = \(theme)
        font-size = 16
        macos-option-as-alt = true
        window-padding-x = 12
        window-padding-y = 12
        tab-inherit-working-directory = false
        macos-secure-input-indication = false
        background-opacity-cells = true
        """
    }

    private static let overridesOf1_33_2 = """
    background-default-transparent = true
    background-opacity = 0.8
    background-blur = 0
    env = GHOSTTY_BIN_DIR=/shim
    smooth-scroll = true
    smooth-scroll-rows = true
    """

    /// What libghostty has for each key that its C API can give, as bytes.
    private func values(of layers: [String], isDark: Bool, in home: Home) throws -> [String: [UInt8]] {
        let config = try #require(ghostty_config_new())
        defer { ghostty_config_free(config) }
        func load(_ text: String) throws {
            try home.write(text, to: "layer")
            ghostty_config_load_file(config, home.folder.appendingPathComponent("layer").path)
        }
        try layers.forEach(load)
        // One side for both, as the look of the terminal in that mode.
        let sides = try #require(GhosttyConfigKey<ThemeResolver.Sides>.theme("theme").read(from: config))
        try load(ThemeResolver.sideLayer(isDark ? sides.dark : sides.light))
        ghostty_config_finalize(config)
        var result: [String: [UInt8]] = [:]
        let keys = Set(GhosttyMoveKeys.fixed.keys).union(GhosttyMoveKeys.noUse.keys).union(GhosttyMoveKeys.settings)
            .union(GhosttyMoveKeys.colors)
        // The theme is another file, and text is a pointer.
        for key in keys.subtracting(["theme"]) {
            var bytes = [UInt8](repeating: 0, count: 4096)
            guard ghostty_config_get(config, &bytes, key, UInt(key.utf8.count)) else { continue }
            result[key] = bytes
        }
        return result
    }
}
