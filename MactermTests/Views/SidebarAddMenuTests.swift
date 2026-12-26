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

    @Test
    func a_press_with_the_mouse_or_without_it_opens_the_menu_from_the_button() throws {
        let button = SidebarAddButton.PressButton()
        var presses: [NSView] = []
        button.onPress = { presses.append($0) }
        let down = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        // The mouse-down opens the menu, not the release.
        button.mouseDown(with: down)
        // VoiceOver and Full Keyboard Access press with performClick.
        button.performClick(nil)
        #expect(presses.count == 2)
        #expect(presses.allSatisfy { $0 === button })
        #expect(!button.isHighlighted)
    }

    @Test
    func the_menu_has_the_look_of_the_buttons_window() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [], backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: .darkAqua)
        let button = NSView(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        window.contentView?.addSubview(button)
        let menu = SidebarAddMenu.menu(in: context(), for: button)
        #expect(menu.appearance?.name == .darkAqua)
    }

    @Test
    func the_corner_is_above_the_button_in_a_flipped_view_too() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [], backing: .buffered, defer: true)
        let flipped = FlippedView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        window.contentView = flipped
        // 20 pt from the top of the window: y 152 to 180 in the window.
        let button = FlippedView(frame: NSRect(x: 20, y: 20, width: 28, height: 28))
        flipped.addSubview(button)
        // In the button's own flipped space, its top edge is y 0, and the
        // menu's top-left corner is 90 pt above it.
        #expect(SidebarAddMenu.corner(above: button, menuHeight: 90) == NSPoint(x: 0, y: -90))
    }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }
}
