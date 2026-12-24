import AppKit
@testable import Macterm
import Testing

/// The menu of the sidebar's plus button (issue 1057): its items and their
/// keybinds.
@MainActor
struct SidebarAddMenuTests {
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
        if shortcut == HotkeyAction.openProject.defaultShortcut {
            #expect(project.keyEquivalent == "o")
            #expect(project.keyEquivalentModifierMask == [.command])
        }
    }

    @Test
    func the_menu_opens_above_the_button_with_its_bottom_on_the_buttons_top() {
        let button = NSRect(x: 20, y: 40, width: 28, height: 28)
        let origin = SidebarAddMenu.origin(above: button, menuHeight: 90)
        // The menu ends at the button's top edge, so no item is over it.
        #expect(origin == NSPoint(x: 20, y: 158))
    }
}
