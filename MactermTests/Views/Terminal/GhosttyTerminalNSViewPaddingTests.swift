#if DEBUG
import AppKit
import GhosttyKit
import IOSurface
@testable import Macterm
import Testing

/// A new window padding in the settings, on a manual surface
/// (`makeManualSurfaceForTesting`) with no pty and no session. The tests change
/// the padding that all suites share, so no test here is `async`: another test
/// on the main actor would see the changed padding.
@MainActor
struct GhosttyTerminalNSViewPaddingTests {
    /// Sets the horizontal padding of the settings to each value of
    /// `paddings` for a view of `width` points, then to the default. Each
    /// change reloads the config of the app, as the padding field does.
    /// Returns the grid before and after `paddings`, and the size at the end.
    private func update(width: CGFloat, paddings: [Int]) throws
        -> (before: ghostty_surface_size_s, after: ghostty_surface_size_s, last: ghostty_surface_size_s, viewWidthPx: UInt32)
    {
        let frame = NSRect(x: 0, y: 0, width: width, height: 400)
        let view = GhosttyTerminalNSView(paneID: UUID(), workingDirectory: "/tmp", sessionName: "padding-test")
        view.frame = frame
        view.holdSurfaceCreation()
        let window = NSWindow(
            contentRect: frame.offsetBy(dx: -10000, dy: -10000),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer {
            view.destroySurface()
            window.close()
        }
        try #require(view.makeManualSurfaceForTesting())
        let surface = try #require(view.surface)

        let preferences = Preferences.shared
        let original = preferences.terminalPaddingX
        defer { preferences.terminalPaddingX = original }
        preferences.terminalPaddingX = TerminalSettings.defaults.paddingX
        let before = ghostty_surface_size(surface)
        for padding in paddings {
            preferences.terminalPaddingX = padding
        }
        let after = ghostty_surface_size(surface)
        preferences.terminalPaddingX = TerminalSettings.defaults.paddingX
        return (before, after, ghostty_surface_size(surface), UInt32(view.convertToBacking(view.bounds).width))
    }

    /// 200 points hold no text between two paddings of 90 points. The
    /// surface keeps its columns, and takes the size of its view again when
    /// the padding is small again. The same padding again, and a larger one,
    /// keep them too.
    @Test
    func a_narrow_view_keeps_its_grid_under_a_large_padding() throws {
        let sizes = try update(width: 200, paddings: [90, 90, 100])
        #expect(UInt32(sizes.before.columns) >= SurfaceSizeGate.minimumColumns)
        #expect(sizes.after.columns == sizes.before.columns)
        #expect(sizes.after.rows == sizes.before.rows)
        #expect(sizes.last.width_px == sizes.viewWidthPx)
        #expect(sizes.last.columns == sizes.before.columns)
    }

    /// The padding field goes up by one point for each click. The columns
    /// go down while the view has room, and never under the minimum.
    @Test
    func a_narrow_view_keeps_a_readable_grid_under_many_small_steps() throws {
        let sizes = try update(width: 200, paddings: Array(13 ... 102))
        #expect(UInt32(sizes.after.columns) >= SurfaceSizeGate.minimumColumns)
        #expect(sizes.last.columns == sizes.before.columns)
    }

    /// The columns are fewer, so the padding reached the open surface (fork
    /// patch 0035).
    @Test
    func a_wide_view_keeps_its_size_and_takes_a_large_padding() throws {
        let sizes = try update(width: 900, paddings: [90])
        #expect(sizes.after.width_px == sizes.viewWidthPx)
        #expect(sizes.after.columns < sizes.before.columns)
        #expect(UInt32(sizes.after.columns) >= SurfaceSizeGate.minimumColumns)
    }

    /// A view that is smaller than its two paddings on one axis. The surface
    /// keeps its grid, and its frame has the size of the view: the top left
    /// part of the picture, with each cell at its true size and place. The
    /// first view has room for both paddings.
    @Test(arguments: [
        (size: CGSize(width: 250, height: 250), paddingX: 12, paddingY: 12),
        (size: CGSize(width: 60, height: 300), paddingX: 40, paddingY: 12),
        (size: CGSize(width: 300, height: 60), paddingX: 12, paddingY: 40),
    ])
    func a_view_smaller_than_its_paddings_draws_cells_at_their_true_size(
        size: CGSize, paddingX: Int, paddingY: Int
    ) throws {
        let preferences = Preferences.shared
        let original = preferences.terminalSettings
        defer {
            preferences.terminalPaddingX = original.paddingX
            preferences.terminalPaddingY = original.paddingY
        }
        preferences.terminalPaddingX = paddingX
        preferences.terminalPaddingY = paddingY

        let view = GhosttyTerminalNSView(paneID: UUID(), workingDirectory: "/tmp", sessionName: "padding-test")
        view.holdSurfaceCreation()
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 300, height: 300),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        view.frame = NSRect(x: 0, y: 0, width: 300, height: 300)
        window.contentView?.addSubview(view)
        defer {
            view.destroySurface()
            window.close()
        }
        try #require(view.makeManualSurfaceForTesting())
        let surface = try #require(view.surface)
        // The window is not on screen, so the renderer sleeps without this.
        view.rendersForPreview = true
        view.setFrameSize(size)

        // A red full block in the first cell, with the cursor hidden. It is a
        // glyph, because a wrong projection moves and presses the glyphs, but
        // not the cell backgrounds.
        let text = Array("\u{1B}[?25l\u{1B}[H\u{1B}[38;2;255;0;0m█\u{1B}[0m".utf8)
        text.withUnsafeBytes { buffer in
            guard let base = buffer.bindMemory(to: CChar.self).baseAddress else { return }
            ghostty_surface_feed(surface, base, UInt(buffer.count))
        }

        let cells = ghostty_surface_size(surface)
        let backing = view.convertToBacking(view.bounds).size
        let scale = backing.width / size.width
        let origin = CGPoint(x: CGFloat(paddingX) * scale, y: CGFloat(paddingY) * scale)
        let expected = CGRect(
            origin: origin, size: CGSize(width: Int(cells.cell_width_px), height: Int(cells.cell_height_px))
        ).intersection(CGRect(origin: .zero, size: backing))
        var drawn: CGRect?
        let deadline = ContinuousClock.now + .seconds(5)
        while drawn != expected, ContinuousClock.now < deadline {
            ghostty_surface_draw(surface)
            // A frame from before the resize does not count.
            if let frame = view.layer?.contents as? IOSurface,
               frame.width == Int(backing.width), frame.height == Int(backing.height)
            {
                drawn = redArea(of: frame)
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        #expect(drawn == expected)
    }

    /// The bounds of the red pixels of a BGRA8 frame.
    private func redArea(of frame: IOSurface) -> CGRect? {
        frame.lock(options: .readOnly, seed: nil)
        defer { frame.unlock(options: .readOnly, seed: nil) }
        let base = frame.baseAddress.assumingMemoryBound(to: UInt8.self)
        var area: CGRect?
        for y in 0 ..< frame.height {
            for x in 0 ..< frame.width {
                let pixel = base + y * frame.bytesPerRow + x * 4
                guard pixel[2] > 100, pixel[1] < 90, pixel[0] < 90 else { continue }
                let point = CGRect(x: x, y: y, width: 1, height: 1)
                area = area?.union(point) ?? point
            }
        }
        return area
    }
}
#endif
