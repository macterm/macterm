#if DEBUG
import AppKit
import GhosttyKit
@testable import Macterm
import Testing

/// The reads and the event of the debug actions `pane.scroll`,
/// `pane.explain` and `pane.quicklook`. The selection row and Look Up read a
/// manual surface (`makeManualSurfaceForTesting`), with no pty and no
/// session. The e2e suite drives the scroll against a real pane
/// (`test_pane_scroll.py`).
@MainActor
struct GhosttyTerminalNSViewDebugProbesTests {
    private func makeView() -> GhosttyTerminalNSView {
        let view = GhosttyTerminalNSView(paneID: UUID(), workingDirectory: "/tmp", sessionName: "probe-test")
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        return view
    }

    @Test
    func the_scroll_event_is_precise_and_carries_the_delta() throws {
        let back = try #require(GhosttyTerminalNSView.preciseScrollEvent(deltaY: 12))
        #expect(back.type == .scrollWheel)
        #expect(back.hasPreciseScrollingDeltas)
        #expect(back.scrollingDeltaY == 12)
        #expect(back.scrollingDeltaX == 0)
        #expect(back.momentumPhase.isEmpty)

        let down = try #require(GhosttyTerminalNSView.preciseScrollEvent(deltaY: -3))
        #expect(down.scrollingDeltaY == -3)
    }

    /// A precise event carries whole points, so a fraction is rounded, not
    /// cut toward zero.
    @Test
    func the_scroll_event_rounds_a_fraction_to_the_nearest_point() throws {
        #expect(try #require(GhosttyTerminalNSView.preciseScrollEvent(deltaY: 12.5)).scrollingDeltaY == 13)
        #expect(try #require(GhosttyTerminalNSView.preciseScrollEvent(deltaY: -2.5)).scrollingDeltaY == -3)
        #expect(try #require(GhosttyTerminalNSView.preciseScrollEvent(deltaY: 0.4)).scrollingDeltaY == 0)
    }

    @Test
    func a_rect_goes_to_points_from_the_top_left() {
        let view = makeView()
        // A row 17 pt high whose bottom edge is 51 pt from the top.
        let row = view.topLeftRect(NSRect(x: 8, y: 349, width: 592, height: 17))
        #expect(row == MactermProtocol.ViewRect(x: 8, y: 34, width: 592, height: 17))
        let point = view.topLeftRect(NSRect(x: 8, y: 349, width: 0, height: 0))
        #expect(point == MactermProtocol.ViewRect(x: 8, y: 51, width: 0, height: 0))
    }

    /// A view in a window that is never on screen, with a manual surface:
    /// libghostty draws nothing, but it has the grid, the selection and the
    /// font. The hold keeps the window from starting a shell surface.
    private func makeLiveView() throws -> (GhosttyTerminalNSView, NSWindow) {
        let view = makeView()
        view.holdSurfaceCreation()
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 600, height: 400),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = view
        try #require(view.makeManualSurfaceForTesting())
        return (view, window)
    }

    /// Feed the text, wait until the grid has it, then select it all.
    private func feedAndSelectAll(_ view: GhosttyTerminalNSView, _ text: String) async throws {
        let surface = try #require(view.surface)
        let bytes = Array(text.utf8)
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            ghostty_surface_feed(surface, base, UInt(buffer.count))
        }
        for _ in 0 ..< 200 where view.readText(area: GHOSTTY_POINT_ACTIVE)?.contains("world") != true {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(view.readText(area: GHOSTTY_POINT_ACTIVE)?.contains("world") == true)
        view.sendBindingAction("select_all")
    }

    /// The selection's first row is the row of its first cell: the cursor
    /// on that cell has the same bottom edge and the same height
    /// (the IME point, like `tl_px_y`, is the bottom edge of the cell, from
    /// the top). The row runs to the right edge of the view, and Look Up
    /// takes the word there and points into that row.
    @Test
    func a_live_surface_gives_the_selection_row_and_the_quick_look_word() async throws {
        let (view, window) = try makeLiveView()
        defer {
            view.destroySurface()
            window.close()
        }
        #expect(view.selectionFirstRow() == nil)
        #expect(view.quickLookSelection() == nil)

        // The cursor goes back to the first cell, where the selection starts.
        try await feedAndSelectAll(view, "hello world\r\nsecond line\r\n\u{1B}[1;1H")
        let row = try #require(view.selectionFirstRow())
        var x: Double = 0, bottom: Double = 0, width: Double = 0, height: Double = 0
        try ghostty_surface_ime_point(#require(view.surface), &x, &bottom, &width, &height)
        try #require(height > 0)
        #expect(abs(row.minY - (view.bounds.height - bottom)) < 0.5)
        #expect(abs(row.height - height) < 0.5)
        // The IME x can be the middle of the cell, not its left edge.
        let cellWidth = try Double(ghostty_surface_size(#require(view.surface)).cell_width_px) / window.backingScaleFactor
        #expect(row.minX <= x && x - row.minX < cellWidth)
        #expect(row.maxX == view.bounds.maxX)

        let look = try #require(view.quickLookSelection())
        #expect(look.word == "hello")
        #expect(look.row == row)
        #expect(look.anchor.y >= row.minY - 1 && look.anchor.y <= row.maxY + 1)
        #expect(abs(look.anchor.x - row.minX) < 1)
    }

    @Test
    func a_view_with_no_surface_has_no_anchor_no_row_and_no_sub_row() {
        let view = makeView()
        #expect(view.scrollPrecisely(by: 20))
        #expect(view.subRowScrollPoints == 0)
        #expect(view.selectionFirstRow() == nil)
        #expect(view.quickLookSelection() == nil)
        #expect(view.explainPopover.anchor == nil)
    }
}
#endif
