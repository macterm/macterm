import AppKit
@testable import Macterm
import Testing

/// The menu of the sidebar's plus button (issue 1057): its items, their
/// keybinds, and no chord of its own. A click makes a new menu.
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
        if shortcut == HotkeyAction.openProject.defaultShortcut {
            #expect(project.keyEquivalent == "o")
            #expect(project.keyEquivalentModifierMask == [.command])
        }
    }

    @Test
    func the_menu_is_in_no_view_so_it_answers_no_chord() {
        let menu = SidebarAddMenu.menu(in: context())
        #expect(menu.items.count == SidebarAddMenu.commands.count)
        // The keybinds show, but a menu that is in no view's hierarchy is
        // never asked for a key equivalent: KeyRouter owns each chord.
        #expect(menu.items.contains { !$0.keyEquivalent.isEmpty })
        #expect(menu.delegate == nil)
        #expect(menu.supermenu == nil)
    }

    @Test
    func toggle_title_says_what_a_click_does() {
        #expect(SidebarToggleButton.title(sidebarVisible: true) == "Hide Sidebar")
        #expect(SidebarToggleButton.title(sidebarVisible: false) == "Show Sidebar")
    }
}
