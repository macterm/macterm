import AppKit
import GhosttyKit
@testable import Macterm
import Testing

#if DEBUG
/// The frame that a picture of a pane is taken from (`PanePreviewCapture`),
/// on manual surfaces (no pty, no shell) in a window that is never on screen,
/// as the incubator's window.
@MainActor
struct PanePreviewTests {
    private func window() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1024, height: 768),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.orderOut(nil)
        return window
    }

    /// A pane of `size` with lines on colored backgrounds, no focus and a
    /// sleeping renderer, as a pane of a tab that no window shows.
    private func pane(in window: NSWindow, size: CGSize) throws -> (Pane, PaneSurface, GhosttyTerminalNSView) {
        let pane = Pane(projectPath: "/tmp", projectID: UUID())
        let surface = SurfaceRegistry.shared.surface(for: pane, in: .incubator)
        let scroll = try #require(surface.terminal).ensureScrollView()
        let view = try #require(surface.terminal).ensureNSView()
        view.holdSurfaceCreation()
        scroll.frame = NSRect(origin: .zero, size: size)
        try #require(window.contentView).addSubview(scroll)
        scroll.layoutSubtreeIfNeeded()
        try #require(view.makeManualSurfaceForTesting())
        let ghostty = try #require(view.surface)
        ghostty_surface_set_focus(ghostty, false)
        // A new surface starts visible. A wake and a park send the
        // occlusion of the window, which is not on screen.
        view.rendersForPreview = true
        view.rendersForPreview = false
        let text = (0 ..< 300).map {
            "\u{1b}[4\($0 % 7 + 1)mline \($0) " + String(repeating: "lorem ipsum dolor sit amet ", count: 3 + $0 % 5) + "\u{1b}[0m"
        }.joined(separator: "\r\n")
        Array(text.utf8).withUnsafeBufferPointer { buffer in
            buffer.baseAddress!.withMemoryRebound(to: CChar.self, capacity: buffer.count) {
                ghostty_surface_feed(ghostty, $0, UInt(buffer.count))
            }
        }
        return (pane, surface, view)
    }

    private func resize(_ view: GhosttyTerminalNSView, to size: CGSize) throws {
        var parent = view.superview
        while let next = parent, !(next is NSScrollView) {
            parent = next.superview
        }
        let scroll = try #require(parent)
        scroll.frame = NSRect(origin: .zero, size: size)
        scroll.layoutSubtreeIfNeeded()
    }

    /// Run the main run loop until `done` is true, for 3 s at most.
    private func wait(
        until done: () -> Bool,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let end = Date().addingTimeInterval(3)
        while !done(), Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        try #require(done(), sourceLocation: sourceLocation)
    }

    /// The painted pixels (alpha above 0) in the right tenth of the frame on
    /// the view's layer. The old grid of a narrower view leaves that strip
    /// empty, and the reflowed grid has text there.
    private func paintedAtRightEdge(of view: GhosttyTerminalNSView) throws -> Int {
        let surface = try #require(view.layer?.contents as? IOSurface)
        var seed: UInt32 = 0
        IOSurfaceLock(surface, [.readOnly], &seed)
        defer { IOSurfaceUnlock(surface, [.readOnly], &seed) }
        let width = IOSurfaceGetWidth(surface), height = IOSurfaceGetHeight(surface)
        let row = IOSurfaceGetBytesPerRow(surface)
        let base = IOSurfaceGetBaseAddress(surface).assumingMemoryBound(to: UInt8.self)
        var painted = 0
        for y in stride(from: 0, to: height, by: 2) {
            for x in stride(from: width * 9 / 10, to: width, by: 2) where base[y * row + x * 4 + 3] > 0 {
                painted += 1
            }
        }
        return painted
    }

    /// Run the main run loop until no frame came for 0.3 s, for 3 s at
    /// most.
    private func waitForQuiet(_ view: GhosttyTerminalNSView) throws {
        var last = view.shownFrame
        var quietSince = Date()
        try wait {
            if view.shownFrame != last {
                last = view.shownFrame
                quietSince = Date()
            }
            return Date().timeIntervalSince(quietSince) >= 0.3
        }
    }

    /// Resize a sleeping pane to 1200×900, and wait for its frame.
    private func resizeAsleep(_ view: GhosttyTerminalNSView) throws {
        try waitForQuiet(view)
        let before = view.shownFrame
        try resize(view, to: CGSize(width: 1200, height: 900))
        try wait { view.shownFrame != before }
    }

    /// Wake the pane, and draw the cells that the wake built. In the test
    /// host, no frame of the renderer thread came after a wake, so the test
    /// draws on the main thread.
    private func wake(_ view: GhosttyTerminalNSView) throws {
        let surface = try #require(view.surface)
        view.rendersForPreview = true
        try wait {
            ghostty_surface_draw(surface)
            return (try? paintedAtRightEdge(of: view)) ?? 0 > 0
        }
    }

    /// A frame that came while the renderer slept gives no picture. A frame
    /// after the wake gives one (issue 1103).
    @Test
    func a_frame_of_a_sleeping_renderer_gives_no_picture() throws {
        let window = window()
        defer { window.close() }
        let (pane, surface, view) = try pane(in: window, size: CGSize(width: 1024, height: 768))
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        try resizeAsleep(view)
        #expect(!view.frameIsWhole)
        #expect(PanePreviewCapture.capture(surface).image == nil)
        try wake(view)
        #expect(view.frameIsWhole)
        #expect(PanePreviewCapture.capture(surface).image != nil)
    }

    /// A picture is reused while no new frame is on the layer, and taken
    /// again after one, also when the new frame is in the same IOSurface.
    @Test
    func a_new_frame_takes_the_picture_again() throws {
        let window = window()
        defer { window.close() }
        let (pane, surface, view) = try pane(in: window, size: CGSize(width: 1024, height: 768))
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        try resizeAsleep(view)
        try wake(view)
        let first = PanePreviewCapture.capture(surface)
        try #require(first.image != nil)
        #expect(PanePreviewCapture.capture(surface, reusing: first).image === first.image)
        // The renderer draws in turn into its 3 IOSurfaces, and a frame from
        // the renderer thread can take a turn. Draw until a new frame is in
        // the IOSurface that the layer shows now, for 4 rounds at most.
        let ghostty = try #require(view.surface)
        let shown = try #require(view.layer?.contents as? IOSurface)
        for _ in 0 ..< 12 {
            ghostty_surface_draw(ghostty)
            if (view.layer?.contents as? IOSurface).map(IOSurfaceGetID) == IOSurfaceGetID(shown) { break }
        }
        let now = try #require(view.layer?.contents as? IOSurface)
        try #require(IOSurfaceGetID(now) == IOSurfaceGetID(shown))
        #expect(view.shownFrame != first.frame)
        let again = PanePreviewCapture.capture(surface, reusing: first)
        try #require(again.image != nil)
        #expect(again.image !== first.image)
    }

    /// A pane of a tab behind keeps a sampled color from before a change of
    /// the color space. Its preview draws the frames that the preview asks
    /// for, and they confirm the new color, so the border of the picture
    /// takes it too (UI review 1459).
    @Test
    func a_preview_confirms_the_color_of_a_pane_after_a_color_space_change() throws {
        let enabled = Preferences.shared.adaptiveTerminalChromeEnabled
        Preferences.shared.adaptiveTerminalChromeEnabled = true
        defer { Preferences.shared.adaptiveTerminalChromeEnabled = enabled }
        let window = window()
        defer { window.close() }
        let (pane, surface, view) = try pane(in: window, size: CGSize(width: 1024, height: 768))
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        let ghostty = try #require(view.surface)
        let green = "\u{1b}[48;2;28;160;60m\u{1b}[2J\u{1b}[H"
        Array(green.utf8).withUnsafeBufferPointer { buffer in
            buffer.baseAddress!.withMemoryRebound(to: CChar.self, capacity: buffer.count) {
                ghostty_surface_feed(ghostty, $0, UInt(buffer.count))
            }
        }
        try wake(view)
        var presented: NSColor??
        view.onAdaptiveBackgroundChange = { presented = .some($0) }
        view.sampledDominantBackgroundColor = NSColor(srgbRed: 0.8, green: 0.1, blue: 0.1, alpha: 1)

        AdaptiveTerminalChrome.shared.colorSpaceDidChange()
        let before = view.shownFrame
        try wait {
            ghostty_surface_draw(ghostty)
            return view.shownFrame != before
        }
        _ = PanePreviewCapture.capture(surface)
        _ = PanePreviewCapture.capture(surface)

        let confirmed = try #require(view.sampledDominantBackgroundColor)
        let sampled = try #require(confirmed.usingColorSpace(.sRGB))
        #expect(abs(sampled.redComponent - 28.0 / 255) < 1.5 / 255)
        #expect(abs(sampled.greenComponent - 160.0 / 255) < 1.5 / 255)
        #expect(abs(sampled.blueComponent - 60.0 / 255) < 1.5 / 255)
        // The pane presents the color as a pane in front does: a fill when it
        // is opaque, none under a translucent window.
        let shown = try #require(presented)
        #expect(shown == AdaptiveTerminalChrome.paneFill(confirmed))
    }

    /// A picture of a terminal has the cursor's row (issue 1219). The pane
    /// has 300 lines, so the cursor is on the last row of the screen.
    @Test
    func a_picture_has_the_cursor_row() throws {
        let window = window()
        defer { window.close() }
        let (pane, surface, view) = try pane(in: window, size: CGSize(width: 1024, height: 768))
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        try resizeAsleep(view)
        try wake(view)
        let row = try #require(PanePreviewCapture.capture(surface).cursorRow)
        #expect(row.upperBound > 0.9)
        #expect(row.upperBound - row.lowerBound < 0.1)
    }
}
#endif
