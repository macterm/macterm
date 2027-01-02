import AppKit
import Carbon
@testable import Macterm
import SwiftUI
import Testing

/// What ends the recording of a keybind (issue 1226), and that the field
/// shows it. Two fields run in a window that is not shown, with a
/// `HotkeyCaptureState` of their own: the key responders ask the shared one.
@MainActor
@Suite(.serialized)
struct HotkeyCaptureViewTests {
    @MainActor @Observable
    final class Model {
        let state = HotkeyCaptureState()
        var captured: [String] = []
        var clears = 0
        var showsFirst = true
        /// The binding of the first field: a table gives the view of a row to
        /// another row.
        var firstBinding = HotkeyBinding.action(.newTab)
        /// What each field drew last.
        @ObservationIgnored var drawsRecording: [HotkeyBinding: Bool] = [:]
    }

    private struct Fields: View {
        let model: Model

        var body: some View {
            VStack(spacing: 20) {
                if model.showsFirst { field(model.firstBinding) }
                field(.action(.closeTab))
            }
            .frame(width: 300, height: 100)
        }

        private func field(_ binding: HotkeyBinding) -> some View {
            let isCapturing = model.state.recording == binding
            model.drawsRecording[binding] = isCapturing
            return Button { model.state.recording = binding } label: {
                Text(verbatim: isCapturing ? "Press keys..." : "None").frame(width: 100, height: 20)
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .background(HotkeyCaptureView(
                binding: binding, isCapturing: isCapturing, state: model.state, overhang: 5,
                onClear: { model.clears += 1 },
                onCapture: { model.captured.append($0) }
            ))
        }
    }

    private static let first = HotkeyBinding.action(.newTab)
    private static let second = HotkeyBinding.action(.closeTab)
    /// In the window, from its bottom left: the fields are 20 pt high with
    /// 20 pt between them.
    private static let firstField = NSPoint(x: 150, y: 70)
    private static let secondField = NSPoint(x: 150, y: 30)

    @MainActor
    private struct Harness {
        let model = Model()
        let window: NSWindow

        /// Starts with a click on the first field.
        init() async throws {
            window = NSWindow(
                contentRect: NSRect(x: -10000, y: -10000, width: 300, height: 100),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: Fields(model: model))
            window.alphaValue = 0
            window.orderFrontRegardless()
            try await settle()
            try await click(HotkeyCaptureViewTests.firstField)
            try #require(model.state.recording == HotkeyCaptureViewTests.first)
            try #require(model.drawsRecording[HotkeyCaptureViewTests.first] == true)
        }

        func settle() async throws {
            try await Task.sleep(for: .milliseconds(150))
            window.contentView?.layoutSubtreeIfNeeded()
        }

        func click(_ point: NSPoint) async throws {
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try #require(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                ))
            }
            // A button that tracks the click reads the mouse-up from the queue.
            try window.postEvent(event(.leftMouseUp), atStart: false)
            try NSApp.sendEvent(event(.leftMouseDown))
            try await settle()
        }

        func press(_ keyCode: Int, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []) async throws {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
                keyCode: UInt16(keyCode)
            ))
            NSApp.sendEvent(event)
            try await settle()
        }

        func expectEnded(sourceLocation: SourceLocation = #_sourceLocation) {
            // What the key responders ask before they run a chord.
            #expect(!model.state.isCapturing, sourceLocation: sourceLocation)
            #expect(model.drawsRecording[HotkeyCaptureViewTests.first] == false, sourceLocation: sourceLocation)
        }
    }

    /// The chord after Escape is not recorded: it goes to its command.
    @Test
    func escape_ends_the_recording_and_the_next_chord_is_not_recorded() async throws {
        let h = try await Harness()
        defer { h.window.close() }
        try await h.press(kVK_Escape, "\u{1b}")
        h.expectEnded()
        try await h.press(kVK_ANSI_K, "k", [.command, .shift])
        #expect(h.model.captured.isEmpty)
        #expect(h.model.clears == 0)
    }

    @Test
    func a_chord_is_recorded_and_ends_the_recording() async throws {
        let h = try await Harness()
        defer { h.window.close() }
        try await h.press(kVK_ANSI_K, "k", [.command, .shift])
        h.expectEnded()
        #expect(h.model.captured == ["cmd+shift+k"])
    }

    /// A key with no modifier is no keybind, so the row waits for a chord.
    @Test
    func a_plain_key_keeps_the_recording() async throws {
        let h = try await Harness()
        defer { h.window.close() }
        try await h.press(kVK_ANSI_K, "k")
        #expect(h.model.state.recording == Self.first)
        #expect(h.model.captured.isEmpty)
    }

    @Test
    func a_bare_delete_clears_and_ends_the_recording() async throws {
        let h = try await Harness()
        defer { h.window.close() }
        try await h.press(kVK_Delete, "\u{7f}")
        h.expectEnded()
        #expect(h.model.clears == 1)
    }

    @Test
    func a_click_on_another_field_moves_the_recording_to_it() async throws {
        let h = try await Harness()
        defer { h.window.close() }
        try await h.click(Self.secondField)
        #expect(h.model.state.recording == Self.second)
        #expect(h.model.drawsRecording == [Self.first: false, Self.second: true])
    }

    @Test
    func a_click_outside_the_field_ends_the_recording() async throws {
        let h = try await Harness()
        defer { h.window.close() }
        try await h.click(NSPoint(x: 20, y: 50))
        h.expectEnded()
    }

    @Test
    func a_click_on_the_field_keeps_the_recording() async throws {
        let h = try await Harness()
        defer { h.window.close() }
        try await h.click(Self.firstField)
        #expect(h.model.state.recording == Self.first)
    }

    /// Another window or app in front, or the closed Settings window.
    @Test
    func a_window_that_is_not_key_any_more_ends_the_recording() async throws {
        let h = try await Harness()
        defer { h.window.close() }
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: h.window)
        try await h.settle()
        h.expectEnded()
    }

    /// Another Settings pane, a folded group or a search.
    @Test
    func a_row_that_goes_away_ends_the_recording() async throws {
        let h = try await Harness()
        defer { h.window.close() }
        h.model.showsFirst = false
        try await h.settle()
        #expect(h.model.state.recording == nil)
    }

    /// A table reuses the cell of a row that scrolled away for another row,
    /// in the window (issue 1609).
    @Test
    func a_view_that_another_row_takes_ends_the_recording() async throws {
        let h = try await Harness()
        defer { h.window.close() }
        h.model.firstBinding = .action(.splitRight)
        try await h.settle()
        #expect(h.model.state.recording == nil)
    }

    /// A view that leaves the window ends the recording.
    @Test
    func a_view_that_leaves_the_window_ends_the_recording() async throws {
        let h = try await Harness()
        defer { h.window.close() }
        let content = h.window.contentView
        h.window.contentView = nil
        #expect(content != nil)
        #expect(h.model.state.recording == nil)
    }
}
