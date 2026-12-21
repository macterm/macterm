import AppKit
@testable import Macterm
import Testing

/// The menu of the sidebar's plus button (issue 1057): its items, their
/// keybinds, and no chord of its own.
@MainActor
struct SidebarAddButtonTests {
    private func context() -> AppCommandContext {
        let state = TestModel.appState()
        return AppCommandContext(appState: state, projectStore: TestModel.projectStore(state))
    }

    @Test
    func the_menu_has_new_project_new_pinned_tab_and_new_scratch_tab_in_order() {
        let items = SidebarAddMenu.items(in: context())
        #expect(items.map(\.title) == ["New Project…", "New Pinned Tab", "New Scratch Tab"])
        // Each applies with no project selected.
        #expect(!items.contains { !$0.isEnabled })
    }

    @Test
    func each_item_shows_its_default_keybind() throws {
        let items = SidebarAddMenu.items(in: context())
        let scratch = try #require(items.last)
        #expect(scratch.keyEquivalent == "t")
        #expect(scratch.keyEquivalentModifierMask == [.command, .shift])
        // New Pinned Tab has no default keybind.
        #expect(items[1].keyEquivalent.isEmpty)
        let project = try #require(items.first)
        let shortcut = HotkeyRegistry.selectedShortcutString(for: .openProject)
        let parsed = try #require(HotkeyRegistry.parseShortcut(shortcut))
        #expect(project.keyEquivalentModifierMask == parsed.modifiers)
        #expect(!project.keyEquivalent.isEmpty)
    }

    @Test
    func the_menu_is_made_at_each_open_and_answers_no_chord() throws {
        let menu = SidebarAddMenu()
        menu.context = context()
        let nsMenu = menu.makeMenu()
        // Only the face of the pull-down button until it opens.
        #expect(nsMenu.items.count == 1)
        menu.menuNeedsUpdate(nsMenu)
        #expect(nsMenu.items.count == 1 + SidebarAddMenu.commands.count)
        menu.menuNeedsUpdate(nsMenu)
        #expect(nsMenu.items.count == 1 + SidebarAddMenu.commands.count)

        let event = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command, .shift],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "T",
            charactersIgnoringModifiers: "t",
            isARepeat: false,
            keyCode: 17
        ))
        var target: AnyObject?
        var action: Selector?
        #expect(!menu.menuHasKeyEquivalent(nsMenu, for: event, target: &target, action: &action))

        // The open menu shows the keybinds, and a closed one keeps none.
        #expect(nsMenu.items.contains { !$0.keyEquivalent.isEmpty })
        menu.menuDidClose(nsMenu)
        #expect(!nsMenu.items.contains { !$0.keyEquivalent.isEmpty || !$0.keyEquivalentModifierMask.isEmpty })
    }
}
