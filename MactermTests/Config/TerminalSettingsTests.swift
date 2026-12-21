import Foundation
@testable import Macterm
import Testing

@MainActor
struct TerminalSettingsTests {
    private let custom = TerminalSettings(
        lightTheme: "Builtin Tango Light",
        darkTheme: "Builtin Tango Dark",
        fontSize: 13.5,
        paddingX: 4,
        paddingY: 0
    )

    @Test
    func the_defaults_are_macterms_values_of_before() {
        #expect(TerminalSettings.defaults == TerminalSettings(
            lightTheme: "eyesclosed", darkTheme: "eyesclosed", fontSize: 16, paddingX: 12, paddingY: 12
        ))
        #expect(TerminalSettings.defaults.overrideLines == [
            "theme = light:eyesclosed,dark:eyesclosed", "font-size = 16", "window-padding-x = 12", "window-padding-y = 12",
        ])
    }

    /// The value is always a pair, which libghostty resolves with the
    /// scheme of each surface.
    @Test
    func two_sides_write_a_pair() {
        #expect(custom.themeValue == "light:Builtin Tango Light,dark:Builtin Tango Dark")
        #expect(custom.overrideLines == [
            "theme = light:Builtin Tango Light,dark:Builtin Tango Dark",
            "font-size = 13.5", "window-padding-x = 4", "window-padding-y = 0",
        ])
    }

    /// The settings are the last layer of the overrides, so they win over
    /// every file of the user.
    @Test
    func the_overrides_end_with_the_settings() {
        let body = MactermConfig.overridesBody(windowOpacity: 1, userConfigText: nil, shimDirectory: "/x", terminal: custom)
        let lines = body.split(separator: "\n").map(String.init)
        #expect(Array(lines.suffix(4)) == custom.overrideLines)
    }

    /// The defaults layer no longer has them: they are settings, with no
    /// state where they are not set.
    @Test
    func the_defaults_layer_has_no_theme_font_size_or_padding() {
        for key in ["theme", "font-size", "window-padding-x", "window-padding-y"] {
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
            lightTheme: "Builtin Tango Light", darkTheme: "Builtin Tango Dark", fontSize: 15, paddingX: 2, paddingY: 6
        ))
    }

    /// Two different padding values have no single setting, and a value out
    /// of range or not a number is not copied: those keep the default.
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

    // MARK: - The stored values

    @Test
    func a_stored_value_out_of_range_reads_clamped() {
        let defaults = IsolatedDefaults.make()
        defaults.set(1000.0, forKey: Preferences.Keys.terminalFontSize.name)
        defaults.set(-3, forKey: Preferences.Keys.terminalPaddingX.name)
        defaults.set("  ", forKey: Preferences.Keys.terminalDarkTheme.name)
        #expect(Preferences.Keys.terminalFontSize.read(defaults) == 128)
        #expect(Preferences.Keys.terminalPaddingX.read(defaults) == 0)
        #expect(Preferences.Keys.terminalDarkTheme.read(defaults) == "eyesclosed")
        #expect(Preferences.Keys.terminalPaddingY.read(defaults) == 12)
    }
}
