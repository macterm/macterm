import AppKit
import GhosttyKit
@testable import Macterm
import Testing

/// The gate in front of `ghostty_surface_set_size`: a degenerate grid must
/// never reach libghostty, because reflowing into it scrolls the pane's
/// content out of the viewport for good.
struct SurfaceSizeGateTests {
    /// A 16×40 px cell is what a Retina 2x pane measures at the default font.
    private let cell: (w: UInt32, h: UInt32) = (16, 40)

    @Test
    func a_readable_grid_is_admitted() {
        // 75 columns × 78 rows: an ordinary half-width pane.
        #expect(SurfaceSizeGate.admits(widthPx: 1200, heightPx: 3120, cellWidthPx: cell.w, cellHeightPx: cell.h, padding: .zero))
        // Exactly the minimum passes.
        #expect(SurfaceSizeGate.admits(
            widthPx: SurfaceSizeGate.minimumColumns * cell.w,
            heightPx: SurfaceSizeGate.minimumRows * cell.h,
            cellWidthPx: cell.w, cellHeightPx: cell.h, padding: .zero
        ))
    }

    @Test
    func a_degenerate_grid_is_refused() {
        // The measured failure: a 2×2 grid left behind by a window shrunk
        // to the sidebar's width.
        #expect(!SurfaceSizeGate.admits(
            widthPx: 2 * cell.w,
            heightPx: 2 * cell.h,
            cellWidthPx: cell.w,
            cellHeightPx: cell.h,
            padding: .zero
        ))
        // One dimension short is enough to refuse.
        #expect(!SurfaceSizeGate.admits(widthPx: 2000, heightPx: cell.h, cellWidthPx: cell.w, cellHeightPx: cell.h, padding: .zero))
        #expect(!SurfaceSizeGate.admits(widthPx: 3 * cell.w, heightPx: 3000, cellWidthPx: cell.w, cellHeightPx: cell.h, padding: .zero))
        // A fraction of a cell short of the minimum rounds down and refuses.
        #expect(!SurfaceSizeGate.admits(
            widthPx: SurfaceSizeGate.minimumColumns * cell.w - 1,
            heightPx: 3000, cellWidthPx: cell.w, cellHeightPx: cell.h, padding: .zero
        ))
    }

    @Test
    func unmeasured_cells_admit_any_nonempty_size_and_never_an_empty_one() {
        // Before the surface has measured its font the grid can't be judged,
        // so the size goes through — the surface needs one to start at all.
        #expect(SurfaceSizeGate.admits(widthPx: 10, heightPx: 10, cellWidthPx: 0, cellHeightPx: 0, padding: .zero))
        #expect(!SurfaceSizeGate.admits(widthPx: 0, heightPx: 10, cellWidthPx: 0, cellHeightPx: 0, padding: .zero))
        #expect(!SurfaceSizeGate.admits(widthPx: 10, heightPx: 0, cellWidthPx: cell.w, cellHeightPx: cell.h, padding: .zero))
    }

    /// The padding of both sides comes off the view before the grid.
    @Test
    func the_padding_takes_its_part_of_the_size() {
        let padding = SurfaceSizeGate.Padding(x: 80, y: 20)
        let width = SurfaceSizeGate.minimumColumns * cell.w + 160
        let height = SurfaceSizeGate.minimumRows * cell.h + 40
        func admits(_ width: UInt32, _ height: UInt32) -> Bool {
            SurfaceSizeGate.admits(
                widthPx: width, heightPx: height,
                cellWidthPx: cell.w, cellHeightPx: cell.h, padding: padding
            )
        }
        #expect(admits(width, height))
        #expect(!admits(width - 1, height))
        #expect(!admits(width, height - 1))
        // Less than the padding alone.
        #expect(!admits(100, 30))
    }

    /// libghostty rounds the scaled padding down.
    @Test
    func the_padding_of_the_settings_is_scaled() {
        var settings = TerminalSettings.defaults
        settings.paddingX = 40
        settings.paddingY = 3
        #expect(SurfaceSizeGate.Padding(settings, scale: 2) == .init(x: 80, y: 6))
        #expect(SurfaceSizeGate.Padding(settings, scale: 1.5) == .init(x: 60, y: 4))
    }
}

#if DEBUG
/// A config update with a new window padding, on a manual surface
/// (`makeManualSurfaceForTesting`) with no pty and no session.
@MainActor
struct SurfacePaddingUpdateTests {
    /// Gives a view of `width` points a config with `padding` points on the
    /// left and the right, then `next`. Returns the grid before and after
    /// the first update, and the size in pixels after the second.
    private func update(width: CGFloat, padding: Int, next: Int) throws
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

        func apply(_ points: Int) throws {
            let config = try #require(GhosttyApp.shared.config(withLastLayer: "window-padding-x = \(points)\n"))
            defer { ghostty_config_free(config) }
            var settings = TerminalSettings.defaults
            settings.paddingX = points
            view.keepingReadableGrid(padding: .init(settings, scale: Double(window.backingScaleFactor))) {
                ghostty_surface_update_config(surface, config)
            }
        }
        let before = ghostty_surface_size(surface)
        try apply(padding)
        let after = ghostty_surface_size(surface)
        try apply(next)
        return (before, after, ghostty_surface_size(surface), UInt32(view.convertToBacking(view.bounds).width))
    }

    /// 200 points hold no text between two paddings of 90 points. The
    /// surface keeps its columns, and takes the size of its view again when
    /// the padding is small again.
    @Test
    func a_narrow_view_keeps_its_grid_under_a_large_padding() throws {
        let sizes = try update(width: 200, padding: 90, next: 12)
        #expect(UInt32(sizes.before.columns) >= SurfaceSizeGate.minimumColumns)
        #expect(sizes.after.columns >= sizes.before.columns)
        #expect(sizes.after.rows == sizes.before.rows)
        #expect(sizes.last.width_px == sizes.viewWidthPx)
        #expect(UInt32(sizes.last.columns) >= SurfaceSizeGate.minimumColumns)
    }

    @Test
    func a_wide_view_keeps_its_size_under_a_large_padding() throws {
        let sizes = try update(width: 900, padding: 90, next: 12)
        #expect(sizes.after.width_px == sizes.viewWidthPx)
        #expect(UInt32(sizes.after.columns) >= SurfaceSizeGate.minimumColumns)
    }
}
#endif
