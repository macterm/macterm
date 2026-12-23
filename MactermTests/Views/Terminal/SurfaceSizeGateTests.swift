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

    @Test
    func the_held_size_holds_exactly_the_grid() {
        let grid = SurfaceSizeGate.Grid(columns: 18, rows: 5, cellWidthPx: cell.w, cellHeightPx: cell.h)
        let size = SurfaceSizeGate.size(holding: grid, padding: .init(x: 80, y: 20))
        #expect(size == (18 * cell.w + 160, 5 * cell.h + 40))
    }
}
