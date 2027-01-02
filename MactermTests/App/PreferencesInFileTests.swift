import Foundation
@testable import Macterm
import Testing

/// The preferences in `settings.yaml` (issue 1430): the copy of the old
/// values, the writes of Settings, and an edit of the file.
@MainActor
struct PreferencesInFileTests {
    private let folder = TestRunFolder.url
        .appendingPathComponent("macterm-tests-preferences-\(UUID().uuidString)", isDirectory: true)
    private let location: SettingsFileLocation
    private let defaults = IsolatedDefaults.make()

    init() throws {
        location = SettingsFileLocation(
            file: folder.appendingPathComponent("config/settings.yaml"),
            lastGood: folder.appendingPathComponent("data/last-good.yaml")
        )
        for file in [location.file, location.lastGood] {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
    }

    /// As a launch does it.
    private func launch() -> Preferences {
        let preferences = Preferences(defaults: defaults, location: location)
        preferences.reloadConfig = {}
        preferences.keybinds.didChange = {}
        return preferences
    }

    private func write(_ text: String) throws {
        try Data(text.utf8).write(to: location.file)
    }

    private func text() -> String {
        (try? String(contentsOf: location.file, encoding: .utf8)) ?? ""
    }

    private func removeFolder() {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - Every preference is in one list

    /// The names in UserDefaults that stay out of the file, by reason.
    private static let outOfTheFile: [(reason: String, names: [String])] = [
        ("what the app recorded", [
            "macterm.activeProjectID",
            "macterm.firstRun.seeded",
            "macterm.lastLaunchedVersion",
            "macterm.v2.endedV1HostSessions",
            "macterm.v2.endedV1Sessions",
            "macterm.v2.whatsNewSeenVersion",
        ]),
        ("a copy or a migration that ran", [
            "macterm.closing.copiedGhosttyConfig",
            "macterm.terminal.copiedGhosttyConfig",
            "macterm.terminal.copiedGhosttyConfigFields",
            "macterm.terminal.copiedWholeGhosttyConfig",
            "macterm.migration.retired_auto_name_tabs",
            "macterm.migration.retired_ghostty_owned_keys",
            "macterm.migration.retired_memory_summary",
            "macterm.migration.retired_pane_dim_key",
            "macterm.migration.retired_toggle_keys",
            "macterm.migration.retired_widget_default_size",
            "macterm.migration.v2_ghostty_config_owned",
        ]),
        ("a key of an old version", [
            "macterm.memory.panelVisible",
            "macterm.projects.autoAssignColors",
            "macterm.window.adaptiveIcon",
            "macterm.ghostty.userConfigPath",
        ]),
        ("the Ghostty config, which issue 1432 removes", [
            "macterm.ghostty.customConfigPaths",
            "macterm.ghostty.loadsDefaultConfigFiles",
        ]),
        ("a protection of this Mac", [
            "macterm.passwords.autofillAuthentication",
            "macterm.remote.roamingLink",
            "macterm.remote.serverConsents",
            "macterm.remote.serverDeclines",
            "macterm.updates.channel",
        ]),
        ("a size or a place on this Mac", [
            "macterm.quickTerminal.dynamicWidth",
            "macterm.quickTerminal.dynamicHeight",
            "macterm.quickTerminal.positionX",
            "macterm.quickTerminal.positionY",
            "macterm.sidebar.width",
        ]),
    ]

    private static func namesInKeys() throws -> Set<String> {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Macterm/App/Preferences.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        let keys = try #require(source.range(of: "enum Keys {"))
        return Set(source[keys.upperBound...].matches(of: /"(macterm\.[A-Za-z0-9_.]+)"/).map { String($0.1) })
    }

    @Test
    func a_new_preference_is_in_the_file_or_has_a_reason_not_to_be() throws {
        let inFile = Set(Preferences.InFile.all.map(\.oldName))
        let out = Set(Self.outOfTheFile.flatMap(\.names))
        #expect(try Self.namesInKeys().subtracting(inFile).subtracting(out).isEmpty)
        #expect(try out.subtracting(Self.namesInKeys()).isEmpty)
        #expect(inFile.isDisjoint(with: out))
    }

    /// The other way: a key of the file that no setting reads.
    @Test
    func each_key_of_the_file_has_a_preference() {
        let used = Set(Preferences.InFile.all.map(\.key) + Preferences.InFile.styleFonts + [Keybinds.passthroughKey, Keybinds.globalKey])
        #expect(SettingsKey.all.filter { !used.contains($0) }.map(\.path).isEmpty)
    }

    @Test
    func a_new_mac_has_the_defaults_and_no_file() {
        defer { removeFolder() }
        let preferences = launch()
        #expect(preferences.terminalSettings == .defaults)
        #expect(preferences.terminalBehavior == .defaults)
        #expect(!FileManager.default.fileExists(atPath: location.file.path))
    }

    /// A default in `Preferences.Keys` and the default of the file are one.
    /// The empty text is "not set".
    @Test
    func each_default_is_the_default_of_the_file() {
        for preference in Preferences.InFile.all {
            #expect(preference.defaultValue ?? .text("") == preference.key.defaultValue, "\(preference.key.path)")
        }
    }

    // MARK: - The copy

    private func storeOldValues() {
        defaults.set(true, forKey: Preferences.Keys.autoTiling.name)
        defaults.set("overlay_on_hover", forKey: Preferences.Keys.sidebarPeekStyle.name)
        defaults.set(12, forKey: Preferences.Keys.scratchTabLifetime.name)
        defaults.set("always", forKey: Preferences.Keys.confirmCloseSurface.name)
        defaults.set(8, forKey: Preferences.Keys.recentTabCandidates.name)
        defaults.set(0.5, forKey: Preferences.Keys.windowOpacity.name)
        defaults.set(0.25, forKey: Preferences.Keys.quickTerminalFixedY.name)
        defaults.set("Menlo", forKey: Preferences.Keys.terminalFontFamily.name)
        defaults.set("off", forKey: Preferences.Keys.terminalCursorBlink.name)
        defaults.set("bar", forKey: Preferences.Keys.terminalCursorShape.name)
    }

    private func checkOldValues(_ preferences: Preferences) {
        #expect(preferences.autoTilingEnabled)
        #expect(preferences.sidebarPeekStyle == .overlayTerminal)
        #expect(preferences.scratchTabLifetime == .twelveHours)
        #expect(preferences.confirmCloseSurface == .always)
        #expect(preferences.recentTabCandidates == 8)
        #expect(preferences.windowOpacity == 0.5)
        #expect(preferences.quickTerminalFixedY == 0.25)
        #expect(preferences.terminalFontFamily == "Menlo")
        #expect(preferences.terminalCursorBlink == .off)
        #expect(preferences.terminalCursorShape == .bar)
    }

    @Test
    func the_old_values_go_in_the_file_one_time() throws {
        defer { removeFolder() }
        storeOldValues()
        checkOldValues(launch())
        for line in [
            "  auto-tile: true", "  sidebar-peek-style: overlay-terminal", "  scratch-tab-lifetime: 12h", "  confirm-close: always",
            "  recent-tab-count: 8", "  window-opacity: 0.5", "  y: 0.75", "  cursor-blink: false", "  cursor-shape: bar",
        ] {
            #expect(text().contains(line + "\n"), "\(line)")
        }
        let contents = try SettingsFileContents(parsing: text())
        #expect(contents.problems.isEmpty)
        // For a user who goes back to an older Macterm.
        #expect(defaults.string(forKey: Preferences.Keys.terminalFontFamily.name) == "Menlo")
        checkOldValues(launch())

        // The user takes a line out: the default applies, not the old value.
        try write(text().replacingOccurrences(of: "  auto-tile: true\n", with: ""))
        #expect(!launch().autoTilingEnabled)
    }

    /// Dotfiles of another Mac win over what this Mac had.
    @Test
    func a_file_that_is_there_first_wins() throws {
        defer { removeFolder() }
        storeOldValues()
        try write("terminal:\n  font-size: 20\n")
        let preferences = launch()
        #expect(preferences.terminalFontSize == 20)
        #expect(preferences.terminalFontFamily.isEmpty)
        #expect(!preferences.autoTilingEnabled)
        #expect(text() == "terminal:\n  font-size: 20\n")
    }

    @Test
    func a_broken_file_loses_no_old_value() throws {
        defer { removeFolder() }
        storeOldValues()
        try write("terminal: [\n")
        let broken = launch()
        checkOldValues(broken)
        #expect(!broken.file.isWritable)
        #expect(text() == "terminal: [\n")
        // Correct at the next launch: it was there first, so it wins.
        try write("terminal:\n  font-size: 20\n")
        #expect(launch().terminalFontFamily.isEmpty)
    }

    /// The same, but the user corrects the file while Macterm runs.
    @Test
    func a_broken_file_that_the_user_corrects_wins() throws {
        defer { removeFolder() }
        storeOldValues()
        try write("terminal: [\n")
        let preferences = launch()
        try write("terminal:\n  font-size: 20\n")
        preferences.file.store.reload()
        #expect(preferences.terminalFontSize == 20)
        #expect(preferences.terminalFontFamily.isEmpty)
        #expect(launch().terminalFontFamily.isEmpty)
        #expect(text() == "terminal:\n  font-size: 20\n")
    }

    @Test
    func a_folder_that_does_not_take_the_file_loses_no_old_value() throws {
        defer { removeFolder() }
        storeOldValues()
        let config = location.file.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: config.path)
        checkOldValues(launch())
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: config.path)
        #expect(text().isEmpty)
        checkOldValues(launch())
        #expect(text().contains("auto-tile: true"))
    }

    /// The file that Open makes must not count as one that was there first.
    @Test
    func opening_the_file_after_a_failed_copy_loses_no_old_value() throws {
        defer { removeFolder() }
        storeOldValues()
        let config = location.file.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: config.path)
        let preferences = launch()
        #expect(throws: SettingsFileError.folderReadOnly) { try preferences.file.makeFile() }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: config.path)
        try preferences.file.makeFile()
        #expect(preferences.file.writeError == nil)
        checkOldValues(launch())
    }

    @Test
    func a_change_after_a_failed_copy_keeps_the_other_old_values() throws {
        defer { removeFolder() }
        storeOldValues()
        let config = location.file.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: config.path)
        let preferences = launch()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: config.path)
        #expect(!text().contains("cursor-blink"))
        preferences.terminalCursorShape = .underline
        #expect(preferences.file.flush())
        // The change tried the copy again, with no new launch.
        #expect(text().contains("cursor-blink: false"))
        #expect(launch().terminalCursorShape == .underline)
        #expect(launch().terminalCursorBlink == .off)
        #expect(launch().terminalFontFamily == "Menlo")
    }

    @Test
    func a_file_of_a_newer_macterm_loses_no_old_value_and_shows_no_failed_save() throws {
        defer { removeFolder() }
        storeOldValues()
        try write("version: 2\nterminal:\n  font-size: 20\n")
        let preferences = launch()
        #expect(preferences.terminalFontSize == 20)
        #expect(preferences.terminalFontFamily == "Menlo")
        #expect(!preferences.file.isWritable)
        #expect(preferences.file.writeError == nil)
        #expect(text() == "version: 2\nterminal:\n  font-size: 20\n")
    }

    /// The ghostty config can name a theme by its path. The file has no form
    /// for it, so the old value stays in use.
    /// The names are of the build before, which has the flags and does not
    /// copy again. It also reads each value as its own type.
    @Test
    func an_older_macterm_keeps_the_moved_look() throws {
        defer { removeFolder() }
        defaults.set(14, forKey: "macterm.terminal.fontSize")
        let preferences = launch()
        try preferences.take([
            (#require(key("terminal.dark-theme")), .text("Dracula")),
            (#require(key("terminal.font-family")), .list(["Menlo"])),
            (#require(key("terminal.padding-x")), .integer(3)),
            (#require(key("terminal.line-height")), .integer(120)),
        ])
        #expect(launch().terminalPaddingX == 3)

        let keys = Preferences.Keys.self
        #expect(defaults.bool(forKey: "macterm.terminal.copiedWholeGhosttyConfig"))
        #expect(keys.terminalDarkTheme.readStored(defaults) == "Dracula")
        #expect(keys.terminalFontFamily.readStored(defaults) == "Menlo")
        #expect(keys.terminalFontSize.readStored(defaults) == 14, "the user's own value stays")
        #expect(keys.terminalPaddingX.readStored(defaults) == 3)
        #expect(keys.terminalLineHeight.readStored(defaults) == 120)

        // It is the look of the day of the move: a later change is not in it.
        preferences.terminalDarkTheme = "Nord"
        #expect(preferences.file.flush())
        #expect(keys.terminalDarkTheme.readStored(defaults) == "Dracula")
        #expect(launch().terminalDarkTheme == "Nord")
    }

    private func key(_ path: String) -> SettingsKey? {
        SettingsKey.all.first { $0.path == path }
    }

    @Test
    func a_theme_that_is_a_path_stays_until_the_user_picks_another() {
        defer { removeFolder() }
        defaults.set("/tmp/my-theme", forKey: Preferences.Keys.terminalDarkTheme.name)
        #expect(launch().terminalDarkTheme == "/tmp/my-theme")
        let preferences = launch()
        #expect(preferences.terminalDarkTheme == "/tmp/my-theme")
        #expect(!text().contains("dark-theme"))
        preferences.terminalDarkTheme = "Dracula"
        #expect(preferences.file.flush())
        #expect(launch().terminalDarkTheme == "Dracula")
    }

    /// The names are of the two builds before: one with the toggle, and one
    /// with the choice of a color.
    @Test
    func the_default_project_color_goes_in_the_file_and_stays_for_an_older_macterm() throws {
        defer { removeFolder() }
        defaults.set(true, forKey: "macterm.projects.autoAssignColors")
        let preferences = launch()
        #expect(preferences.defaultProjectColor == .random)
        #expect(text().contains("default-project-color: random"))
        #expect(defaults.bool(forKey: "macterm.projects.autoAssignColors"))
        #expect(defaults.string(forKey: "macterm.projects.defaultColor") == "random")

        // The toggle that stays does not come back over a later choice.
        preferences.defaultProjectColor = .system
        #expect(preferences.file.flush())
        #expect(launch().defaultProjectColor == .system)
        try write("general:\n  default-project-color: green\n")
        #expect(launch().defaultProjectColor == .green)
    }

    @Test
    func a_chosen_project_color_goes_in_the_file() {
        defer { removeFolder() }
        defaults.set("purple", forKey: "macterm.projects.defaultColor")
        #expect(launch().defaultProjectColor == .purple)
        #expect(text().contains("default-project-color: purple"))
        #expect(defaults.string(forKey: "macterm.projects.defaultColor") == "purple")
    }

    // MARK: - Settings writes the file

    @Test
    func a_change_shows_in_the_file() async throws {
        defer { removeFolder() }
        let preferences = launch()
        preferences.windowOpacity = 0.9
        preferences.windowOpacity = 0.6
        #expect(text().isEmpty)
        for _ in 0 ..< 200 where text().isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(text().contains("window-opacity: 0.6\n"))
        #expect(defaults.object(forKey: Preferences.Keys.windowOpacity.name) == nil)
    }

    /// The line of a removed setting (issue 1575) stays as the user wrote
    /// it, and a change in Settings writes the line of its own key only.
    @Test
    func the_line_of_a_removed_setting_stays_with_no_message() throws {
        defer { removeFolder() }
        let old = "# Mine\nterminal:\n  bell: [sound]\n  dim-unfocused-splits: false # no dim\n  font-size: 14\n  copy-on-select: true\n"
        try write(old)
        let preferences = launch()
        #expect(preferences.file.store.contents.problems.isEmpty)
        #expect(text() == old)
        preferences.terminalCopiesOnSelect = false
        preferences.file.flush()
        #expect(text() == old.replacing("copy-on-select: true", with: "copy-on-select: false"))
    }

    /// Copy on select is off by default (issue 1567), so an on is a value of
    /// the user, from Settings, from the file or from an earlier build.
    @Test
    func copy_on_select_stays_as_the_user_set_it() throws {
        defer { removeFolder() }
        #expect(!launch().terminalCopiesOnSelect)
        for isOn in [true, false] {
            let preferences = launch()
            preferences.terminalCopiesOnSelect = isOn
            preferences.file.flush()
            #expect(text().contains("copy-on-select: \(isOn)\n"))
            #expect(launch().terminalCopiesOnSelect == isOn)
        }
        try write("terminal:\n  copy-on-select: true\n")
        #expect(launch().terminalCopiesOnSelect)
    }

    @Test
    func an_old_copy_on_select_that_is_on_goes_in_the_file() {
        defer { removeFolder() }
        defaults.set(true, forKey: Preferences.Keys.terminalCopiesOnSelect.name)
        #expect(launch().terminalCopiesOnSelect)
        #expect(text().contains("copy-on-select: true\n"))
    }

    @Test
    func not_set_removes_the_key() {
        defer { removeFolder() }
        let preferences = launch()
        preferences.terminalCursorShape = .block
        preferences.terminalCursorBlink = .off
        preferences.file.flush()
        #expect(text().contains("cursor-shape: block"))
        #expect(text().contains("cursor-blink: false"))
        preferences.terminalCursorShape = .auto
        preferences.terminalCursorBlink = .on
        preferences.file.flush()
        #expect(!text().contains("cursor-"))
        #expect(launch().terminalCursorShape == .auto)
        #expect(launch().terminalCursorBlink == .on)
    }

    /// `cursor-blink: true` was a value of its own in an earlier build.
    /// It blinks, so it is On, and the file keeps the line.
    @Test
    func an_old_true_blink_is_on() throws {
        defer { removeFolder() }
        try write("""
        terminal:
          cursor-blink: true
        """)
        #expect(launch().terminalCursorBlink == .on)
        #expect(text().contains("cursor-blink: true"))
    }

    @Test
    func a_new_font_keeps_the_fallbacks_and_drops_the_style_fonts() throws {
        defer { removeFolder() }
        try write("""
        terminal:
          font-family: [Menlo, Apple SD Gothic Neo]
          font-family-bold: Menlo Bold
          padding-x: "8,4"

        """)
        let preferences = launch()
        let lines = preferences.terminalSettings.overrideLines
        #expect(lines.contains(#"font-family = "Menlo""#))
        #expect(lines.contains(#"font-family = "Apple SD Gothic Neo""#))
        #expect(lines.contains(#"font-family-bold = "Menlo Bold""#))
        #expect(lines.contains("window-padding-x = 8,4"))
        #expect(preferences.terminalPaddingX == 8)

        preferences.terminalFontFamily = "Monaco"
        preferences.terminalPaddingX = 10
        preferences.file.flush()
        let settings = launch().terminalSettings
        #expect(settings.fontFamily == "Monaco")
        #expect(settings.onlyInFile.fallbackFonts == ["Apple SD Gothic Neo"])
        #expect(settings.onlyInFile.styleFonts == ["", "", ""])
        #expect(settings.overrideLines.contains("window-padding-x = 10"))
    }

    @Test
    func a_broken_file_keeps_the_values_and_takes_no_write() throws {
        defer { removeFolder() }
        try write("terminal:\n  font-size: 20\n")
        let preferences = launch()
        try write("terminal:\n  font-size: [\n")
        preferences.file.store.reload()
        #expect(preferences.terminalFontSize == 20)
        #expect(!preferences.file.isWritable)
        preferences.hideTitleBar.toggle()
        #expect(!preferences.file.flush())
        #expect(text() == "terminal:\n  font-size: [\n")
        #expect(launch().terminalFontSize == 20)
    }

    // MARK: - An edit of the file

    @Test
    func an_edit_applies_live_with_one_reload_and_no_write() throws {
        defer { removeFolder() }
        try write("terminal:\n  font-size: 20\n")
        let preferences = launch()
        var reloads = 0
        preferences.reloadConfig = { reloads += 1 }
        let new = """
        # mine
        general:
          sidebar-icon-size: large
        terminal:
          font-size: 14
          cursor-shape: bar

        """
        try write(new)
        preferences.file.store.reload()
        #expect(preferences.sidebarIconSize == .large)
        #expect(preferences.terminalFontSize == 14)
        #expect(preferences.terminalCursorShape == .bar)
        #expect(reloads == 1)
        preferences.file.flush()
        #expect(text() == new)

        try write(new + "appearance:\n  window-opacity: 0.4\n")
        preferences.file.store.reload()
        #expect(preferences.windowOpacity == 0.4)
        #expect(reloads == 2)

        try write(new.replacingOccurrences(of: "  font-size: 14\n", with: "  font-family-bold: Menlo Bold\n"))
        preferences.file.store.reload()
        #expect(preferences.terminalFontSize == 16)
        #expect(reloads == 3)
        #expect(preferences.terminalSettings.onlyInFile.styleFonts[0] == "Menlo Bold")
    }

    @Test
    func a_key_that_settings_just_changed_wins_over_the_edit() throws {
        defer { removeFolder() }
        let preferences = launch()
        preferences.windowOpacity = 0.7
        try write("appearance:\n  window-opacity: 0.2\n  blur: 9\n")
        preferences.file.store.reload()
        #expect(preferences.windowOpacity == 0.7)
        #expect(preferences.windowBlurRadius == 9)
        preferences.file.flush()
        #expect(text().contains("window-opacity: 0.7"))
        #expect(text().contains("blur: 9"))
    }

    /// A value of `key` that is not its default.
    private func otherValue(of key: SettingsKey) throws -> SettingsValue {
        let values: [SettingsValue] = switch key.kind {
        case .bool: [.bool(true), .bool(false)]
        case let .choice(words): words.map { .text($0) }
        case let .integer(range, _): [.integer(range.upperBound), .integer(range.lowerBound)]
        case let .number(range): [.number(range.upperBound), .number(range.lowerBound)]
        case .theme: [.text("Atom One Light")]
        case .font,
             .names: [.text("Menlo")]
        case let .padding(range): [.integer(range.upperBound)]
        case .list: [.list(["made-up"])]
        case .bindings,
             .chord: []
        }
        return try #require(values.first { $0 != key.defaultValue }, "\(key.path)")
    }

    /// The file with another value for each setting, or with each default.
    private func file(withDefaults: Bool) throws -> String {
        try Preferences.InFile.all.reduce(SettingsFileStore.newFile) { text, preference in
            // Some settings are "not set" by default, which the file cannot say.
            let value = try withDefaults ? preference.defaultValue : otherValue(of: preference.key)
            return try SettingsFileEditor.setting(value, for: preference.key, in: text)
        }
    }

    /// The settings that do not have their default.
    private func notDefault(in preferences: Preferences) -> Set<String> {
        Set(Preferences.InFile.all.filter { $0.value(preferences) != $0.defaultValue }.map(\.key.path))
    }

    enum WayBack: CaseIterable {
        case defaultByHand
        case noLine
        case noFile
    }

    /// Issue 1600: each setting goes back to its default, while Macterm runs
    /// and at the next launch, also with an old value in UserDefaults.
    @Test(arguments: WayBack.allCases, [false, true])
    func each_setting_goes_back_to_its_default(way: WayBack, hasOldValue: Bool) async throws {
        defer { removeFolder() }
        let all = Set(Preferences.InFile.all.map(\.key.path))
        let others = try file(withDefaults: false)
        if hasOldValue {
            let source = try PreferencesInFileTests()
            defer { source.removeFolder() }
            let preferences = source.launch()
            let notes = Preferences.InFile.all.map { $0.noteForOldBuild(preferences) }
            try source.write(others)
            preferences.file.store.reload()
            for note in notes {
                note(defaults)
            }
        } else {
            try write(others)
        }

        let preferences = launch()
        #expect(notDefault(in: preferences) == all)
        switch way {
        case .defaultByHand: try write(file(withDefaults: true))
        case .noLine: try write(SettingsFileStore.newFile)
        case .noFile: try FileManager.default.removeItem(at: location.file)
        }
        preferences.file.store.reload()
        // The store waits a moment for a file that is gone.
        for _ in 0 ..< 500 where way == .noFile && preferences.file.store.hasFile {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(notDefault(in: preferences).isEmpty)
        #expect(notDefault(in: launch()).isEmpty)
    }

    /// Issue 1600: the default by hand is a change while the old value is in
    /// use, because the file had no line for the setting.
    @Test
    func the_default_by_hand_ends_a_theme_that_is_a_path() throws {
        defer { removeFolder() }
        defaults.set("/tmp/my-theme", forKey: Preferences.Keys.terminalDarkTheme.name)
        let preferences = launch()
        #expect(preferences.terminalDarkTheme == "/tmp/my-theme")
        var reloads = 0
        preferences.reloadConfig = { reloads += 1 }
        let standard = Preferences.Keys.terminalDarkTheme.defaultValue
        try write("terminal:\n  dark-theme: \(standard)\n")
        preferences.file.store.reload()
        #expect(preferences.terminalDarkTheme == standard)
        #expect(reloads == 1)
        #expect(launch().terminalDarkTheme == standard)
    }

    /// The same for a file that did not read at the launch, with each default
    /// by hand and with no line.
    @Test(arguments: [true, false])
    func a_broken_file_that_the_user_corrects_to_the_defaults_wins(byHand: Bool) throws {
        defer { removeFolder() }
        storeOldValues()
        defaults.set("cmd+shift+k", forKey: OldKeybinds.chordName("close_tab"))
        try write("terminal: [\n")
        let preferences = launch()
        checkOldValues(preferences)
        #expect(preferences.keybinds.chord("close_tab") == "cmd+shift+k")
        try write(byHand ? file(withDefaults: true) : SettingsFileStore.newFile)
        preferences.file.store.reload()
        for corrected in [preferences, launch()] {
            #expect(notDefault(in: corrected).isEmpty)
            #expect(corrected.keybinds.chord("close_tab") == HotkeyAction.closeTab.defaultShortcut)
        }
    }

    /// The unit test host and the user's file.
    @Test
    func the_tests_use_a_file_of_their_own() {
        let file = Preferences.shared.file.store.file.path
        #expect(!file.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.path + "/.config"))
        #expect(file.hasPrefix(FileStorage.appSupportDirectory().path))
    }
}
