#if DEBUG
import AppKit
import GhosttyKit
@testable import Macterm
import Testing

/// A new window padding in the settings, on a manual surface
/// (`makeManualSurfaceForTesting`) with no pty and no session.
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
}
#endif
