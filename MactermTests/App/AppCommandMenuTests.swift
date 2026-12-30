import AppKit
@testable import Macterm
import Testing

/// The menu bar of the test host is the real one: `MactermApp` builds it
/// from the `AppCommandMenuItem`s.
@MainActor
@Suite(.serialized)
struct AppCommandMenuTests {
    /// After a rebind or a clear, the menu bar item shows the new state, and
    /// keeps it when SwiftUI updates the menu (issue 1143). Password Manager
    /// has no default key, Close Window has one. Suites run in parallel and
    /// share the bindings, so no other suite may rebind these actions. SwiftUI
    /// can build the menu bar again while other suites open windows, so each
    /// check reads the live item.
    @Test(arguments: [("Password Manager", HotkeyAction.passwordManager), ("Close Window", .closeWindow)])
    func a_menu_bar_item_follows_a_rebind_and_a_clear(title: String, action: HotkeyAction) async throws {
        let prior = HotkeyRegistry.selectedShortcutString(for: action)
        defer {
            Preferences.shared.keybinds.setChord(prior, for: action.rawValue)
        }
        _ = try await menuBarItem(titled: title)

        Preferences.shared.keybinds.setChord("cmd+opt+ctrl+k", for: action.rawValue)
        try await waitUntil { Self.liveItem(titled: title)?.keyEquivalent == "k" }
        try await updateMenuBar()
        var item = try #require(Self.liveItem(titled: title))
        #expect(item.keyEquivalent == "k")
        #expect(item.keyEquivalentModifierMask == [.command, .option, .control])

        Preferences.shared.keybinds.setChord("none", for: action.rawValue)
        try await waitUntil { Self.liveItem(titled: title)?.keyEquivalent.isEmpty == true }
        try await updateMenuBar()
        item = try #require(Self.liveItem(titled: title))
        #expect(item.keyEquivalent.isEmpty)
        #expect(item.keyEquivalentModifierMask.isEmpty)
    }

    @Test
    func the_menu_bar_opens_the_settings_file() async throws {
        _ = try await menuBarItem(titled: "Open Settings File")
    }

    /// The item in the menu bar of this moment.
    private static func liveItem(titled title: String) -> NSMenuItem? {
        NSApp.mainMenu.flatMap { item(titled: title, in: $0) }
    }

    /// The item, when SwiftUI has built the menu bar.
    private func menuBarItem(titled title: String) async throws -> NSMenuItem {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if let menu = NSApp.mainMenu, let item = Self.item(titled: title, in: menu) { return item }
            try await Task.sleep(for: .milliseconds(50))
        }
        return try #require(NSApp.mainMenu.flatMap { Self.item(titled: title, in: $0) })
    }

    private static func item(titled title: String, in menu: NSMenu) -> NSMenuItem? {
        for item in menu.items {
            if item.title == title { return item }
            if let submenu = item.submenu, let found = Self.item(titled: title, in: submenu) { return found }
        }
        return nil
    }

    /// Waits for `condition`, updating the menu bar as an open does. The
    /// item registers its title for `HotkeyMenuSync` from a task, so the
    /// first rebind can come before it.
    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            if let menu = NSApp.mainMenu { Self.update(menu) }
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(condition())
    }

    /// What opens of the menus do: AppKit asks each menu's delegate,
    /// SwiftUI's, to update its items. SwiftUI runs a body again on a later
    /// turn, so the updates go on for a time: an item that gets its old key
    /// back fails the check after them.
    private func updateMenuBar() async throws {
        guard let menu = NSApp.mainMenu else { return }
        for _ in 0 ..< 10 {
            try await Task.sleep(for: .milliseconds(30))
            Self.update(menu)
        }
    }

    private static func update(_ menu: NSMenu) {
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        for item in menu.items {
            if let submenu = item.submenu { update(submenu) }
        }
    }
}
