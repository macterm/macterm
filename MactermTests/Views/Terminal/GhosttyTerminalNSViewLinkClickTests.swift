import AppKit
import GhosttyKit
@testable import Macterm
import Testing

#if DEBUG
/// A Command-click on a path in the text of a manual surface (no pty, no
/// shell), in a window that is never on screen.
@MainActor
struct GhosttyTerminalNSViewLinkClickTests {
    /// libghostty looks for a link when the pointer comes to a cell, or when
    /// a modifier key goes to the pane with the keys. A pane without them
    /// gets no modifier key, so it learns of Command at the click (UI review
    /// 1254: the click only moved the focus).
    @Test(arguments: [NSEvent.ModifierFlags.command, []])
    func a_command_click_opens_the_link_under_a_pointer_that_does_not_move(flagsOfTheMove: NSEvent.ModifierFlags) async throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let view = GhosttyTerminalNSView(paneID: UUID(), workingDirectory: "/tmp", sessionName: "link-click-test")
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        view.holdSurfaceCreation()
        window.contentView = view
        try #require(view.makeManualSurfaceForTesting(callbacks: true))
        defer {
            view.destroySurface()
            window.close()
        }
        var opened: [String] = []
        view.onOpenLink = { text in
            opened.append(text)
            return true
        }
        let surface = try #require(view.surface)
        let text = Array(repeating: "./README.md", count: 30).joined(separator: "\r\n")
        Array(text.utf8).withUnsafeBufferPointer { buffer in
            buffer.baseAddress!.withMemoryRebound(to: CChar.self, capacity: buffer.count) {
                ghostty_surface_feed(surface, $0, UInt(buffer.count))
            }
        }
        let cell = ghostty_surface_size(surface)
        let scale = window.backingScaleFactor
        let place = NSPoint(x: Double(cell.cell_width_px) / scale * 5, y: 200)
        func event(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: place, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }

        try view.mouseDragged(with: event(.mouseMoved, flagsOfTheMove))
        try view.mouseDown(with: event(.leftMouseDown, .command))
        try view.mouseUp(with: event(.leftMouseUp, .command))
        for _ in 0 ..< 50 where opened.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(opened == ["./README.md"])
    }
}
#endif
