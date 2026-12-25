import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// Which part of a Keymaps keybind takes a click: the clear badge clears the
/// keybind, and the rest of the field records (issue 1220). The real button
/// runs in a grouped form in a window that is not shown, because the view
/// that takes a click is a fact of the laid-out view.
@MainActor
@Suite(.serialized)
struct KeybindButtonTests {
    @MainActor
    private final class Clicks {
        var records = 0
        var clears = 0
    }

    @MainActor
    private struct Harness {
        let clicks = Clicks()
        let window: NSWindow
        let tracker: RowHoverTracker.TrackerView

        init(shortcut: String = "cmd+shift+k", isUnmapped: Bool = false) async throws {
            let size = CGSize(width: 400, height: 120)
            window = NSWindow(
                contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: size),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            let clicks = clicks
            window.contentView = NSHostingView(rootView: Form {
                HStack {
                    Text(verbatim: "Action")
                    Spacer()
                    KeybindButton(
                        shortcut: shortcut, isCapturing: false, isUnmapped: isUnmapped,
                        onRecord: { clicks.records += 1 },
                        onClear: { clicks.clears += 1 }
                    )
                    .frame(width: 150)
                }
            }
            .formStyle(.grouped))
            window.alphaValue = 0
            window.orderFrontRegardless()
            try await Task.sleep(for: .milliseconds(300))
            window.contentView?.layoutSubtreeIfNeeded()
            let content = try #require(window.contentView)
            tracker = try #require(Self.tracker(in: content))
        }

        private static func tracker(in view: NSView) -> RowHoverTracker.TrackerView? {
            if let view = view as? RowHoverTracker.TrackerView { return view }
            return view.subviews.lazy.compactMap { tracker(in: $0) }.first
        }

        /// The tracked area reaches 5 pt past the field on each side.
        var field: NSRect { tracker.convert(tracker.bounds, to: nil).insetBy(dx: 5, dy: 5) }

        func hover() async throws {
            tracker.onHoverChanged?(true)
            try await Task.sleep(for: .milliseconds(200))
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
            try window.sendEvent(event(.leftMouseDown))
            for _ in 0 ..< 25 where clicks.records + clicks.clears == 0 {
                try await Task.sleep(for: .milliseconds(20))
            }
        }
    }

    /// Points of the badge, from the field's top-right corner.
    @Test(arguments: [CGSize(width: -2, height: -2), CGSize(width: 2, height: 2), CGSize(width: -5, height: -5)])
    func a_click_on_the_badge_clears_and_does_not_record(offset: CGSize) async throws {
        let h = try await Harness()
        defer { h.window.close() }
        try await h.hover()
        let point = NSPoint(x: h.field.maxX + offset.width, y: h.field.maxY + offset.height)
        try await h.click(point)
        #expect(h.clicks.clears == 1)
        #expect(h.clicks.records == 0)
    }

    /// A press can come before the view has the hover: the pointer is on the
    /// badge, and the badge is not drawn yet.
    @Test(arguments: [CGFloat(-2), -5])
    func a_click_on_the_badge_before_the_hover_clears_and_does_not_record(inset: CGFloat) async throws {
        let h = try await Harness()
        defer { h.window.close() }
        try await h.click(NSPoint(x: h.field.maxX + inset, y: h.field.maxY + inset))
        #expect(h.clicks.clears == 1)
        #expect(h.clicks.records == 0)
    }

    /// The click that activates the window clears a keybind whose badge shows,
    /// so the badge must show while another app is in front.
    @Test
    func the_badge_follows_the_hover_while_another_app_is_in_front() async throws {
        let h = try await Harness()
        defer { h.window.close() }
        #expect(h.tracker.trackingAreas.contains { $0.options.contains(.activeAlways) })
    }

    @Test(arguments: [CGFloat(0.1), 0.5, 0.8])
    func a_click_on_the_rest_of_the_field_records(x: CGFloat) async throws {
        let h = try await Harness()
        defer { h.window.close() }
        try await h.hover()
        try await h.click(NSPoint(x: h.field.minX + h.field.width * x, y: h.field.midY))
        #expect(h.clicks.records == 1)
        #expect(h.clicks.clears == 0)
    }

    /// A field with no keybind has no badge: its corner records too.
    @Test
    func a_click_on_the_corner_of_an_unmapped_field_records() async throws {
        let h = try await Harness(shortcut: "disabled", isUnmapped: true)
        defer { h.window.close() }
        try await h.hover()
        try await h.click(NSPoint(x: h.field.maxX - 5, y: h.field.maxY - 5))
        #expect(h.clicks.records == 1)
        #expect(h.clicks.clears == 0)
    }
}
