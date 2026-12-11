#if DEBUG
import AppKit
import GhosttyKit
@testable import Macterm
import Testing

/// The pinch of a pane's picture on a manual surface
/// (`makeManualSurfaceForTesting`), with no pty and no session: each event
/// sends the zoom at once, and the layer shows the zoom as asked while the
/// pinch moves.
@MainActor
struct PaneZoomControllerTests {
    /// A view with a manual surface, in a window that is never on screen.
    private func makeLiveView() throws -> (GhosttyTerminalNSView, NSWindow) {
        let view = GhosttyTerminalNSView(paneID: UUID(), workingDirectory: "/tmp", sessionName: "zoom-test")
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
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

    /// A zoom out must get frames with the text at the edges while the
    /// fingers move, so libghostty gets each step, not only the last.
    @Test
    func each_pinch_event_sends_the_zoom_at_once() throws {
        let (view, window) = try makeLiveView()
        defer {
            view.destroySurface()
            window.close()
        }
        let zoom = view.pictureZoom
        zoom.pinch(by: 1, at: CGPoint(x: 300, y: 200))
        #expect(zoom.isZoomed)
        #expect(zoom.isSent)
        zoom.pinch(by: -0.25, at: CGPoint(x: 300, y: 200))
        #expect(zoom.zoom.scale == 1.5)
        #expect(zoom.isSent)
        zoom.reset()
        #expect(!zoom.isZoomed)
    }

    /// While the pinch moves, the layer scale is the scale as asked, the same
    /// on both axes. A whole-pixel cell cannot give 1.03 (one pixel of a cell
    /// of 16 to 40 pixels is a step of 2.5% or more), so the drawn zoom
    /// would step here. The frame on the layer is still the one at 1x: a new
    /// frame comes on a later turn of the main thread.
    @Test
    func a_moving_pinch_shows_the_scale_as_asked() throws {
        let (view, window) = try makeLiveView()
        defer {
            view.destroySurface()
            window.close()
        }
        let layer = try #require(view.layer)
        view.pictureZoom.pinch(by: 0.03, at: CGPoint(x: 100, y: 100))
        #expect(abs(layer.transform.m11 - 1.03) < 1e-9)
        #expect(abs(layer.transform.m22 - 1.03) < 1e-9)
        view.pictureZoom.reset()
    }

    /// The last event of a trackpad gesture ends the pinch at once, and the
    /// layer moves to the drawn zoom (at once with Reduce Motion).
    @Test
    func the_ended_phase_ends_the_pinch() throws {
        let (view, window) = try makeLiveView()
        defer {
            view.destroySurface()
            window.close()
        }
        let zoom = view.pictureZoom
        zoom.pinch(by: 0.5, at: CGPoint(x: 300, y: 200), phase: .moves)
        #expect(zoom.isPinching)
        zoom.pinch(by: 0.1, at: CGPoint(x: 300, y: 200), phase: .ended)
        #expect(!zoom.isPinching)
        #expect(zoom.isSent)
        #expect(zoom.isEasing == !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        zoom.reset()
        #expect(!zoom.isEasing)
    }

    /// A pause of the fingers in a trackpad gesture does not end the pinch.
    /// Input with no phases ends `settleDelay` after its last event.
    @Test
    func only_input_with_no_phases_ends_after_the_settle_delay() async throws {
        let (view, window) = try makeLiveView()
        defer {
            view.destroySurface()
            window.close()
        }
        let zoom = view.pictureZoom
        zoom.pinch(by: 0.5, at: CGPoint(x: 300, y: 200), phase: .moves)
        try await Task.sleep(for: .seconds(PaneZoomController.settleDelay * 3))
        #expect(zoom.isPinching)
        zoom.pinch(by: 0.1, at: CGPoint(x: 300, y: 200), phase: .unphased)
        let deadline = Date().addingTimeInterval(5)
        while zoom.isPinching, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!zoom.isPinching)
        zoom.reset()
    }

    /// A pinch that ends at 1x has nothing to move, and a resize stops a move.
    @Test
    func no_ease_at_one_x_and_a_resize_stops_the_ease() throws {
        let (view, window) = try makeLiveView()
        defer {
            view.destroySurface()
            window.close()
        }
        let zoom = view.pictureZoom
        zoom.pinch(by: 0.5, at: CGPoint(x: 300, y: 200), phase: .moves)
        zoom.pinch(by: -0.5, at: CGPoint(x: 300, y: 200), phase: .ended)
        #expect(!zoom.isZoomed)
        #expect(!zoom.isEasing)
        zoom.pinch(by: 0.5, at: CGPoint(x: 300, y: 200), phase: .ended)
        zoom.viewWillResize()
        #expect(!zoom.isEasing)
        zoom.reset()
    }

    @Test
    func the_settle_curve_starts_fast_and_lands_on_the_drawn_view() {
        #expect(PaneZoomController.easeOut(0) == 0)
        #expect(PaneZoomController.easeOut(1) == 1)
        #expect(PaneZoomController.easeOut(-1) == 0)
        #expect(PaneZoomController.easeOut(3) == 1)
        #expect(PaneZoomController.easeOut(0.5) > 0.5)
    }
}
#endif
