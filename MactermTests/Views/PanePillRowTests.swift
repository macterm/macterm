#if DEBUG
import AppKit
import GhosttyKit
@testable import Macterm
import SwiftUI
import Testing

/// The place of the pills in a terminal pane and the range of its scroll bar
/// (`PanePillRow`), in the real pane with a manual surface. The same for a
/// Markdown pane is in `MarkdownPaneTests`.
@MainActor
struct PanePillRowTests {
    /// Drags the knob of a scroller by `distance` (up is positive), with real
    /// events in the scroller's window.
    static func dragKnob(of scroller: NSScroller, by distance: CGFloat) throws {
        let window = try #require(scroller.window)
        // An overlay scroll bar takes a press only while it shows.
        (scroller.superview as? NSScrollView)?.flashScrollers()
        let knob = scroller.convert(scroller.rect(for: .knob), to: nil)
        let start = NSPoint(x: knob.midX, y: knob.midY)
        let end = NSPoint(x: start.x, y: start.y + distance)
        func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        // The scroller takes the events after the press in a loop of its own.
        try window.postEvent(event(.leftMouseDragged, end), atStart: false)
        try window.postEvent(event(.leftMouseUp, end), atStart: false)
        try window.sendEvent(event(.leftMouseDown, start))
    }

    static func pills(in view: NSView?) -> [NSRect] {
        guard let view else { return [] }
        view.layoutSubtreeIfNeeded()
        return PanePillTests.arrowViews(in: view).map { $0.convert($0.bounds, to: nil) }
    }

    @Test(arguments: [400, 120] as [CGFloat])
    func the_scroll_bar_starts_under_the_pills_and_reaches_the_first_and_last_row(height: CGFloat) async throws {
        let pane = Pane(projectPath: "/tmp", projectID: UUID())
        let host = SurfaceHost.window(UUID())
        let surface = SurfaceRegistry.shared.surface(for: pane, in: host)
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        let terminalContent = try #require(surface.terminal)
        let view = terminalContent.ensureNSView()
        view.holdSurfaceCreation()
        // The inset of a row that is gone: a new scroll view takes it, and a
        // row with no pill clears it.
        surface.scrollerTopInset = 37
        let scrollView = terminalContent.ensureScrollView()
        #expect(scrollView.scrollerInsets.top == 37)
        let state = TestModel.appState()
        func content(isZoomed: Bool) -> some View {
            TerminalPane(
                pane: pane, surface: surface, terminal: terminalContent, focused: false, isZoomed: isZoomed, onFocus: {}, onProcessExit: {},
                onAdaptiveBackgroundChange: { _ in }, onSplitRequest: { _, _ in }, onZoomRequest: {}
            ).environment(state).environment(\.paneHost, host)
        }
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 300, height: height),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let hosting = NSHostingView(rootView: content(isZoomed: false))
        window.contentView = hosting
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { window.contentView = nil }
        #expect(try await MarkdownMediaTests.poll { scrollView.window === window && scrollView.frame.height == height })
        let scroller = try #require(scrollView.verticalScroller)

        // With no pill, the scroll bar has the full height.
        #expect(try await MarkdownMediaTests.poll { scroller.frame.height == height })
        #expect(Self.pills(in: hosting).isEmpty)

        try #require(view.makeManualSurfaceForTesting())
        let core = try #require(view.surface)
        let lines = 1000
        let bytes = Array((0 ..< lines).map { "row \($0)" }.joined(separator: "\r\n").utf8)
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            ghostty_surface_feed(core, base, UInt(buffer.count))
        }
        let rows = try #require(view.surfaceSize).rows
        view.onScrollbarUpdate?(UInt64(lines), UInt64(lines) - UInt64(rows), UInt64(rows))
        let terminal = view.frame.size

        hosting.rootView = content(isZoomed: true)
        #expect(try await MarkdownMediaTests.poll { Self.pills(in: hosting).count == 1 && scroller.frame.height < height })
        let pill = try #require(Self.pills(in: hosting).first)
        #expect(abs(300 - pill.maxX - PanePillRow.edgePadding) < 1, "\(pill)")
        #expect(abs(height - pill.maxY - PanePillRow.edgePadding) < 1, "\(pill)")
        let track = scroller.convert(scroller.bounds, to: nil)
        #expect(abs(pill.minY - track.maxY - PanePillRow.scrollerGap) < 1, "pill \(pill), track \(track)")
        #expect(track.minY == 0)
        let ticks = try #require(scrollView.subviews.compactMap { $0 as? SearchTickOverlay }.first)
        #expect(ticks.frame == scroller.frame)
        #expect(view.frame.size == terminal, "the terminal keeps its size")

        func firstRow() -> String? {
            view.readText(scrollback: false)?.split(separator: "\n").first.map(String.init)
        }
        try Self.dragKnob(of: scroller, by: height)
        #expect(firstRow() == "row 0")
        try Self.dragKnob(of: scroller, by: -height)
        #expect(firstRow() == "row \(lines - Int(rows))")

        hosting.rootView = content(isZoomed: false)
        #expect(try await MarkdownMediaTests.poll { scroller.frame.height == height })
    }
}
#endif
