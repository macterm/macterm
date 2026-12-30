import Foundation
@testable import Macterm

extension PaletteHotkeys {
    /// A keybind table that no other test sees: its own defaults suite
    /// (`IsolatedDefaults`) and settings file, and no Carbon registration.
    static func isolated() -> PaletteHotkeys {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-tests-keybinds-\(UUID().uuidString)", isDirectory: true)
        let location = SettingsFileLocation(
            file: folder.appendingPathComponent("settings.yaml"),
            lastGood: folder.appendingPathComponent("last-good.yaml")
        )
        let keybinds = Preferences(defaults: IsolatedDefaults.make(), location: location).keybinds
        keybinds.didChange = {}
        return PaletteHotkeys(keybinds: keybinds, syncGlobalHotkeys: {})
    }
}
