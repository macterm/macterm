import CoreGraphics
@testable import Macterm
import Testing

/// The project screen's layout at each width (design 018 §1, free
/// positions): the stored cells on a wide window, the derived layout on a
/// narrow one, and the stack under 2 columns. A column is 134 pt and a row
/// 61 pt, with 12 pt gaps.
struct ProjectScreenGridTests {
    private typealias Placed = CardArrangement.Placed

    private static func placed(_ id: String, _ size: CardSize, _ column: Int, _ row: Int) -> Placed {
        Placed(card: id, size: size, cell: CardLattice.Cell(column: column, row: row))
    }

    /// The screen width (with the padding) that holds `columns` columns.
    private static func width(columns: Int) -> CGFloat {
        ProjectScreenGrid.length(columns) + 2 * ProjectScreenGrid.padding
    }

    @Test
    func the_columns_follow_the_width_up_to_four() {
        #expect(ProjectScreenGrid.columns(forWidth: 0) == 0)
        #expect(ProjectScreenGrid.columns(forWidth: 343) == 1)
        #expect(ProjectScreenGrid.columns(forWidth: 344) == 2)
        #expect(ProjectScreenGrid.columns(forWidth: Self.width(columns: 3)) == 3)
        #expect(ProjectScreenGrid.columns(forWidth: Self.width(columns: 3) - 1) == 2)
        #expect(ProjectScreenGrid.columns(forWidth: Self.width(columns: 4) - 1) == 3)
        #expect(ProjectScreenGrid.columns(forWidth: Self.width(columns: 4)) == 4)
        #expect(ProjectScreenGrid.columns(forWidth: 4000) == 4)
        #expect(ProjectScreenGrid.length(4) == 572)
    }

    @Test
    func a_row_is_half_a_cell() {
        #expect(CardLattice.row == 61)
        #expect(ProjectScreenGrid.height(2) == CardLattice.cell)
        #expect(ProjectScreenGrid.height(4) == ProjectScreenGrid.length(2))
    }

    @Test
    func each_size_has_its_points() {
        func points(_ size: CardSize) -> CGSize {
            CGSize(width: ProjectScreenGrid.length(size.span.columns), height: ProjectScreenGrid.height(size.span.rows))
        }
        #expect(points(.small) == CGSize(width: 134, height: 134))
        #expect(points(.medium) == CGSize(width: 280, height: 134))
        #expect(points(.large) == CGSize(width: 280, height: 280))
        #expect(points(.wide) == CGSize(width: 572, height: 134))
    }

    @Test
    func the_default_has_the_two_wide_cards_one_under_the_other() {
        let derived = CardArrangement.derived(extensionOffers: [])
        let layout = ProjectScreenGrid.layout(derived.screen, width: 1200)
        #expect(layout.columns == 4)
        #expect(layout.frames.map(\.card) == ["macterm/project", "macterm/shortcuts"])
        #expect(layout.frames.map(\.rect) == [
            CGRect(x: 0, y: 0, width: 572, height: 134),
            CGRect(x: 0, y: 146, width: 572, height: 134),
        ])
        #expect(layout.size == CGSize(width: 572, height: 280))
    }

    @Test
    func a_wide_card_is_cut_to_a_narrow_window() {
        let derived = CardArrangement.derived(extensionOffers: [])
        let layout = ProjectScreenGrid.layout(derived.screen, width: Self.width(columns: 3))
        #expect(layout.frames.map(\.rect) == [
            CGRect(x: 0, y: 0, width: 426, height: 134),
            CGRect(x: 0, y: 146, width: 426, height: 134),
        ])
    }

    @Test
    func a_narrow_window_moves_only_the_cards_that_do_not_fit() {
        let stored = [
            Self.placed("a/A", .medium, 0, 0),
            Self.placed("a/B", .medium, 4, 0),
            Self.placed("a/C", .small, 2, 2),
        ]
        let layout = ProjectScreenGrid.layout(stored, width: Self.width(columns: 4))
        #expect(layout.columns == 4)
        #expect(layout.frames.map(\.card) == ["a/A", "a/B", "a/C"])
        #expect(layout.frames.map(\.rect) == [
            CGRect(x: 0, y: 0, width: 280, height: 134),
            CGRect(x: 292, y: 0, width: 280, height: 134),
            CGRect(x: 292, y: 146, width: 134, height: 134),
        ])
        #expect(layout.size == CGSize(width: ProjectScreenGrid.length(4), height: 280))
    }

    @Test
    func a_wide_window_again_shows_the_stored_layout() {
        let stored = [
            Self.placed("docker/Containers", .large, 2, 0),
            Self.placed("docker/Images", .small, 0, 0),
            Self.placed("docker/Volumes", .small, 1, 6),
        ]
        let narrow = ProjectScreenGrid.layout(stored, width: Self.width(columns: 2))
        #expect(narrow.frames.map(\.rect.origin) != ProjectScreenGrid.layout(stored, width: 4000).frames.map(\.rect.origin))
        for width in [Self.width(columns: 4), 4000] {
            let wide = ProjectScreenGrid.layout(stored, width: width)
            #expect(wide.frames.map(\.card) == ["docker/Images", "docker/Containers", "docker/Volumes"])
            #expect(wide.frames.map(\.rect.origin) == [
                .zero,
                CGPoint(x: 292, y: 0),
                // Rows 4 and 5 have no card, so they close (UI review 0970).
                CGPoint(x: 146, y: 292),
            ])
            #expect(wide.size == CGSize(width: 572, height: 426))
        }
    }

    /// A file of the 6-column lattice (before issue 0982) can name columns
    /// 4 and 5. Even the widest window has 4 columns now, so such a card
    /// draws at the first free cell, as in a narrow window.
    @Test
    func a_cell_past_the_maximum_draws_at_the_first_free_cell() {
        let stored = [
            Self.placed("docker/Containers", .large, 4, 0),
            Self.placed("docker/Images", .small, 0, 0),
            Self.placed("docker/Volumes", .small, 5, 6),
        ]
        let narrow = ProjectScreenGrid.layout(stored, width: Self.width(columns: 2))
        #expect(narrow.frames.map(\.card) == ["docker/Images", "docker/Volumes", "docker/Containers"])
        #expect(narrow.frames.map(\.rect.origin) == [
            .zero,
            CGPoint(x: 146, y: 0),
            CGPoint(x: 0, y: 146),
        ])
        let wide = ProjectScreenGrid.layout(stored, width: 4000)
        #expect(wide.columns == 4)
        #expect(wide.frames.map(\.card) == ["docker/Images", "docker/Containers", "docker/Volumes"])
        #expect(wide.frames.map(\.rect.origin) == [
            .zero,
            CGPoint(x: 146, y: 0),
            CGPoint(x: 438, y: 0),
        ])
        #expect(wide.size == CGSize(width: 572, height: 280))
    }

    @Test
    func a_column_stays_free_and_an_empty_row_closes() {
        let layout = ProjectScreenGrid.layout([Self.placed("docker/Images", .small, 3, 4)], width: 1200)
        #expect(layout.frames.map(\.rect) == [CGRect(x: 438, y: 0, width: 134, height: 134)])
        #expect(layout.size == CGSize(width: 572, height: 134))
    }

    @Test
    func under_two_columns_each_card_is_the_full_width_in_reading_order() {
        let stored = [
            Self.placed("docker/Containers", .large, 2, 6),
            Self.placed("macterm/shortcuts", .wide, 0, 2),
            Self.placed("macterm/project", .wide, 0, 0),
            Self.placed("docker/Images", .small, 0, 4),
        ]
        let layout = ProjectScreenGrid.layout(stored, width: 300)
        #expect(layout.columns == 1)
        #expect(layout.frames.map(\.card) == ["macterm/project", "macterm/shortcuts", "docker/Images", "docker/Containers"])
        #expect(layout.frames.map(\.rect) == [
            CGRect(x: 0, y: 0, width: 236, height: 134),
            CGRect(x: 0, y: 146, width: 236, height: 134),
            CGRect(x: 0, y: 292, width: 236, height: 134),
            CGRect(x: 0, y: 438, width: 236, height: 280),
        ])
        #expect(layout.size == CGSize(width: 236, height: 718))
    }

    /// A dragged card draws at its drop place and snaps from cell to cell,
    /// not under the pointer (Ethan, issue 1036).
    @Test
    func a_dragged_card_draws_at_its_drop_place() throws {
        let arrangement = CardArrangement(
            screen: [Self.placed("a/Small", .small, 0, 0), Self.placed("a/Medium", .medium, 1, 0)],
            insights: [],
            seen: []
        )
        let layout = ProjectScreenGrid.layout(arrangement.screen, width: Self.width(columns: 4))
        let drawn = Dictionary(uniqueKeysWithValues: layout.frames.compactMap { frame in frame.area.map { (frame.card, $0) } })
        let small = try #require(layout.frames.first { $0.card == "a/Small" })
        func shown(_ dx: CGFloat, _ dy: CGFloat) -> CGRect {
            ProjectScreenGrid.dragRects(
                of: small,
                translation: CGSize(width: dx, height: dy),
                in: arrangement,
                columns: layout.columns,
                drawn: drawn
            )["a/Small"] ?? small.rect
        }
        let column3 = CGRect(x: 438, y: 0, width: 134, height: 134)
        // Near column 3, the card shows at column 3, at each point of the drag.
        #expect(shown(438, 0) == column3)
        #expect(shown(438 + 30, 20) == column3)
        #expect(shown(438 - 30, -20) == column3)
        // A short drag keeps it at its own cell.
        #expect(shown(30, 10) == small.rect)
    }

    /// The drag shows the layout after the drop, with the empty rows
    /// closed: the dragged card never covers a card that has not moved up
    /// yet, and the drop gives what the drag showed.
    @Test
    func a_dragged_card_covers_no_other_card() throws {
        var arrangement = CardArrangement(
            screen: [Self.placed("a/Top", .small, 0, 0), Self.placed("a/Under", .small, 0, 2)],
            insights: [],
            seen: []
        )
        let layout = ProjectScreenGrid.layout(arrangement.screen, width: Self.width(columns: 4))
        let drawn = Dictionary(uniqueKeysWithValues: layout.frames.compactMap { frame in frame.area.map { (frame.card, $0) } })
        let top = try #require(layout.frames.first { $0.card == "a/Top" })
        // Drag a/Top under a/Under, to row 4. The rows that it leaves
        // close, so it shows at row 2 and a/Under at row 0.
        let translation = CGSize(width: 0, height: 4 * (CardLattice.row + CardLattice.gap))
        let rects = ProjectScreenGrid.dragRects(of: top, translation: translation, in: arrangement, columns: 4, drawn: drawn)
        #expect(rects["a/Top"] == CGRect(x: 0, y: 146, width: 134, height: 134))
        #expect(rects["a/Under"] == CGRect(x: 0, y: 0, width: 134, height: 134))
        #expect(rects["a/Top"]?.intersects(rects["a/Under"] ?? .zero) == false)
        let target = ProjectScreenGrid.dropCell(of: top, translation: translation)
        arrangement.drop("a/Top", at: target, columns: 4, drawn: drawn)
        #expect(arrangement.screen.map(\.cell) == [
            CardLattice.Cell(column: 0, row: 2),
            CardLattice.Cell(column: 0, row: 0),
        ])
    }

    @Test
    func a_pushed_card_draws_where_the_drop_puts_it() throws {
        let arrangement = CardArrangement(
            screen: [Self.placed("a/One", .small, 0, 0), Self.placed("a/Two", .small, 1, 0)],
            insights: [],
            seen: []
        )
        let layout = ProjectScreenGrid.layout(arrangement.screen, width: Self.width(columns: 4))
        let drawn = Dictionary(uniqueKeysWithValues: layout.frames.compactMap { frame in frame.area.map { (frame.card, $0) } })
        let one = try #require(layout.frames.first { $0.card == "a/One" })
        let two = try #require(layout.frames.first { $0.card == "a/Two" })
        let onTwo = CGSize(width: two.rect.minX - one.rect.minX, height: 0)
        let rects = ProjectScreenGrid.dragRects(of: one, translation: onTwo, in: arrangement, columns: 4, drawn: drawn)
        #expect(rects["a/One"] == two.rect)
        #expect(rects["a/Two"] == one.rect)
        // The drop writes what the drag showed.
        var dropped = arrangement
        dropped.drop("a/One", at: ProjectScreenGrid.dropCell(of: one, translation: onTwo), columns: 4, drawn: drawn)
        let after = ProjectScreenGrid.layout(dropped.screen, width: Self.width(columns: 4))
        for frame in after.frames {
            #expect(frame.rect == rects[frame.card], "\(frame.card)")
        }
        // Off the other card, it goes back.
        let away = CGSize(width: 2 * (two.rect.minX - one.rect.minX), height: 0)
        #expect(ProjectScreenGrid.dragRects(of: one, translation: away, in: arrangement, columns: 4, drawn: drawn)["a/Two"] == two.rect)
    }

    /// In a narrow window, a card that draws away from its stored cell can
    /// move when a drop frees a cell. The drag shows that too, so the drop
    /// gives what the drag showed.
    @Test
    func a_narrow_window_drag_shows_what_the_drop_gives() throws {
        let arrangement = CardArrangement(
            screen: [
                Self.placed("macterm/project", .wide, 0, 0),
                Self.placed("a/One", .medium, 0, 2),
                Self.placed("macterm/shortcuts", .wide, 0, 4),
                Self.placed("a/Two", .medium, 2, 2),
                Self.placed("a/Large", .large, 0, 6),
            ],
            insights: [],
            seen: []
        )
        let width = Self.width(columns: 3)
        let layout = ProjectScreenGrid.layout(arrangement.screen, width: width)
        #expect(layout.columns == 3)
        let drawn = Dictionary(uniqueKeysWithValues: layout.frames.compactMap { frame in frame.area.map { (frame.card, $0) } })
        let one = try #require(layout.frames.first { $0.card == "a/One" })
        let target = ProjectScreenGrid.rect(of: CardLattice.Area(
            cell: CardLattice.Cell(column: 0, row: 6),
            span: DesktopWidgetSpan(columns: 2, rows: 2)
        ))
        let translation = CGSize(width: target.minX - one.rect.minX, height: target.minY - one.rect.minY)
        let rects = ProjectScreenGrid.dragRects(of: one, translation: translation, in: arrangement, columns: 3, drawn: drawn)
        var dropped = arrangement
        dropped.drop("a/One", at: ProjectScreenGrid.dropCell(of: one, translation: translation), columns: 3, drawn: drawn)
        let after = ProjectScreenGrid.layout(dropped.screen, width: width)
        for frame in after.frames {
            #expect(frame.rect == rects[frame.card], "\(frame.card)")
        }
    }

    /// The gridlines of edit mode cover each row of the cards.
    @Test
    func the_gridlines_cover_the_rows_of_the_cards() {
        #expect(ProjectScreenGrid.rows(forHeight: 0) == 0)
        #expect(ProjectScreenGrid.rows(forHeight: ProjectScreenGrid.height(1)) == 1)
        #expect(ProjectScreenGrid.rows(forHeight: ProjectScreenGrid.height(4)) == 4)
        let layout = ProjectScreenGrid.layout([Self.placed("a/Large", .large, 0, 1)], width: Self.width(columns: 4))
        #expect(ProjectScreenGrid.rows(forHeight: layout.size.height) == 4)
    }

    /// Each outline of the gridlines is one whole cell, 134 pt high, on an
    /// even row (issue 1580).
    @Test
    func each_gridline_is_one_whole_cell() {
        let cells = ProjectScreenGrid.gridCells(columns: 3, rows: 4)
        #expect(cells.count == 6)
        #expect(cells.allSatisfy { $0.span == DesktopWidgetSpan(columns: 1, rows: 2) && $0.cell.row.isMultiple(of: 2) })
        #expect(Set(cells.map(\.cell.row)) == [0, 2])
        #expect(ProjectScreenGrid.rect(of: cells[0]).height == 134)
        // An odd count of rows still gets a whole cell at the bottom.
        #expect(ProjectScreenGrid.gridCells(columns: 1, rows: 3).map(\.cell.row) == [0, 2])
    }

    @Test
    func no_cards_lay_out_to_nothing() {
        #expect(ProjectScreenGrid.layout([], width: 1200).frames.isEmpty)
        #expect(ProjectScreenGrid.layout([], width: 200).size == CGSize(width: 136, height: 0))
    }
}
