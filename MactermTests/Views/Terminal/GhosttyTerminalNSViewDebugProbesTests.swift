#if DEBUG
import AppKit
@testable import Macterm
import Testing

/// The reads and the event of the debug actions `pane.scroll`,
/// `pane.explain` and `pane.quicklook` that need no live surface. The
/// e2e suite drives them against a real pane (`test_pane_scroll.py`).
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
