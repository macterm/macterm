import AppKit
@testable import Macterm
import Testing

/// ⌃⌘F where no terminal has the keys (issue 1498). The window counts its
/// `toggleFullScreen` and never goes to full screen.
@MainActor
struct FullScreenKeyResponderTests {
    private final class CountingWindow: NSWindow {
        var toggles = 0
        override func toggleFullScreen(_: Any?) {
            toggles += 1
        }
    }

    private func makeWindow() -> CountingWindow {
        let window = CountingWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 300, height: 200),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        return window
    }

    private func key(
        _ characters: String, _ modifiers: NSEvent.ModifierFlags, in window: NSWindow, isARepeat: Bool = false
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: isARepeat, keyCode: 3
        ))
    }

    @Test
    func the_chord_toggles_the_window_when_no_terminal_has_the_keys() throws {
        let state = TestModel.appState()
        let window = makeWindow()
        defer { window.close() }
        _ = state.canonicalWindowState(for: window, proposed: WindowState())
        let responder = FullScreenKeyResponder(appState: state)

        #expect(try responder.handle(key("f", [.control, .command], in: window)) == .handled)
        #expect(window.toggles == 1)
        // A held chord does not toggle back.
        #expect(try responder.handle(key("f", [.control, .command], in: window, isARepeat: true)) == .handled)
        #expect(window.toggles == 1)
        // Another chord goes on.
        #expect(try responder.handle(key("f", [.command], in: window)) == .passThrough)
        #expect(try responder.handle(key("g", [.control, .command], in: window)) == .passThrough)
        #expect(window.toggles == 1)
    }

    /// ghostty runs the keybind for its own terminal, so a second owner
    /// would toggle two times.
    @Test
    func a_terminal_with_the_keys_keeps_the_chord() throws {
        let state = TestModel.appState()
        let window = makeWindow()
        defer { window.close() }
        _ = state.canonicalWindowState(for: window, proposed: WindowState())
        let view = GhosttyTerminalNSView(paneID: UUID(), workingDirectory: "/tmp", sessionName: "full-screen-key-test")
        view.holdSurfaceCreation()
        window.contentView = view
        defer { view.destroySurface() }
        try #require(window.makeFirstResponder(view))

        #expect(try FullScreenKeyResponder(appState: state).handle(key("f", [.control, .command], in: window)) == .passThrough)
        #expect(window.toggles == 0)
    }

    /// Settings, an alert and the quick terminal are not main windows.
    @Test
    func another_window_passes_the_chord_on() throws {
        let window = makeWindow()
        defer { window.close() }
        let responder = FullScreenKeyResponder(appState: TestModel.appState())
        #expect(try responder.handle(key("f", [.control, .command], in: window)) == .passThrough)
        #expect(window.toggles == 0)
    }
}
