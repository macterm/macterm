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

    /// A view with a manual surface, in a window that is never on screen.
    /// The surface has the grid, the selection and the font. The hold on the
    /// view stops the window from starting a shell surface.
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

    private func feed(_ view: GhosttyTerminalNSView, _ text: String) throws {
        let surface = try #require(view.surface)
        let bytes = Array(text.utf8)
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            ghostty_surface_feed(surface, base, UInt(buffer.count))
        }
    }

    /// Poll `read` until it gives a value that `done` accepts, for at most 2 s.
    private func poll<T>(_ read: () -> T?, until done: (T) -> Bool) async throws -> T? {
        for _ in 0 ..< 200 {
            if let value = read(), done(value) { return value }
            try await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    /// The selection's first row starts at the selection's first cell and
    /// goes to the right edge of the view. A selection that starts one row
    /// lower and three columns to the right gives a row one cell height
    /// lower and three cell widths to the right. Look Up takes the word at
    /// the first cell and points into its row.
    @Test
    func a_live_surface_gives_the_selection_row_and_the_quick_look_word() async throws {
        let (view, window) = try makeLiveView()
        defer {
            view.destroySurface()
            window.close()
        }
        #expect(view.selectionFirstRow() == nil)
        #expect(view.quickLookSelection() == nil)

        try feed(view, "hello world\r\nsecond line\r\n")
        _ = try #require(await poll {
            view.readText(area: GHOSTTY_POINT_ACTIVE)
        } until: {
            $0.contains("world")
        })
        view.sendBindingAction("select_all")
        let first = try #require(view.selectionFirstRow())
        #expect(abs(first.maxX - view.bounds.maxX) < 0.5)

        let look = try #require(view.quickLookSelection())
        #expect(look.word == "hello")
        #expect(look.row == first)
        #expect(look.anchor.y >= first.minY - 1 && look.anchor.y <= first.maxY + 1)
        #expect(abs(look.anchor.x - first.minX) < 1)

        // A one-cell selection at the cursor, on row 2, column 4.
        let size = try ghostty_surface_size(#require(view.surface))
        let scale = window.backingScaleFactor
        let cellWidth = CGFloat(size.cell_width_px) / scale
        let cellHeight = CGFloat(size.cell_height_px) / scale
        try feed(view, "\u{1B}[2;4H")
        let second = try #require(await poll { () -> NSRect? in
            view.sendBindingAction("clear_selection")
            view.sendBindingAction("start_selection")
            return view.selectionFirstRow()
        } until: {
            $0.minY < first.minY - 1
        })
        #expect(abs(first.minY - second.minY - cellHeight) < 0.5)
        #expect(abs(second.minX - first.minX - 3 * cellWidth) < 0.5)
        #expect(abs(second.maxX - view.bounds.maxX) < 0.5)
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
