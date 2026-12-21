import AppKit
@testable import Macterm
import Testing

@MainActor
struct HotkeyMenuSyncTests {
    @Test
    func applies_a_plain_modifier_shortcut() {
        let item = NSMenuItem()
        HotkeyMenuSync.apply("ctrl+]", to: item)
        #expect(item.keyEquivalent == "]")
        #expect(item.keyEquivalentModifierMask == [.control])
    }

    /// The reported bug: clearing a binding must strip the key equivalent, or
    /// AppKit keeps firing the command from the menu (menu dispatch runs
    /// before `KeyRouter`'s event monitor) until the app is relaunched.
    @Test
    func clearing_a_binding_strips_the_key_equivalent() {
        let item = NSMenuItem()
        HotkeyMenuSync.apply("ctrl+]", to: item)
        for cleared in ["disabled", "none", ""] {
            HotkeyMenuSync.apply(cleared, to: item)
            #expect(item.keyEquivalent.isEmpty)
            #expect(item.keyEquivalentModifierMask.isEmpty)
        }
    }

    @Test
    func maps_named_keys_to_their_appkit_characters() throws {
        let cases: [(String, String)] = try [
            ("cmd+return", "\r"),
            ("cmd+tab", "\t"),
            ("cmd+space", " "),
            ("cmd+escape", "\u{1b}"),
            ("cmd+left", String(#require(UnicodeScalar(NSLeftArrowFunctionKey)))),
            ("cmd+down", String(#require(UnicodeScalar(NSDownArrowFunctionKey)))),
        ]
        for (shortcut, expected) in cases {
            let item = NSMenuItem()
            HotkeyMenuSync.apply(shortcut, to: item)
            #expect(item.keyEquivalent == expected, "\(shortcut)")
            #expect(item.keyEquivalentModifierMask == [.command], "\(shortcut)")
        }
    }

    @Test
    func applies_multiple_modifiers() {
        let item = NSMenuItem()
        HotkeyMenuSync.apply("cmd+shift+d", to: item)
        #expect(item.keyEquivalent == "d")
        #expect(item.keyEquivalentModifierMask == [.command, .shift])
    }

    /// An unparseable binding must clear rather than leave the previous
    /// shortcut in place — a stale equivalent is the exact failure mode here.
    @Test
    func an_unparseable_shortcut_clears_rather_than_leaving_a_stale_one() {
        let item = NSMenuItem()
        HotkeyMenuSync.apply("cmd+d", to: item)
        HotkeyMenuSync.apply("cmd+notakey", to: item)
        #expect(item.keyEquivalent.isEmpty)
        #expect(item.keyEquivalentModifierMask.isEmpty)
    }
}

@MainActor
struct ContextMenuKeybindTests {
    /// A context menu is built at each open, so an item made after a rebind
    /// shows the new binding, and an item made after a clear shows none.
    @Test
    func a_context_menu_item_shows_the_binding_of_the_moment() {
        let action = HotkeyAction.newScratchTab
        let prior = Preferences.defaults.string(forKey: action.defaultsKey)
        defer { HotkeyRegistry.setShortcutString(prior ?? action.defaultShortcut, for: action) }
        HotkeyRegistry.setShortcutString("cmd+opt+k", for: action)
        let bound = SidebarOutlineMenu.item("New Scratch Tab", hotkey: action) {}
        #expect(bound.keyEquivalent == "k")
        #expect(bound.keyEquivalentModifierMask == [.command, .option])

        HotkeyRegistry.setShortcutString("none", for: action)
        let cleared = SidebarOutlineMenu.item("New Scratch Tab", hotkey: action) {}
        #expect(cleared.keyEquivalent.isEmpty)
        #expect(cleared.keyEquivalentModifierMask.isEmpty)
    }

    /// Remove of one row shows the key of its command; a set has none.
    @Test
    func remove_shows_the_key_of_one_row_only() {
        let tab = SidebarItem.tab(projectID: UUID(), tabID: UUID())
        let project = SidebarItem.project(UUID())
        #expect(SidebarMenu.removeHotkey(for: [tab]) == .closeTab)
        #expect(SidebarMenu.removeHotkey(for: [project]) == .removeProject)
        #expect(SidebarMenu.removeHotkey(for: [tab, project]) == nil)
    }
}
