import AppKit
import Foundation
@testable import Macterm
import Testing

@MainActor
struct SidebarOutlineMenuTests {
    private let a = SidebarItem.project(UUID())
    private let b = SidebarItem.project(UUID())
    private let c = SidebarItem.project(UUID())

    @Test
    func a_click_on_a_selected_row_acts_on_the_whole_selection() {
        #expect(SidebarOutlineMenu.targets(clicked: a, selection: [a, b]) == [a, b])
    }

    @Test
    func a_click_on_a_row_that_is_not_selected_acts_on_that_row_only() {
        #expect(SidebarOutlineMenu.targets(clicked: c, selection: [a, b]) == [c])
        #expect(SidebarOutlineMenu.targets(clicked: c, selection: []) == [c])
    }

    @Test
    func a_click_on_the_empty_space_acts_on_no_row() {
        #expect(SidebarOutlineMenu.targets(clicked: nil, selection: [a, b]).isEmpty)
    }

    /// AppKit sends the item's action to its target by the selector, as a
    /// click on the item does (issue 0980). A call from Swift does not
    /// test the selector.
    @Test
    func an_item_runs_its_action_and_a_disabled_item_stays_disabled() throws {
        var runs = 0
        let item = SidebarOutlineMenu.item("Run") { runs += 1 }
        let action = try #require(item.action)
        #expect(NSStringFromSelector(action) == "runAction:")
        // A name that NSObject has would crash the test run in sendAction.
        try #require(!NSObject().responds(to: action), "NSObject does not have the action")
        #expect(NSApp.sendAction(action, to: item.target, from: item))
        #expect(runs == 1)
        #expect(!SidebarOutlineMenu.item("Off", isEnabled: false) {}.isEnabled)
    }

    @Test
    func a_submenu_with_no_items_is_a_disabled_item() {
        let empty = SidebarOutlineMenu.submenu("Move", items: [])
        #expect(!empty.isEnabled)
        #expect(empty.submenu == nil)
        let full = SidebarOutlineMenu.submenu("Move", items: [SidebarOutlineMenu.item("One") {}])
        #expect(full.isEnabled)
        #expect(full.submenu?.items.map(\.title) == ["One"])
    }

    @Test
    func the_color_item_marks_the_project_color_and_has_none() throws {
        let item = SidebarOutlineMenu.colorItem(selection: .green) { _ in }
        let menu = try #require(item.submenu)
        let palette = try #require(menu.items.first?.submenu)
        let index = try #require(ProjectColor.choices.firstIndex(of: .green))
        #expect(palette.items.count == ProjectColor.choices.count)
        #expect(palette.items[index].state == .on)
        #expect(palette.items.count(where: { $0.state == .on }) == 1)
        #expect(menu.items.last?.title == String(localized: "None"))
    }

    @Test
    func only_a_cyan_project_is_offered_cyan() throws {
        let item = SidebarOutlineMenu.colorItem(selection: .cyan) { _ in }
        let palette = try #require(item.submenu?.items.first?.submenu)
        #expect(palette.items.map(\.title) == ProjectColor.choices.map(\.displayName) + [ProjectColor.cyan.displayName])
        #expect(palette.items.last?.state == .on)
    }
}
