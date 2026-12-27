import CoreGraphics
@testable import Macterm
import Testing

/// Where the picture of a pane goes in its box of a card
/// (`PanePicturePlacement`, issue 1219).
struct PanePicturePlacementTests {
    private let box = CGSize(width: 100, height: 50)

    /// A picture of the box's shape fills it exactly.
    @Test
    func a_picture_of_the_box_shape_fills_it() {
        let frame = PanePicturePlacement.frame(of: CGSize(width: 200, height: 100), in: box, cursorRow: 0.9 ... 1)
        #expect(frame == CGRect(x: 0, y: 0, width: 100, height: 50))
    }

    /// A taller picture whose cursor row fits shows its top: a new shell.
    @Test
    func a_tall_picture_with_the_cursor_near_the_top_shows_its_top() {
        let frame = PanePicturePlacement.frame(of: CGSize(width: 100, height: 200), in: box, cursorRow: 0.1 ... 0.15)
        #expect(frame == CGRect(x: 0, y: 0, width: 100, height: 200))
    }

    /// A taller picture whose cursor row does not fit puts the cursor row at
    /// the bottom edge: the newest lines and the prompt.
    @Test
    func a_tall_picture_keeps_the_cursor_row_at_the_bottom_edge() {
        // The cursor row ends at 95% of 200 pt: 190 pt.
        let full = PanePicturePlacement.frame(of: CGSize(width: 100, height: 200), in: box, cursorRow: 0.9 ... 0.95)
        #expect(full == CGRect(x: 0, y: -140, width: 100, height: 200))
        // A screen that is not full: the rows under the cursor are empty,
        // and they stay out.
        let half = PanePicturePlacement.frame(of: CGSize(width: 100, height: 200), in: box, cursorRow: 0.5 ... 0.55)
        #expect(abs(half.minY + 60) < 0.001)
        #expect(half.size == CGSize(width: 100, height: 200))
    }

    /// No cursor row (a document): the top.
    @Test
    func a_tall_picture_with_no_cursor_row_shows_its_top() {
        let frame = PanePicturePlacement.frame(of: CGSize(width: 100, height: 200), in: box, cursorRow: nil)
        #expect(frame.minY == 0)
    }

    /// A wider picture shows at least the part of its width that the rule
    /// asks for, with the empty part under it. With no limit, it fills the
    /// height and the box cuts its width.
    @Test
    func a_wide_picture_shows_the_part_of_its_width_that_the_rule_asks_for() {
        let wide = CGSize(width: 400, height: 50)
        let cut = PanePicturePlacement.frame(of: wide, in: box, cursorRow: nil, minimumWidthShown: 0.01)
        #expect(cut == CGRect(x: 0, y: 0, width: 400, height: 50))
        let half = PanePicturePlacement.frame(of: wide, in: box, cursorRow: nil, minimumWidthShown: 0.5)
        #expect(half == CGRect(x: 0, y: 0, width: 200, height: 25))
        let whole = PanePicturePlacement.frame(of: wide, in: box, cursorRow: nil, minimumWidthShown: 1)
        #expect(whole == CGRect(x: 0, y: 0, width: 100, height: 12.5))
    }

    @Test
    func an_empty_picture_has_no_frame() {
        #expect(PanePicturePlacement.frame(of: .zero, in: box, cursorRow: nil) == .zero)
    }

    /// The cursor's cell of a view, whose origin is at the bottom, as parts
    /// of the height from the top.
    @Test
    func the_cursor_row_counts_from_the_top() {
        let row = PanePreviewCapture.cursorRow(cell: CGRect(x: 0, y: 20, width: 8, height: 20), height: 200)
        #expect(row == 0.8 ... 0.9)
        #expect(PanePreviewCapture.cursorRow(cell: CGRect(x: 0, y: 20, width: 8, height: 0), height: 200) == nil)
    }
}
