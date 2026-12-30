import Foundation
@testable import Macterm
import Testing

@MainActor
struct TerminalSettingsTests {
    private let custom = TerminalSettings(
        lightTheme: "Builtin Tango Light",
        darkTheme: "Builtin Tango Dark",
        fontFamily: "PT Mono",
        fontSize: 13.5,
        paddingX: 4,
        paddingY: 0
    )

    @Test
    func the_defaults_are_macterms_values_of_before() {
        #expect(TerminalSettings.defaults == TerminalSettings(
            lightTheme: "eyesclosed", darkTheme: "eyesclosed", fontFamily: "", fontSize: 16, paddingX: 12, paddingY: 12
        ))
        #expect(TerminalSettings.defaults.overrideLines == [
            "theme = light:eyesclosed,dark:eyesclosed",
            #"font-family = """#, #"font-family-bold = """#, #"font-family-italic = """#, #"font-family-bold-italic = """#,
            "font-size = 16", "window-padding-x = 12", "window-padding-y = 12",
        ])
    }

    /// The value is always a pair, which libghostty resolves with the
    /// scheme of each surface.
    @Test
    func two_sides_write_a_pair() {
        #expect(custom.themeValue == "light:Builtin Tango Light,dark:Builtin Tango Dark")
        #expect(custom.overrideLines == [
            "theme = light:Builtin Tango Light,dark:Builtin Tango Dark",
            #"font-family = """#, #"font-family = "PT Mono""#,
            #"font-family-bold = """#, #"font-family-italic = """#, #"font-family-bold-italic = """#,
            "font-size = 13.5", "window-padding-x = 4", "window-padding-y = 0",
        ])
    }

    /// The settings are the last layer of the overrides, so they win over
    /// every file of the user: these lines, then the lines of
    /// `TerminalBehavior`.
    @Test
    func the_overrides_end_with_the_settings() {
        let body = MactermConfig.overridesBody(windowOpacity: 1, userConfigText: nil, shimDirectory: "/x", terminal: custom)
        let lines = body.split(separator: "\n").map(String.init)
        let settings = custom.overrideLines + TerminalBehavior.defaults.overrideLines()
        #expect(Array(lines.suffix(settings.count)) == settings)
    }

    /// The defaults layer no longer has them: they are settings, with no
    /// state where they are not set.
    @Test
    func the_defaults_layer_has_no_theme_font_or_padding() {
        for key in ["theme", "font-family", "font-size", "window-padding-x", "window-padding-y"] {
            #expect(!MactermConfig.defaults.contains { $0.line.hasPrefix("\(key) =") }, "\(key)")
        }
        #expect(!MactermConfigFile.template.contains("theme ="))
    }

    // MARK: - The copy from the ghostty config

    @Test
    func a_config_with_none_of_the_keys_copies_the_defaults() {
        #expect(TerminalSettings.copied(theme: nil, userConfigText: nil) == .defaults)
        #expect(TerminalSettings.copied(theme: nil, userConfigText: "cursor-style = bar\n") == .defaults)
    }

    @Test
    func the_users_values_are_copied() {
        let text = "font-size = 14\nfont-size = 15\nwindow-padding-x = 2\nwindow-padding-y = 6,6\n"
        let sides = ThemeResolver.Sides(light: "Builtin Tango Light", dark: "Builtin Tango Dark")
        let copied = TerminalSettings.copied(theme: sides, userConfigText: text)
        #expect(copied == TerminalSettings(
            lightTheme: "Builtin Tango Light", darkTheme: "Builtin Tango Dark", fontFamily: "", fontSize: 15, paddingX: 2, paddingY: 6
        ))
    }

    /// The first family of the user's list: a reset starts the list again,
    /// and the next lines are its fallback families.
    @Test
    func the_first_font_family_of_the_list_is_copied() {
        let text = "font-family = Menlo\nfont-family = \"\"\nfont-family = \"Fira Code\"\nfont-family = Monaco\n"
        #expect(TerminalSettings.copied(theme: nil, userConfigText: text).fontFamily == "Fira Code")
        #expect(TerminalSettings.copied(theme: nil, userConfigText: "font-family = Menlo\nfont-family =\n").fontFamily.isEmpty)
    }

    /// The built-in font, by its name or an installed copy, is one row:
    /// the empty value.
    @Test
    func the_built_in_fonts_name_is_the_empty_value() {
        #expect(TerminalSettings.copied(theme: nil, userConfigText: "font-family = JetBrains Mono\n").fontFamily.isEmpty)
        #expect(TerminalSettings.normalized(fontFamily: "jetbrains mono").isEmpty)
        #expect(TerminalSettings.normalized(fontFamily: " Menlo ") == "Menlo")
    }

    /// Two different padding values have no single setting, and a font size
    /// out of range or a value that is not a number is not copied: those
    /// keep the default.
    @Test
    func a_value_with_no_single_setting_keeps_the_default() {
        let text = "font-size = 900\nwindow-padding-x = 2,8\nwindow-padding-y = wide\n"
        #expect(TerminalSettings.copied(theme: nil, userConfigText: text) == .defaults)
    }

    /// An empty value resets a key in ghostty, so nothing is copied.
    @Test
    func a_reset_copies_nothing() {
        #expect(TerminalSettings.copied(theme: nil, userConfigText: "font-size = 20\nfont-size =\n") == .defaults)
    }

    /// A padding above the slider's top is copied as the top (issue 1093).
    @Test
    func a_padding_above_the_range_is_copied_as_its_top() {
        let text = "window-padding-x = 200\nwindow-padding-y = 41,41\n"
        let settings = TerminalSettings.copied(theme: nil, userConfigText: text)
        #expect(settings.paddingX == 40)
        #expect(settings.paddingY == 40)
        #expect(TerminalSettings.copied(theme: nil, userConfigText: "window-padding-x = 40\n").paddingX == 40)
        #expect(TerminalSettings.copied(theme: nil, userConfigText: "window-padding-x = -1\n").paddingX == 12)
    }

    /// A family that CoreText does not mark as monospaced (a `.ttc`
    /// collection such as Iosevka Term) is not in the Font menu's catalog,
    /// but libghostty finds it by its name, so it is copied.
    @Test
    func a_family_outside_the_catalog_is_copied() {
        #expect(TerminalSettings.copied(theme: nil, userConfigText: "font-family = Iosevka Term\n").fontFamily == "Iosevka Term")
        #expect(TerminalSettings.copied(theme: nil, userConfigText: "font-family = \"No Such Family\"\n").fontFamily == "No Such Family")
    }

    /// Only a value that is still Macterm's default takes the copied value.
    @Test
    func filling_keeps_each_value_the_user_changed() {
        let copied = TerminalSettings(lightTheme: "L", darkTheme: "D", fontFamily: "Iosevka Term", fontSize: 13, paddingX: 4, paddingY: 5)
        #expect(TerminalSettings.defaults.filling(from: copied) == copied)
        var changed = TerminalSettings.defaults
        changed.darkTheme = "Mine"
        changed.fontSize = 20
        #expect(changed.filling(from: copied) == TerminalSettings(
            lightTheme: "L", darkTheme: "Mine", fontFamily: "Iosevka Term", fontSize: 20, paddingX: 4, paddingY: 5
        ))
    }

    /// An install where the earlier copy left the font at the default gets
    /// the font, and keeps the size that the user changed. The copy then
    /// runs no more. The copy sets the values with no
    /// config reload, so the test changes them only through it.
    @Test
    func the_copy_repairs_an_install_where_the_earlier_copy_ran() throws {
        let preferences = Preferences.shared
        let store = Preferences.defaults
        try #require(preferences.terminalSettings == .defaults)
        defer { store.set(true, forKey: Preferences.Keys.hasCopiedTerminalSettings) }
        var changed = TerminalSettings.defaults
        changed.fontSize = 20
        store.removeObject(forKey: Preferences.Keys.hasCopiedTerminalSettings)
        preferences.copyTerminalSettingsOnce { changed }
        store.removeObject(forKey: Preferences.Keys.hasCopiedTerminalSettings)

        var copied = TerminalSettings.defaults
        copied.fontFamily = "Iosevka Term"
        copied.fontSize = 14
        #expect(preferences.copyTerminalSettingsOnce { copied })
        #expect(preferences.terminalFontFamily == "Iosevka Term")
        #expect(preferences.terminalFontSize == 20)
        #expect(!preferences.copyTerminalSettingsOnce { .defaults })
    }

    // MARK: - A name of another Mac

    @Test
    func a_theme_that_this_mac_does_not_have_shows_the_default() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("themes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data().write(to: directory.appendingPathComponent("Mine"))
        var settings = TerminalSettings.defaults
        settings.lightTheme = "Mine"
        settings.darkTheme = "Not Here"
        let shown = settings.onThisMac(themeDirectories: [directory.path])
        #expect(shown.lightTheme == "Mine")
        #expect(shown.darkTheme == "eyesclosed")
        #expect(TerminalSettings.hasTheme(directory.appendingPathComponent("Mine").path, in: []))
    }

    @Test
    func a_font_is_known_by_its_family_or_its_name() {
        #expect(TerminalSettings.hasFont("Menlo"))
        #expect(TerminalSettings.hasFont("Menlo Bold"))
        #expect(TerminalSettings.hasFont("JetBrains Mono"))
        #expect(!TerminalSettings.hasFont("No Such Family"))
    }

    // MARK: - The stored values

    @Test
    func a_stored_value_out_of_range_reads_clamped() {
        let defaults = IsolatedDefaults.make()
        defaults.set(1000.0, forKey: Preferences.Keys.terminalFontSize.name)
        defaults.set(-3, forKey: Preferences.Keys.terminalPaddingX.name)
        defaults.set(200, forKey: Preferences.Keys.terminalPaddingY.name)
        defaults.set("  ", forKey: Preferences.Keys.terminalDarkTheme.name)
        defaults.set("A \"B\"", forKey: Preferences.Keys.terminalFontFamily.name)
        #expect(Preferences.Keys.terminalFontSize.read(defaults) == 128)
        #expect(Preferences.Keys.terminalPaddingX.read(defaults) == 0)
        #expect(Preferences.Keys.terminalDarkTheme.read(defaults) == "eyesclosed")
        #expect(Preferences.Keys.terminalFontFamily.read(defaults).isEmpty)
        #expect(Preferences.Keys.terminalPaddingY.read(defaults) == 40)
    }

    @Test
    func an_unset_padding_reads_the_default() {
        let defaults = IsolatedDefaults.make()
        #expect(Preferences.Keys.terminalPaddingX.read(defaults) == 12)
        #expect(Preferences.Keys.terminalPaddingY.read(defaults) == 12)
    }

    /// The stored value and the copy go through `currentThemeName`. The
    /// expected name comes from it too, because a developer can have a theme
    /// file with the old name.
    @Test
    func a_saved_theme_with_a_new_name_reads_as_that_name() {
        let current = TerminalSettings.currentThemeName("Zenbones Light")
        let defaults = IsolatedDefaults.make()
        defaults.set("Zenbones Light", forKey: Preferences.Keys.terminalLightTheme.name)
        defaults.set("Zenbones Dark", forKey: Preferences.Keys.terminalDarkTheme.name)
        #expect(Preferences.Keys.terminalLightTheme.read(defaults) == current)
        #expect(Preferences.Keys.terminalDarkTheme.read(defaults) == "Zenbones Dark")
        let sides = ThemeResolver.Sides(light: "Zenbones Light", dark: "Zenbones Dark")
        let copied = TerminalSettings.copied(theme: sides, userConfigText: nil)
        #expect(copied.lightTheme == current)
        #expect(copied.darkTheme == "Zenbones Dark")
    }

    @Test
    func a_users_theme_file_keeps_its_old_name() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("themes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(TerminalSettings.currentThemeName("Zenbones Light", userThemesDirectory: directory.path) == "Zenbones")
        try Data("background = #ffffff\n".utf8).write(to: directory.appendingPathComponent("Zenbones Light"))
        #expect(TerminalSettings.currentThemeName("Zenbones Light", userThemesDirectory: directory.path) == "Zenbones Light")
    }
}
