#if DEBUG
import AppKit
import GhosttyKit
@testable import Macterm
import Testing

/// A config update with a new window padding, on a manual surface
/// (`makeManualSurfaceForTesting`) with no pty and no session.
@MainActor
struct GhosttyTerminalNSViewPaddingTests {
    /// Gives a view of `width` points a config with `padding` points on the
    /// left and the right, then `next`. Returns the grid before and after
    /// the updates with `padding`, and the size after `next`.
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
        // A second reload with the same padding changes nothing more.
        try apply(padding)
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
        #expect(sizes.after.columns == sizes.before.columns)
        #expect(sizes.after.rows == sizes.before.rows)
        #expect(sizes.last.width_px == sizes.viewWidthPx)
        #expect(UInt32(sizes.last.columns) >= SurfaceSizeGate.minimumColumns)
    }

    /// The columns are fewer, so the padding reached the open surface (fork
    /// patch 0035).
    @Test
    func a_wide_view_keeps_its_size_and_takes_a_large_padding() throws {
        let sizes = try update(width: 900, padding: 90, next: 12)
        #expect(sizes.after.width_px == sizes.viewWidthPx)
        #expect(sizes.after.columns < sizes.before.columns)
        #expect(UInt32(sizes.after.columns) >= SurfaceSizeGate.minimumColumns)
    }
}
#endif
