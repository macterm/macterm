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

    // MARK: - The setting (1064)

    /// The overrides end with the setting, for each value.
    @Test(arguments: ConfirmCloseSurface.allCases)
    func the_overrides_write_the_setting(_ value: ConfirmCloseSurface) {
        let body = MactermConfig.overridesBody(
            windowOpacity: 1, shimDirectory: "/x", confirmCloseSurface: value
        )
        #expect(body.contains("\nconfirm-close-surface = \(value.rawValue)\n"))
    }

    /// The default is Macterm's value of before: never ask.
    @Test
    func the_default_never_asks() {
        let body = MactermConfig.overridesBody(windowOpacity: 1, shimDirectory: "/x")
        #expect(body.contains("\nconfirm-close-surface = false\n"))
    }

    // MARK: - The copy from the ghostty config (1064)

    /// The last line of the files is copied, so a user who set the key
    /// to ask keeps the question after the update.
    @Test
    func the_last_line_of_the_users_config_is_copied() {
        let text = "confirm-close-surface = true\nfont-size = 12\nconfirm-close-surface = always\n"
        #expect(ConfirmCloseSurface.copied(userConfigText: text) == .always)
        #expect(ConfirmCloseSurface.copied(userConfigText: "confirm-close-surface = false\n") == .false)
    }

    /// No config, no line or a value that ghostty does not know copies
    /// nothing: the setting keeps its default.
    @Test
    func no_value_copies_nothing() {
        #expect(ConfirmCloseSurface.copied(userConfigText: nil) == nil)
        #expect(ConfirmCloseSurface.copied(userConfigText: "font-size = 12\n") == nil)
        #expect(ConfirmCloseSurface.copied(userConfigText: "confirm-close-surface = sometimes\n") == nil)
        #expect(ConfirmCloseSurface.copied(userConfigText: "# confirm-close-surface = true\n") == nil)
    }

    /// The preference starts at Macterm's default, which never asks.
    @Test
    func the_preference_defaults_to_never() {
        #expect(Preferences.shared.confirmCloseSurface == .false)
    }
}
