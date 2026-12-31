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

    /// The settings are the last layer of the overrides, in this order:
    /// these lines, then the lines of
    /// `TerminalBehavior`.
    @Test
    func the_overrides_end_with_the_settings() {
        let body = MactermConfig.overridesBody(windowOpacity: 1, shimDirectory: "/x", terminal: custom)
        let lines = body.split(separator: "\n").map(String.init)
        let settings = custom.overrideLines + TerminalBehavior.defaults.overrideLines
        #expect(Array(lines.suffix(settings.count)) == settings)
    }

    /// The defaults layer no longer has them: they are settings, with no
    /// state where they are not set.
    @Test
    func the_defaults_layer_has_no_theme_font_or_padding() {
        for key in ["theme", "font-family", "font-size", "window-padding-x", "window-padding-y"] {
            #expect(!MactermConfig.defaultsBody.contains("\(key) ="), "\(key)")
        }
    }

    /// The built-in font, by its name or an installed copy, is one row:
    /// the empty value.
    @Test
    func the_built_in_fonts_name_is_the_empty_value() {
        #expect(TerminalSettings.normalized(fontFamily: "jetbrains mono").isEmpty)
        #expect(TerminalSettings.normalized(fontFamily: " Menlo ") == "Menlo")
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

    /// The stored value goes through `currentThemeName`. The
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
