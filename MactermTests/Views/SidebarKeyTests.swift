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

    /// A selection change of the `List` gives the keys only inside a click
    /// of the left button on the outline view (`SidebarKeyFocus.isClick`).
    @Test @MainActor
    func only_a_click_on_the_outline_view_counts() {
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 400, height: 300),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        // In a scroll view on the right half, as the `List`'s outline view is.
        let scroll = NSScrollView(frame: NSRect(x: 200, y: 0, width: 200, height: 300))
        let outline = NSOutlineView(frame: scroll.bounds)
        outline.addTableColumn(NSTableColumn(identifier: .init("c")))
        scroll.documentView = outline
        window.contentView?.addSubview(scroll)
        window.contentView?.layoutSubtreeIfNeeded()
        func event(_ type: NSEvent.EventType, at point: NSPoint) -> NSEvent? {
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )
        }
        let inside = outline.convert(NSPoint(x: outline.visibleRect.midX, y: outline.visibleRect.midY), to: nil)
        let outside = NSPoint(x: 50, y: 50)
        #expect(SidebarKeyFocus.isClick(event(.leftMouseDown, at: inside), on: outline))
        #expect(SidebarKeyFocus.isClick(event(.leftMouseUp, at: inside), on: outline))
        #expect(!SidebarKeyFocus.isClick(event(.leftMouseDown, at: outside), on: outline))
        #expect(!SidebarKeyFocus.isClick(event(.rightMouseDown, at: inside), on: outline))
        #expect(!SidebarKeyFocus.isClick(nil, on: outline))
        let keyDown = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "1", charactersIgnoringModifiers: "1", isARepeat: false, keyCode: 18
        )
        #expect(!SidebarKeyFocus.isClick(keyDown, on: outline))
    }
}
