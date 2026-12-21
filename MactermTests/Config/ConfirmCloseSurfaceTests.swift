import Foundation
import GhosttyKit
@testable import Macterm
import Testing

@MainActor
struct ConfirmCloseSurfaceTests {
    /// The raw values are ghostty's own `ConfirmCloseSurface` tag names, what
    /// `ghostty_config_get` gives for the key, so a rename is a wire break.
    @Test
    func the_values_are_ghosttys_own() {
        #expect([ConfirmCloseSurface.false, .true, .always].map(\.rawValue) == ["false", "true", "always"])
        #expect(ConfirmCloseSurface.key.name == "confirm-close-surface")
    }

    @Test
    func an_unset_or_unknown_value_is_ghosttys_default() {
        #expect(ConfirmCloseSurface.resolve(configValue: nil) == .true)
        #expect(ConfirmCloseSurface.resolve(configValue: "") == .true)
        #expect(ConfirmCloseSurface.resolve(configValue: "sometimes") == .true)
        #expect(ConfirmCloseSurface.resolve(configValue: "false") == .false)
        #expect(ConfirmCloseSurface.resolve(configValue: "always") == .always)
    }

    @Test
    func only_true_judges_the_state_of_a_pane() {
        #expect([ConfirmCloseSurface.false, .true, .always].filter(\.judgesPaneState) == [.true])
    }

    /// Each value read from a real, finalized config, through the key's
    /// own shape.
    @Test(arguments: ["false", "true", "always"])
    func the_key_reads_from_a_loaded_config(value: String) throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-confirm-close-\(UUID().uuidString).conf")
        try "confirm-close-surface = \(value)\n".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let config = try #require(ghostty_config_new())
        defer { ghostty_config_free(config) }
        ghostty_config_load_file(config, file.path)
        ghostty_config_finalize(config)
        #expect(ConfirmCloseSurface.resolve(configValue: ConfirmCloseSurface.key.read(from: config)).rawValue == value)
    }

    // MARK: - Macterm's setting wins over the ghostty config (1064)

    /// The overrides end with the setting, for each value.
    @Test(arguments: ConfirmCloseSurface.allCases)
    func the_overrides_write_the_setting(_ value: ConfirmCloseSurface) {
        let body = MactermConfig.overridesBody(
            windowOpacity: 1, userConfigText: nil, shimDirectory: "/x", confirmCloseSurface: value
        )
        #expect(body.contains("\nconfirm-close-surface = \(value.rawValue)\n"))
    }

    /// The default is Macterm's value of before: never ask.
    @Test
    func the_default_never_asks() {
        let body = MactermConfig.overridesBody(windowOpacity: 1, userConfigText: nil, shimDirectory: "/x")
        #expect(body.contains("\nconfirm-close-surface = false\n"))
    }

    /// The key is not a default and not in the template of
    /// `config.ghostty`: the setting owns it.
    @Test
    func the_defaults_and_the_template_do_not_name_the_key() {
        #expect(!MactermConfig.defaultsBody.contains("confirm-close-surface"))
        #expect(!MactermConfigFile.template.contains("confirm-close-surface"))
    }

    /// A line of the user's ghostty config does nothing: the overrides load
    /// last, in the order of `GhosttyApp.loadConfig`.
    @Test(arguments: ConfirmCloseSurface.allCases)
    func a_line_of_the_ghostty_config_does_nothing(_ setting: ConfirmCloseSurface) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-confirm-close-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let user = dir.appendingPathComponent("user.conf")
        let overrides = dir.appendingPathComponent("overrides.conf")
        let other = setting == .always ? "false" : "always"
        try "confirm-close-surface = \(other)\n".write(to: user, atomically: true, encoding: .utf8)
        try MactermConfig.overridesBody(
            windowOpacity: 1, userConfigText: nil, shimDirectory: "/x", confirmCloseSurface: setting
        ).write(to: overrides, atomically: true, encoding: .utf8)
        let config = try #require(ghostty_config_new())
        defer { ghostty_config_free(config) }
        ghostty_config_load_file(config, MactermConfig.shared.defaultsPath)
        ghostty_config_load_file(config, user.path)
        ghostty_config_load_file(config, overrides.path)
        ghostty_config_finalize(config)
        #expect(ConfirmCloseSurface.resolve(configValue: ConfirmCloseSurface.key.read(from: config)) == setting)
    }
}
