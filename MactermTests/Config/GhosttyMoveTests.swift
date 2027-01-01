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
        let folder = TestRunFolder.url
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
        bell-features = no-system,attention
        unfocused-split-opacity = 0.70
        tab-inherit-working-directory = true
        split-inherit-working-directory = false
        copy-on-select = clipboard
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
            "cursor-blink: false", "option-as-alt: left", "new-tab-folder: pane",
            "new-split-folder: project", "copy-on-select: true", "trackpad-speed: 2", "mouse-wheel-speed: 5", "line-height: 120",
            "font-ligatures: false", "focus-follows-mouse: true", "display-p3-colors: true", "smooth-cursor: true",
            "cursor-trail: true",
        ])
        #expect(home.launch().terminalSettings.onlyInFile.fallbackFonts == ["Apple SD Gothic Neo"])
    }

    /// Copy on select is off by default, and a line that turned it on stays
    /// on. A config with no such line, or with a reset, gets the default.
    @Test(arguments: [
        ("copy-on-select = clipboard", true), ("copy-on-select = true", true), ("copy-on-select = false", false),
        ("copy-on-select = none", false), ("copy-on-select = clipboard\ncopy-on-select =", false), ("font-size = 14", false),
    ])
    func copy_on_select_stays_on_only_with_a_line_that_says_so(config: String, isOn: Bool) throws {
        let home = try Home()
        defer { home.remove() }
        #expect(try move(config, in: home).outcome == .done)
        #expect(settingLines(home).contains("copy-on-select: true") == isOn)
        #expect(home.launch().terminalCopiesOnSelect == isOn)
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
            Entry(9, "adjust-cell-height", "3", .nearest(used: "100%")),
            Entry(10, "cursor-style", "block_hollow", .nearest(used: "block")),
            Entry(11, "unfocused-split-opacity", "0.5", .noSetting),
            Entry(12, "mouse-scroll-multiplier", "50", .nearest(used: "precision:10,discrete:10")),
            Entry(13, "bell-features", "audio", .noSetting),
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

    /// An unfocused split always dims by 0.7 (issue 1575).
    @Test(arguments: [("1", true), ("0.5", true), ("0.7", false), ("0.70", false)])
    func a_split_opacity_is_on_the_list_when_it_is_not_the_default(value: String, isListed: Bool) throws {
        let home = try Home()
        defer { home.remove() }
        let record = try move("unfocused-split-opacity = \(value)", in: home)
        #expect(record.items.map(Entry.init) == (isListed ? [Entry(1, "unfocused-split-opacity", value, .noSetting)] : []))
    }

    /// A bell shows in the Dock with no sound (issue 1575). libghostty starts
    /// from its defaults, so `no-system` asks for the same bell.
    @Test(arguments: [
        ("system", true), ("audio", true), ("no-attention", true), ("border", true), ("true", true), ("false", true),
        ("attention", false), ("no-system, no-audio", false), ("no-title", false), ("system,no-system", false), ("", false),
    ])
    func a_bell_line_is_on_the_list_when_it_asks_for_another_bell(value: String, isListed: Bool) throws {
        let home = try Home()
        defer { home.remove() }
        let record = try move("bell-features = \(value)", in: home)
        #expect(record.items.map(Entry.init) == (isListed ? [Entry(1, "bell-features", value, .noSetting)] : []))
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
        command SECRET ssh --port=22
        secret0123 = a
        cursor-style = SECRET
        """, in: home)
        #expect(record.items.count == 14)
        #expect(try !String(decoding: Data(contentsOf: home.record), as: UTF8.self).localizedCaseInsensitiveContains("SECRET"))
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
        // An empty value resets a key. The keys that libghostty gives a new
        // name take no empty value.
        let renamed = ["bold-is-bright", "cursor-invert-fg-bg", "selection-invert-fg-bg"]
        try home.write(keys.map { renamed.contains($0) ? "\($0) = true" : "\($0) =" }.joined(separator: "\n"), to: "all")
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
    func a_theme_value_has_the_sides_that_libghostty_reads() {
        #expect(GhosttyMove.themeSides("light:\"A, B\",dark:Night") == .init(light: "A, B", dark: "Night"))
        #expect(GhosttyMove.themeSides("dark: Night , light: Day") == .init(light: "Day", dark: "Night"))
        #expect(GhosttyMove.themeSides("light:Day") == nil)
    }

    @Test
    func color_lines_go_into_a_theme_file_for_each_side() throws {
        let home = try Home()
        defer { home.remove() }
        let record = try move("theme = light:Day,dark:Night\npalette = 1=#ff0000\nbackground = \"#222222\"", in: home)
        #expect(record.items.map(Entry.init) == [Entry(3, "background", "#222222", .darkModeOnly)])
        #expect(record.colorThemes == .init(light: "Day (my colors)", dark: "Night (my colors)"))
        #expect(home.read("macterm/themes/Day (my colors)") ==
            "background = #ffffff\npalette = 0=#101010\npalette = 1=#ff0000\n")
        #expect(home.read("macterm/themes/Night (my colors)") ==
            "background = #000000\npalette = 1=#ff0000\nbackground = #222222\n")
        #expect(settingLines(home) == ["light-theme: Day (my colors)", "dark-theme: Night (my colors)"])
    }

    /// The background of the window in light mode, as 1.33.2 showed it: the
    /// one of the theme file for a pair, the line in every other case.
    @Test(arguments: [
        // A pair: the line shows in dark mode only.
        ("theme = light:Day,dark:Night\nbackground = #222222", "Day", "Night (my colors)", true),
        // Two equal sides are a pair too.
        ("theme = light:Day,dark:Day\nbackground = #222222", "Day", "Day (my colors)", true),
        // The line has the color of the theme: nothing to say.
        ("theme = light:Day,dark:Night\nbackground = FFFFFF", "Day", "Night (my colors)", false),
        // One theme for both modes, or no theme line: the line shows.
        ("theme = Day\nbackground = #222222", "Day (my colors)", "Day (my colors)", false),
        ("background = #222222", "eyesclosed (my colors)", "eyesclosed (my colors)", false),
        // The last line wins.
        ("theme = light:Day,dark:Night\ntheme = Day\nbackground = #222222", "Day (my colors)", "Day (my colors)", false),
        // 1.33.2 read no color in another form.
        ("theme = light:Named,dark:Night\nbackground = #222222", "Named (my colors)", "Night (my colors)", false),
        // It looked in the bundle only, also for a theme of the user.
        ("theme = light:Mine,dark:Night\nbackground = #222222", "Mine (my colors)", "Night (my colors)", false),
    ])
    func light_mode_keeps_the_background_of_1_33_2(config: String, light: String, dark: String, isListed: Bool) throws {
        let home = try Home()
        defer { home.remove() }
        try home.write("background = white\n", to: "bundle/Named")
        try home.write("background = #333333\n", to: "xdg/ghostty/themes/Mine")
        let record = try move(config, in: home)
        #expect(settingLines(home) == ["light-theme: \(light)", "dark-theme: \(dark)"])
        #expect(record.items.map(\.reason) == (isListed ? [.darkModeOnly] : []))
        #expect(record.colorThemes?.light == (light.hasSuffix(")") ? light : nil))
        #expect(record.colorThemes?.dark == dark)
    }

    /// 1.33.2 read the theme of the window from the files that it loaded
    /// itself, and not from an include.
    @Test
    func a_theme_pair_of_an_include_does_not_change_the_light_background() throws {
        let home = try Home()
        defer { home.remove() }
        try home.write("theme = light:Day,dark:Night\n", to: "xdg/ghostty/colors")
        let record = try move("config-file = colors\nbackground = #222222", in: home)
        #expect(record.colorThemes?.light == "Day (my colors)")
        #expect(record.items.isEmpty)
    }

    /// The text took the user's file `Day`, and the window the one of the
    /// bundle.
    @Test
    func a_theme_of_the_user_with_a_name_of_the_bundle_keeps_the_light_window() throws {
        let home = try Home()
        defer { home.remove() }
        try home.write("background = #eeeeee\nforeground = #444444\n", to: "xdg/ghostty/themes/Day")
        _ = try move("theme = light:Day,dark:Day", in: home)
        #expect(settingLines(home) == ["light-theme: Day (my colors)", "dark-theme: Day"])
        #expect(home.read("macterm/themes/Day (my colors)") ==
            "background = #eeeeee\nforeground = #444444\nbackground = #ffffff\n")
    }

    /// Version 2 showed the lines in both modes before the move.
    @Test
    func a_build_of_version_2_keeps_the_background_line_in_light_mode() throws {
        let home = try Home()
        defer { home.remove() }
        home.defaults.set(["cursorShape"], forKey: "macterm.terminal.copiedGhosttyConfigFields")
        let record = try move("theme = light:Day,dark:Night\nbackground = #222222", in: home)
        #expect(record.colorThemes?.light == "Day (my colors)")
        #expect(record.items.isEmpty)
    }

    /// A record of the first build with the move has no `colorThemes`. It
    /// must read, or the move runs again.
    @Test
    func a_record_of_the_first_build_reads() throws {
        let home = try Home()
        defer { home.remove() }
        try home.write("""
        {"attempts":1,"copied":["terminal.light-theme"],"foundConfig":true,"isSeen":true,"outcome":"done","items":[\
        {"file":"/c","key":"foreground","line":1,"reason":{"newTheme":{"name":"Day (my colors)"}},"value":"#000000"}]}
        """, to: "data/ghostty-move.json")
        let record = try #require(GhosttyMoveRecord.read(from: home.record))
        #expect(record.isOver && record.colorThemes == nil)
        let planValue = try String(decoding: JSONEncoder().encode(SettingsValue.number(20)), as: UTF8.self)
        #expect(record.items.first?.reason == .newTheme(name: "Day (my colors)"))

        // A plan that stopped there ends with this build.
        try home.write("""
        {"attempts":1,"copied":[],"foundConfig":true,"isSeen":false,"outcome":"started","items":[],"plan":{"themes":{},"items":[],\
        "settings":[{"path":"terminal.font-size","replaces":false,"value":\(planValue)}]}}
        """, to: "data/ghostty-move.json")
        #expect(home.run(home.launch()).runOnce().outcome == .done)
        #expect(settingLines(home) == ["font-size: 20"])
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
    /// The second start reads settings that the first one wrote.
    @Test
    func a_move_that_stopped_after_its_writes_ends_with_the_same_result() throws {
        let home = try Home()
        defer { home.remove() }
        let config = "theme = Day\nforeground = #000000\nfont-size = 200\ncursor-trail = true\ntitle = a"
        let first = try move(config, in: home)
        let settings = home.settings
        try stop(first, home, plan: planned(config))
        let second = try move(config, in: home)
        #expect(second.outcome == .done)
        #expect(second.copied == first.copied)
        #expect(second.items == first.items)
        #expect(second.plan == nil)
        #expect(home.settings == settings)
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.ownThemes.path) == ["Day (my colors)"])
    }

    /// The app stopped after it saved what it will do, and before a write.
    @Test
    func a_move_that_stopped_before_its_writes_does_what_it_planned() throws {
        let home = try Home()
        defer { home.remove() }
        let config = "theme = Day\nforeground = #000000\nfont-size = 20"
        try stop(GhosttyMoveRecord(), home, plan: planned(config))
        #expect(try move(config, in: home).outcome == .done)
        #expect(settingLines(home) == ["light-theme: Day (my colors)", "dark-theme: Day (my colors)", "font-size: 20"])
        #expect(home.read("macterm/themes/Day (my colors)") != nil)
    }

    /// The plan of a move of `config`, from the moment before its writes:
    /// the folder of the themes does not take them.
    private func planned(_ config: String) throws -> GhosttyMoveRecord.Plan {
        let home = try Home()
        defer { home.remove() }
        try home.write("a file, not a folder", to: "macterm/themes")
        return try #require(try move(config, in: home).plan)
    }

    private func stop(_ record: GhosttyMoveRecord, _ home: Home, plan: GhosttyMoveRecord.Plan) throws {
        var state = GhosttyMoveRecord()
        state.attempts = 1
        state.foundConfig = true
        // The entries have the paths of this home.
        state.plan = .init(themes: plan.themes, settings: plan.settings, items: record.items)
        try state.write(to: home.record)
    }

    /// Two starts that cannot write, then no more, with a word to the user.
    @Test
    func a_folder_that_takes_no_theme_ends_the_move_after_two_starts() throws {
        let home = try Home()
        defer { home.remove() }
        try home.write("a file, not a folder", to: "macterm/themes")
        for start in 1 ... 2 {
            let record = try move("foreground = #000000", in: home)
            #expect(record.outcome == .started)
            #expect(record.attempts == start)
        }
        let record = try move("foreground = #000000", in: home)
        #expect(record.outcome == .gaveUp)
        #expect(record.hasNews)
        #expect(record.plan == nil)
        #expect(settingLines(home).isEmpty)
    }

    @Test
    func a_move_that_stops_two_times_does_not_run_again() throws {
        let home = try Home()
        defer { home.remove() }
        var state = GhosttyMoveRecord()
        state.attempts = 2
        state.foundConfig = true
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

    /// The first copy stopped after it wrote the file, and before the
    /// record of the copied keys.
    @Test
    func a_first_copy_that_stopped_does_not_make_the_file_a_file_from_elsewhere() throws {
        let home = try Home()
        defer { home.remove() }
        home.defaults.set(0.5, forKey: "macterm.window.opacity")
        _ = home.launch()
        #expect(!home.settings.isEmpty)
        try FileManager.default.removeItem(at: home.location.copied)
        #expect(!home.launch().file.cameFromElsewhere)
        #expect(try move("font-size = 20", in: home).outcome == .done)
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
    func colors_over_the_theme_of_settings_select_a_new_theme() throws {
        let home = try Home()
        defer { home.remove() }
        home.defaults.set(true, forKey: "macterm.terminal.copiedWholeGhosttyConfig")
        home.defaults.set("Day", forKey: "macterm.terminal.lightTheme")
        home.defaults.set("Day", forKey: "macterm.terminal.darkTheme")
        let record = try move("foreground = #000000", in: home)
        #expect(settingLines(home) == ["light-theme: Day (my colors)", "dark-theme: Day (my colors)"])
        #expect(record.items.isEmpty)
        #expect(record.colorThemes == .init(light: "Day (my colors)", dark: "Day (my colors)"))
        #expect(home.read("macterm/themes/Day (my colors)") != nil)
    }

    /// A theme that is in Macterm's own folder stays, with its comments.
    @Test
    func a_theme_in_the_folder_of_macterm_is_not_copied() throws {
        let home = try Home()
        defer { home.remove() }
        try home.write("# mine\nbackground=#123456\n", to: "macterm/themes/Mine")
        home.defaults.set(true, forKey: "macterm.terminal.copiedWholeGhosttyConfig")
        home.defaults.set("Mine", forKey: "macterm.terminal.lightTheme")
        home.defaults.set("Mine", forKey: "macterm.terminal.darkTheme")
        let record = try move("font-size = 20", in: home)
        #expect(record.items.isEmpty)
        #expect(settingLines(home) == ["light-theme: Mine", "dark-theme: Mine"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.ownThemes.path) == ["Mine"])
    }

    /// The list does not say that Macterm uses the nearest value of a line,
    /// when the user chose another one since the copy.
    @Test
    func a_setting_that_changed_after_an_earlier_copy_is_not_on_the_list() throws {
        for height in [100, 130] {
            let home = try Home()
            defer { home.remove() }
            home.defaults.set(TerminalBehavior.fields.map(\.name), forKey: "macterm.terminal.copiedGhosttyConfigFields")
            let preferences = home.launch()
            preferences.terminalLineHeight = height
            preferences.file.flush()
            let record = try move("adjust-cell-height = 3", in: home)
            #expect(record.items.map(\.key) == (height == 100 ? ["adjust-cell-height"] : []))
        }
    }

    /// In 1.33.2 a toggle that was off did not stop a line that says `true`.
    @Test
    func an_animation_of_version_1_is_on_when_the_toggle_or_the_line_is_on() throws {
        let home = try Home()
        defer { home.remove() }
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
        "theme = <Catppuccin Latte>\nbackground = #101820\nforeground = #ffeedd\ncursor-color = #ff0000",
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
        let features = GhosttyMoveLine.parse(config, file: "").last { $0.key == "shell-integration-features" }?.value
        let old = [
            Self.defaultsOf1_33_2(theme: "\(bundled)/eyesclosed"),
            named(config) { "\(bundled)/\($0)" },
            Self.overridesOf1_33_2(userShellFeatures: features),
        ]
        let new = [MactermConfig.defaultsBody, MactermConfig.overridesBody(
            windowOpacity: 0.8, shimDirectory: "/shim",
            animations: .init(
                smoothScrolling: preferences.smoothScrolling, smoothScrollRows: preferences.snapScrollToRow,
                smoothCursor: preferences.smoothCursor, cursorMorph: preferences.cursorMorph, trail: preferences.cursorTrail
            ),
            terminal: terminal, behavior: preferences.terminalBehavior, confirmCloseSurface: preferences.confirmCloseSurface
        )]
        var listed = Set(record.items.compactMap(\.key).map { GhosttyMoveKeys.newNames[$0] ?? $0 })
        // The shell takes the shape of `cursor-style` at the prompt, so its
        // `cursor` flag changes with a line on the list.
        if listed.contains("cursor-style") { listed.insert("shell-integration-features") }
        // The defaults that version 2 changed (issue 1024), when the user
        // wrote no line for them.
        let written = Set(GhosttyMoveLine.parse(config, file: "").map(\.currentKey))
        let changed: Set<String> = Set([
            "confirm-close-surface", "scrollback-limit-bytes", "clipboard-paste-protection", "notify-on-command-finish",
            "notify-on-command-finish-action", "copy-on-select",
        ]).subtracting(written)
        for isDark in [false, true] {
            var before = try values(of: old, isDark: isDark, in: home)
            let after = try values(of: new, isDark: isDark, in: home)
            // With a pair, the window of 1.33.2 had the background of the
            // light theme (`GhosttyMoveThemes.lightWindowBackground`). The
            // look must be equal, so the list does not excuse it.
            if !isDark, config.contains("light:<Catppuccin Latte>") {
                before["background"] = try values(of: ["theme = \(bundled)/Catppuccin Latte"], isDark: false, in: home)["background"]
            }
            #expect(before["background"] == after["background"])
            #expect(before.count > 100)
            for key in Set(before.keys).union(after.keys).sorted() where after[key] != before[key] {
                #expect(listed.contains(key) || changed.contains(key), "\(key) changed, and is not on the list")
            }
        }
    }

    /// A user of a build before the move has a theme in Settings, and the
    /// color lines of the Ghostty config show over it. The colors are the
    /// same after the move, and the lines are what made the difference.
    @Test
    func the_colors_over_the_theme_of_settings_are_the_same_after_the_move() throws {
        let home = try Home()
        defer { home.remove() }
        let bundled = try #require(TerminalThemeCatalog.directories.last)
        home.defaults.set(true, forKey: "macterm.terminal.copiedWholeGhosttyConfig")
        home.defaults.set("Catppuccin Latte", forKey: "macterm.terminal.lightTheme")
        home.defaults.set("Catppuccin Mocha", forKey: "macterm.terminal.darkTheme")
        let config = "background = #123456\npalette = 3=#ffcc00\ncursor-color = #ff0000\nselection-background = #334455"
        try home.write(config, to: "xdg/ghostty/config")
        let preferences = home.launch()
        #expect(preferences.terminalLightTheme == "Catppuccin Latte")
        let themes = "theme = light:\(bundled)/Catppuccin Latte,dark:\(bundled)/Catppuccin Mocha"
        #expect(home.run(preferences, bundled: bundled).runOnce().outcome == .done)
        #expect(preferences.terminalLightTheme == "Catppuccin Latte (my colors)")
        #expect(preferences.terminalDarkTheme == "Catppuccin Mocha (my colors)")
        let own = home.ownThemes.path
        let moved = "theme = light:\(own)/\(preferences.terminalLightTheme),dark:\(own)/\(preferences.terminalDarkTheme)"
        for isDark in [false, true] {
            func colors(_ layers: [String]) throws -> [String: [UInt8]] {
                try values(of: layers, isDark: isDark, in: home).filter { GhosttyMoveKeys.colors.contains($0.key) }
            }
            // The theme is the last layer, as in Macterm's overrides.
            let before = try colors([config, themes])
            #expect(try colors([moved]) == before)
            #expect(try colors([themes]) != before)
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

    private static func overridesOf1_33_2(userShellFeatures: String?) -> String {
        """
        shell-integration-features = \([userShellFeatures, "no-path"].compactMap(\.self).joined(separator: ","))
        background-default-transparent = true
        background-opacity = 0.8
        background-blur = 0
        env = GHOSTTY_BIN_DIR=/shim
        smooth-scroll = true
        smooth-scroll-rows = true
        """
    }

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
        // The theme is another file, and the list of the palette is a
        // pointer. Some keys, as the padding, give no value: the tests above
        // read their settings.
        for key in keys.subtracting(["theme", "command-palette-entry"]) {
            var bytes = [UInt8](repeating: 0, count: 4096)
            guard ghostty_config_get(config, &bytes, key, UInt(key.utf8.count)) else { continue }
            result[key] = bytes
        }
        return result
    }
}
