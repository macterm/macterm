import Foundation
@testable import Macterm
import Testing

/// The keybinds in `settings.yaml` (issue 1470): the copy of the old ones,
/// the writes of Settings, and an edit of the file.
@MainActor
struct KeybindsTests {
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("macterm-tests-keybinds-\(UUID().uuidString)", isDirectory: true)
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

    private func setFolder(writable: Bool) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: writable ? 0o700 : 0o500], ofItemAtPath: location.file.deletingLastPathComponent().path
        )
    }

    // MARK: - The copy

    /// The names are of the last release, so this has them as text.
    private func storeOldValues() {
        defaults.set("cmd+shift+k", forKey: "macterm.hotkey.close_tab")
        defaults.set("disabled", forKey: "macterm.hotkey.split_right")
        defaults.set("ctrl+h", forKey: "macterm.hotkey.focus_pane_left")
        defaults.set(true, forKey: "macterm.hotkey.focus_pane_left.passthrough")
        defaults.set(true, forKey: "macterm.hotkey.new_tab.global")
        defaults.set(false, forKey: "macterm.hotkey.close_tab.global")
        defaults.set("cmd+shift+g", forKey: "macterm.hotkey.palette.docker")
        defaults.set(true, forKey: "macterm.hotkey.palette.docker.global")
        // Names that an extension can have.
        defaults.set("cmd+opt+1", forKey: "macterm.hotkey.palette.my.global")
        defaults.set(true, forKey: "macterm.hotkey.palette.it's \"x\".passthrough")
        defaults.set("nvim  hx, /opt/homebrew/bin/lazygit", forKey: "macterm.hotkey.passthroughPrograms")
    }

    private func checkOldValues(_ preferences: Preferences) {
        let keybinds = preferences.keybinds
        #expect(keybinds.chord("close_tab") == "cmd+shift+k")
        #expect(keybinds.shortcut("close_tab")?.id == "cmd+shift+k")
        #expect(HotkeyRegistry.isUnbound(keybinds.chord("split_right")))
        #expect(keybinds.shortcut("split_right") == nil)
        #expect(keybinds.chord("focus_pane_left") == "ctrl+h")
        #expect(keybinds.chord("palette:docker") == "cmd+shift+g")
        #expect(keybinds.chord("palette:my.global") == "cmd+opt+1")
        #expect(keybinds.passthrough == ["focus_pane_left", "palette:it's \"x\""])
        #expect(keybinds.passthroughActions == [.focusPaneLeft])
        #expect(keybinds.global == ["new_tab", "palette:docker"])
        #expect(Set(keybinds.globalActions) == [.newTab, .toggleQuickTerminal])
        #expect(KeybindPassthrough.programNames(from: preferences.passthroughPrograms) == ["nvim", "hx", "lazygit"])
    }

    @Test
    func the_old_keybinds_go_in_the_file_one_time() throws {
        defer { removeFolder() }
        storeOldValues()
        checkOldValues(launch())
        for line in [
            "  close_tab: cmd+shift+k", "  split_right: none", "  \"palette:docker\": cmd+shift+g",
        ] {
            #expect(text().contains(line + "\n"), "\(line)")
        }
        #expect(!text().contains("new_window:"), "a keybind with its default is not in the file")
        #expect(try SettingsFileContents(parsing: text()).problems.isEmpty)
        checkOldValues(launch())

        // The user takes a line out: the default applies, not the old value.
        try write(text().replacingOccurrences(of: "  close_tab: cmd+shift+k\n", with: ""))
        #expect(launch().keybinds.chord("close_tab") == HotkeyAction.closeTab.defaultShortcut)

        // An older Macterm still has its keybinds.
        #expect(defaults.string(forKey: "macterm.hotkey.close_tab") == "cmd+shift+k")
        #expect(defaults.string(forKey: "macterm.hotkey.split_right") == "disabled")
        #expect(defaults.bool(forKey: "macterm.hotkey.new_tab.global"))
        #expect(defaults.string(forKey: "macterm.hotkey.palette.docker") == "cmd+shift+g")
    }

    /// Dotfiles of another Mac win over what this Mac had.
    @Test
    func a_file_that_is_there_first_wins() throws {
        defer { removeFolder() }
        storeOldValues()
        let first = "keys:\n  close_tab: cmd+k\n"
        try write(first)
        for keybinds in [launch().keybinds, launch().keybinds] {
            #expect(keybinds.chord("close_tab") == "cmd+k")
            #expect(keybinds.chord("split_right") == HotkeyAction.splitRight.defaultShortcut)
            #expect(keybinds.global.isEmpty)
            #expect(keybinds.passthrough.isEmpty)
        }
        #expect(text() == first)
    }

    @Test
    func a_copy_that_fails_keeps_the_old_keybinds_in_use() throws {
        defer { removeFolder() }
        storeOldValues()
        try setFolder(writable: false)
        let preferences = launch()
        checkOldValues(preferences)
        #expect(text().isEmpty)
        try setFolder(writable: true)
        // The change of one flag must not lose the others.
        preferences.keybinds.setGlobal(true, for: "close_tab")
        #expect(preferences.file.flush())
        let next = launch().keybinds
        #expect(next.global == ["new_tab", "palette:docker", "close_tab"])
        #expect(next.passthrough == ["focus_pane_left", "palette:it's \"x\""])
        #expect(next.chord("palette:docker") == "cmd+shift+g")
    }

    @Test
    func a_broken_file_keeps_the_old_keybinds_and_is_not_written() throws {
        defer { removeFolder() }
        storeOldValues()
        try write("keys: [\n")
        checkOldValues(launch())
        #expect(text() == "keys: [\n")
    }

    /// The recorder never gave such a chord, but `defaults write` can.
    @Test
    func an_old_chord_that_the_file_does_not_take_stays_in_use() {
        defer { removeFolder() }
        defaults.set("escape", forKey: "macterm.hotkey.close_tab")
        #expect(launch().keybinds.chord("close_tab") == "escape")
        let keybinds = launch().keybinds
        #expect(keybinds.chord("close_tab") == "escape")
        keybinds.setChord("cmd+k", for: "close_tab")
        #expect(keybinds.chord("close_tab") == "cmd+k")
    }

    @Test
    func a_file_of_a_newer_macterm_keeps_the_old_keybinds_and_is_not_written() throws {
        defer { removeFolder() }
        storeOldValues()
        let newer = "version: 99\nkeys:\n  close_tab: cmd+k\n"
        try write(newer)
        let preferences = launch()
        #expect(!preferences.file.isWritable)
        #expect(preferences.keybinds.chord("palette:docker") == "cmd+shift+g")
        #expect(preferences.keybinds.global == ["new_tab", "palette:docker"])
        #expect(text() == newer)
    }

    // MARK: - Settings

    /// The menu items and the shortcut hints show a rebind because of this.
    @Test
    func a_view_that_reads_a_keybind_sees_each_change() {
        defer { removeFolder() }
        let keybinds = launch().keybinds
        for read in [{ _ = keybinds.chord("split_right") }, { _ = keybinds.shortcut("split_right") }] {
            for chord in ["cmd+e", "disabled"] {
                let changed = Changed()
                withObservationTracking(read) { changed.value = true }
                keybinds.setChord(chord, for: "split_right")
                #expect(changed.value)
            }
        }
    }

    private final class Changed: @unchecked Sendable {
        var value = false
    }

    @Test
    func a_chord_that_is_not_written_yet_survives_an_edit_of_the_file() throws {
        defer { removeFolder() }
        let preferences = launch()
        preferences.keybinds.setChord("cmd+shift+g", for: "palette:docker")
        try write("keys:\n  close_tab: cmd+k\n")
        preferences.file.store.reload()
        #expect(preferences.keybinds.shortcut("palette:docker")?.id == "cmd+shift+g")
        #expect(preferences.keybinds.chord("close_tab") == "cmd+k")
        #expect(preferences.file.flush())
        #expect(launch().keybinds.chord("palette:docker") == "cmd+shift+g")
    }

    @Test
    func a_change_in_settings_is_in_the_file() {
        defer { removeFolder() }
        let preferences = launch()
        var changes = 0
        preferences.keybinds.didChange = { changes += 1 }
        preferences.keybinds.setChord("disabled", for: "new_tab")
        preferences.keybinds.setChord("cmd+shift+g", for: "palette:docker")
        preferences.keybinds.setGlobal(true, for: "close_tab")
        preferences.keybinds.setPassthrough(true, for: "palette:docker")
        preferences.passthroughPrograms = "nvim hx,"
        #expect(changes == 4)
        #expect(preferences.file.flush())
        #expect(text() == SettingsFileStore.newFile + """
        keys:
          new_tab: none
          "palette:docker": cmd+shift+g
          passthrough-programs: [nvim, hx]
          passthrough: ["palette:docker"]
          global: [close_tab]

        """)
        #expect(preferences.passthroughPrograms == "nvim hx,", "the field keeps what the user types")
        let next = launch()
        #expect(next.passthroughPrograms == "nvim, hx")
        #expect(next.keybinds.shortcut("new_tab") == nil)
        #expect(next.keybinds.shortcut("palette:docker")?.id == "cmd+shift+g")

        next.keybinds.setGlobal(false, for: "close_tab")
        #expect(next.keybinds.global.isEmpty)
        #expect(next.file.flush())
        #expect(!text().contains("global:"))
        #expect(launch().keybinds.global.isEmpty)
    }

    /// Also over an old value, which must not come back.
    @Test
    func the_default_takes_the_keybind_out_of_the_file() {
        defer { removeFolder() }
        storeOldValues()
        let preferences = launch()
        #expect(text().contains("close_tab: cmd+shift+k"))
        preferences.keybinds.setChord(HotkeyAction.closeTab.defaultShortcut, for: "close_tab")
        preferences.keybinds.setChord("disabled", for: "palette:docker")
        #expect(preferences.file.flush())
        #expect(!text().contains("  close_tab:"))
        #expect(!text().contains("\"palette:docker\":"))
        let next = launch().keybinds
        #expect(next.chord("close_tab") == HotkeyAction.closeTab.defaultShortcut)
        #expect(next.shortcut("palette:docker") == nil)
    }

    // MARK: - An edit of the file

    @Test
    func an_edit_of_the_file_applies() throws {
        defer { removeFolder() }
        let preferences = launch()
        var changes = 0
        preferences.keybinds.didChange = { changes += 1 }
        try write("""
        keys:
          close_tab: cmd+shift+k
          "palette:docker": cmd+shift+g
          split_right: d
          passthrough: [close_tab, a_later_action]
          global: [new_tab]
          passthrough-programs: [nvim]
        """)
        preferences.file.store.reload()
        #expect(changes == 1)
        #expect(preferences.keybinds.shortcut("close_tab")?.id == "cmd+shift+k")
        #expect(preferences.keybinds.shortcut("palette:docker")?.id == "cmd+shift+g")
        #expect(preferences.keybinds.chord("split_right") == HotkeyAction.splitRight.defaultShortcut, "a chord with no modifier")
        #expect(preferences.keybinds.passthroughActions == [.closeTab])
        #expect(preferences.keybinds.globalActions.contains(.newTab))
        #expect(preferences.passthroughPrograms == "nvim")

        // Settings keeps a name that it does not know.
        preferences.keybinds.setPassthrough(false, for: "close_tab")
        #expect(preferences.file.flush())
        #expect(try SettingsFileContents(parsing: text()).values[Keybinds.passthroughKey] == .list(["a_later_action"]))

        // A broken edit changes nothing, and a correct one applies again.
        let good = text()
        try write("keys: [\n")
        preferences.file.store.reload()
        #expect(preferences.keybinds.chord("close_tab") == "cmd+shift+k")
        #expect(!preferences.file.isWritable)
        try write(good.replacingOccurrences(of: "cmd+shift+k", with: "cmd+k"))
        preferences.file.store.reload()
        #expect(preferences.keybinds.chord("close_tab") == "cmd+k")

        try write("terminal:\n  font-size: 14\n")
        let before = changes
        preferences.file.store.reload()
        #expect(changes == before + 1)
        #expect(preferences.keybinds.chord("close_tab") == HotkeyAction.closeTab.defaultShortcut)
        #expect(preferences.keybinds.shortcut("palette:docker") == nil)
        #expect(preferences.keybinds.global.isEmpty)

        // An edit of another setting is no change of the keybinds.
        try write("terminal:\n  font-size: 15\n")
        preferences.file.store.reload()
        #expect(changes == before + 1)
    }
}
