import AppKit
@testable import Macterm
import Testing

/// The menu bar of the test host is the real one: `MactermApp` builds it
/// from the `AppCommandMenuItem`s.
@MainActor
@Suite(.serialized)
struct AppCommandMenuTests {
    /// Issue 1143: after a rebind or a clear, the menu bar item shows the
    /// new state, also after SwiftUI updates the item. `HotkeyMenuSync` sets
    /// the key at once, for a chord while the menu is closed. SwiftUI then
    /// updates the item at the next open, and it must keep the new key:
    /// before the fix it put the key of the launch back. Edit Cards has no
    /// default key, Close Window has one.
    @Test(arguments: [("Edit Cards", HotkeyAction.editCards), ("Close Window", .closeWindow)])
    func a_menu_bar_item_follows_a_rebind_and_a_clear(title: String, action: HotkeyAction) async throws {
        let prior = Preferences.defaults.string(forKey: action.defaultsKey)
        defer {
            HotkeyRegistry.setShortcutString(prior ?? action.defaultShortcut, for: action)
            if prior == nil { Preferences.defaults.removeObject(forKey: action.defaultsKey) }
        }
        let item = try await menuBarItem(titled: title)

        HotkeyRegistry.setShortcutString("cmd+opt+ctrl+k", for: action)
        #expect(item.keyEquivalent == "k")
        try await letSwiftUIUpdateTheMenuBar()
        #expect(item.keyEquivalent == "k")
        #expect(item.keyEquivalentModifierMask == [.command, .option, .control])

        HotkeyRegistry.setShortcutString("none", for: action)
        #expect(item.keyEquivalent.isEmpty)
        try await letSwiftUIUpdateTheMenuBar()
        #expect(item.keyEquivalent.isEmpty)
        #expect(item.keyEquivalentModifierMask.isEmpty)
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

    /// What an open of each menu does: AppKit asks the menu's delegate,
    /// SwiftUI's, to update its items.
    private func letSwiftUIUpdateTheMenuBar() async throws {
        guard let menu = NSApp.mainMenu else { return }
        for _ in 0 ..< 5 {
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
