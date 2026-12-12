import AppKit
import Foundation
@testable import Macterm
import Testing

struct SidebarKeyTests {
    private let a = SidebarItem.project(UUID())
    private let b = SidebarItem.tab(projectID: UUID(), tabID: UUID())

    @Test
    func return_with_no_modifier_is_return() {
        #expect(SidebarKey.of(keyCode: 36, modifiers: []) == .returnKey)
        // The keypad's Enter is not: the `List` does not get it as Return.
        #expect(SidebarKey.of(keyCode: 76, modifiers: [.numericPad]) == nil)
        #expect(SidebarKey.of(keyCode: 36, modifiers: [.capsLock]) == .returnKey)
        #expect(SidebarKey.of(keyCode: 36, modifiers: [.command]) == nil)
        #expect(SidebarKey.of(keyCode: 36, modifiers: [.option]) == nil)
    }

    @Test
    func only_command_and_delete_is_command_delete() {
        #expect(SidebarKey.of(keyCode: 51, modifiers: [.command]) == .commandDelete)
        #expect(SidebarKey.of(keyCode: 51, modifiers: []) == nil)
        #expect(SidebarKey.of(keyCode: 51, modifiers: [.command, .shift]) == nil)
        #expect(SidebarKey.of(keyCode: 51, modifiers: [.command, .option]) == nil)
        // Forward delete is not the key.
        #expect(SidebarKey.of(keyCode: 117, modifiers: [.command]) == nil)
    }

    @Test
    func return_renames_only_one_selected_row() {
        #expect(SidebarKey.returnKey.action(on: [a]) == .rename(a))
        #expect(SidebarKey.returnKey.action(on: [b]) == .rename(b))
        #expect(SidebarKey.returnKey.action(on: [a, b]) == nil)
        #expect(SidebarKey.returnKey.action(on: []) == nil)
    }

    @Test
    func command_delete_removes_the_whole_selection() {
        #expect(SidebarKey.commandDelete.action(on: [a, b]) == .remove([a, b]))
        #expect(SidebarKey.commandDelete.action(on: [a]) == .remove([a]))
        #expect(SidebarKey.commandDelete.action(on: []) == nil)
    }
}
