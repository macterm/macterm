import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The place and the shape of the remove button (−) of Edit Panels (Ethan, UI
/// reviews 0985, 0998 and 1005): it is a circle, its center is on the panel's top-left corner, and the part outside
/// the panel draws and takes a click. The real project screen runs in a
/// window that is not shown, because both are facts of the laid-out view.
@MainActor
@Suite(.serialized)
struct PanelEditChromeTests {
    @MainActor
    private struct Harness {
        let state: AppState
        let windowState: WindowState
        let window: NSWindow
        /// The top-left corner of the project panel, from the window's top left.
        let corner: CGPoint

        var isOnScreen: Bool {
            windowState.panelEdit?.arrangement.screen.contains { $0.panel == PanelOffer.project.id } == true
        }
    }

    /// The project screen in edit mode. The window is lower than the panels,
    /// so the grid starts at the top with its padding.
    private func makeHarness() async throws -> Harness {
        let state = TestModel.appState()
        let project = TestModel.project(state)
        let size = CGSize(width: 900, height: 170)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: size),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let windowState = state.canonicalWindowState(for: window, proposed: WindowState(activeProjectID: project.id))
        state.noteKeyWindow(windowState)
        state.showProjectScreen(project, in: windowState)
        state.beginEditingPanels(in: windowState)
        window.contentView = NSHostingView(
            rootView: EmptyProjectView(project: project)
                .environment(state)
                .environment(windowState)
                .environment(TestModel.projectStore(state))
        )
        window.appearance = NSAppearance(named: .aqua)
        window.alphaValue = 0
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(300))
        window.contentView?.layoutSubtreeIfNeeded()

        let screen = ProjectPanelGrid.screen(for: project, appState: state, window: windowState)
        let layout = ProjectScreenGrid.layout(screen.placed, width: size.width)
        let frame = try #require(layout.frames.first { $0.panel == PanelOffer.project.id })
        let top = ProjectScreenGrid.padding + frame.rect.minY
        let left = try Self.firstInk(in: #require(window.contentView), y: top + frame.rect.height / 2)
        return Harness(
            state: state, windowState: windowState, window: window,
            corner: CGPoint(x: left, y: top)
        )
    }

    private static func capture(_ view: NSView) throws -> (rep: NSBitmapImageRep, scale: CGFloat) {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return (rep, CGFloat(rep.pixelsWide) / view.bounds.width)
    }

    /// The left edge of the panel's outline, in the row of pixels at `y`:
    /// the first pixel that is not the background. The grid is centered, and
    /// a Mac with no trackpad (CI) has a scroller that takes width from it,
    /// so the edge is measured and not calculated.
    private static func firstInk(in view: NSView, y: CGFloat) throws -> CGFloat {
        let (rep, scale) = try capture(view)
        func channels(_ x: Int) -> [CGFloat] {
            guard let color = rep.colorAt(x: x, y: Int(y * scale))?.usingColorSpace(.sRGB) else { return [] }
            return [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent]
        }
        let background = channels(0)
        let first = (0 ..< rep.pixelsWide).first { x in
            zip(channels(x), background).contains { abs($0 - $1) > 0.2 }
        }
        return try CGFloat(#require(first, "the panel has an outline")) / scale
    }

    /// Click at `offset` from the corner, and say whether the panel went.
    private func removes(at offset: CGSize) async throws -> Bool {
        let h = try await makeHarness()
        defer { h.window.close() }
        try #require(h.isOnScreen)
        let height = try #require(h.window.contentView).bounds.height
        let point = NSPoint(x: h.corner.x + offset.width, y: height - h.corner.y - offset.height)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: h.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        // The click's tracking reads the mouse-up from the event queue.
        try h.window.postEvent(event(.leftMouseUp), atStart: false)
        try h.window.sendEvent(event(.leftMouseDown))
        for _ in 0 ..< 25 where h.isOnScreen {
            try await Task.sleep(for: .milliseconds(20))
        }
        return !h.isOnScreen
    }

    /// The button's center, and points of its circle (about 24 pt wide) on
    /// each side of the corner.
    @Test(arguments: [
        CGSize.zero,
        CGSize(width: -6, height: -6), CGSize(width: 6, height: -6),
        CGSize(width: -6, height: 6), CGSize(width: 6, height: 6),
    ])
    func a_click_on_each_part_of_the_button_removes_the_panel(offset: CGSize) async throws {
        #expect(try await removes(at: offset), "\(offset)")
    }

    /// The button is as wide as it is high: the ends of a capsule, 15 pt to
    /// each side of the corner, are not part of it.
    @Test(arguments: [CGFloat(-15), 15])
    func a_click_beside_the_circle_removes_nothing(x: CGFloat) async throws {
        #expect(try await !removes(at: CGSize(width: x, height: 0)), "\(x)")
    }

    /// The panel's own content is not the button: its title and its icon
    /// start under the circle.
    @Test
    func a_click_inside_the_panel_removes_nothing() async throws {
        #expect(try await !removes(at: CGSize(width: 15, height: 18)))
    }

    /// The glyph draws on both sides of the panel's edge, centered on the
    /// corner. A capture of a view has no glass, so the glyph stands for the
    /// button.
    @Test
    func the_glyph_draws_across_the_corner() async throws {
        let h = try await makeHarness()
        defer { h.window.close() }
        let (rep, scale) = try Self.capture(#require(h.window.contentView))
        /// Whether black ink is at `x` from the corner, 2 pt up or down.
        func hasInk(_ x: CGFloat) -> Bool {
            stride(from: CGFloat(-2), through: 2, by: 0.5).contains { y in
                let color = rep.colorAt(x: Int((h.corner.x + x) * scale), y: Int((h.corner.y + y) * scale))?
                    .usingColorSpace(.sRGB)
                return color.map { $0.alphaComponent > 0.5 && $0.brightnessComponent < 0.3 } ?? false
            }
        }
        #expect(hasInk(-3), "the part outside the panel")
        #expect(hasInk(3), "the part inside the panel")
    }
}
