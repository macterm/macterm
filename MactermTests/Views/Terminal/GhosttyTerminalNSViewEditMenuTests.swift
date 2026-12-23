#if DEBUG
import AppKit
import GhosttyKit
@testable import Macterm
import Testing

/// Edit → Copy and Paste in a terminal pane. The pane validates the menu's
/// own items, so the tests give it items with the standard actions and read
/// what it sets. The surface is manual (`makeManualSurfaceForTesting`), and
/// the pasteboard is the test's own.
@MainActor
struct GhosttyTerminalNSViewEditMenuTests {
    private func makeLiveView() throws -> (GhosttyTerminalNSView, NSWindow) {
        let view = GhosttyTerminalNSView(paneID: UUID(), workingDirectory: "/tmp", sessionName: "edit-menu-test")
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        view.holdSurfaceCreation()
        view.pasteboard = NSPasteboard.withUniqueName()
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 600, height: 400),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = view
        try #require(view.makeManualSurfaceForTesting())
        return (view, window)
    }

    /// An item as SwiftUI builds it, with a key that the pane must replace.
    private func menuItem(_ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: "", action: action, keyEquivalent: "x")
        item.keyEquivalentModifierMask = [.option]
        return item
    }

    /// The key that ghostty's loaded config gives `action`.
    private func ghosttyKey(_ action: String) -> (String, NSEvent.ModifierFlags) {
        let item = NSMenuItem()
        GhosttyKeyEquivalent.apply(action: action, in: GhosttyApp.shared.config, to: item)
        return (item.keyEquivalent, item.keyEquivalentModifierMask)
    }

    private func feed(_ view: GhosttyTerminalNSView, _ text: String) throws {
        let surface = try #require(view.surface)
        let bytes = Array(text.utf8)
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            ghostty_surface_feed(surface, base, UInt(buffer.count))
        }
    }

    @Test
    func copy_is_on_with_a_selection_and_shows_ghosttys_key() async throws {
        let (view, window) = try makeLiveView()
        defer {
            view.pasteboard.releaseGlobally()
            view.destroySurface()
            window.close()
        }
        let copy = menuItem(#selector(GhosttyTerminalNSView.copy(_:)))
        #expect(!view.validateMenuItem(copy))
        let key = ghosttyKey("copy_to_clipboard")
        #expect(copy.keyEquivalent == key.0)
        #expect(copy.keyEquivalentModifierMask == key.1)

        try feed(view, "hello world\r\n")
        for _ in 0 ..< 200 where view.readText(area: GHOSTTY_POINT_ACTIVE)?.contains("world") != true {
            try await Task.sleep(for: .milliseconds(10))
        }
        view.sendBindingAction("select_all")
        #expect(view.validateMenuItem(copy))
    }

    @Test
    func paste_is_on_when_the_pasteboard_has_content_and_shows_ghosttys_key() throws {
        let (view, window) = try makeLiveView()
        defer {
            view.pasteboard.releaseGlobally()
            view.destroySurface()
            window.close()
        }
        let paste = menuItem(#selector(GhosttyTerminalNSView.paste(_:)))
        #expect(!view.validateMenuItem(paste))
        let key = ghosttyKey("paste_from_clipboard")
        #expect(paste.keyEquivalent == key.0)
        #expect(paste.keyEquivalentModifierMask == key.1)

        view.pasteboard.clearContents()
        view.pasteboard.setString("text", forType: .string)
        #expect(view.validateMenuItem(paste))
    }

    /// A pane with no surface has nothing to copy and nowhere to paste.
    @Test
    func a_pane_with_no_surface_has_copy_and_paste_off() {
        let view = GhosttyTerminalNSView(paneID: UUID(), workingDirectory: "/tmp", sessionName: "edit-menu-test")
        view.pasteboard = NSPasteboard.withUniqueName()
        defer { view.pasteboard.releaseGlobally() }
        view.pasteboard.setString("text", forType: .string)
        #expect(!view.validateMenuItem(menuItem(#selector(GhosttyTerminalNSView.copy(_:)))))
        #expect(!view.validateMenuItem(menuItem(#selector(GhosttyTerminalNSView.paste(_:)))))
    }

    private func keyDown(_ key: String, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
            context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 8
        ))
    }

    /// A chord with ⌘, ⌃ or ⌥ goes back to ghostty. A click, or Return in
    /// the open menu, runs the action.
    @Test
    func only_a_chord_with_a_modifier_goes_back_to_ghostty() throws {
        for flags: NSEvent.ModifierFlags in [.command, .control, .option, [.command, .shift]] {
            #expect(try EditMenuInvocation.chord(keyDown("c", flags)) != nil, "\(flags)")
        }
        #expect(try EditMenuInvocation.chord(keyDown("\r", [])) == nil)
        #expect(try EditMenuInvocation.chord(keyDown("c", .shift)) == nil)
        #expect(EditMenuInvocation.chord(nil) == nil)
        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 0
        ))
        #expect(EditMenuInvocation.chord(click) == nil)
    }
}
#endif
