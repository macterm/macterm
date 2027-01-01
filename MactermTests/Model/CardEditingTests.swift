import CoreGraphics
import Foundation
@testable import Macterm
import Testing

/// The edits of Edit Cards (design 018 §3 and its Decision): a drop takes
/// the place under the pointer and pushes the cards there aside (issue
/// 1047), a narrow window writes only the cards that moved, a size that
/// does not fit moves the card, and a removed card stays in `seen`.
struct CardEditingTests {
    private typealias Placed = CardArrangement.Placed
    private typealias Cell = CardLattice.Cell

    private static func placed(_ id: String, _ size: CardSize, _ column: Int, _ row: Int) -> Placed {
        Placed(card: id, size: size, cell: Cell(column: column, row: row))
    }

    private static let containers = CardOffer(id: "docker/Containers", places: [.screen], size: .large)
    private static let images = CardOffer(id: "docker/Images", places: [.screen], size: .small)

    /// The project card at the top, a medium card under its left half
    /// and a small one at column 4.
    private static let arrangement = CardArrangement(
        screen: [
            placed("macterm/project", .wide, 0, 0),
            placed("a/Medium", .medium, 0, 2),
            placed("a/Small", .small, 4, 2),
        ],
        insights: [],
        seen: ["macterm/project", "a/Medium", "a/Small"]
    )

    /// Where the cards draw in a window of `columns` columns.
    private static func drawn(_ arrangement: CardArrangement, columns: Int) -> [String: CardLattice.Area] {
        let areas = CardLattice.layout(arrangement.screen.map(\.area), columns: columns)
        return Dictionary(uniqueKeysWithValues: zip(arrangement.screen.map(\.card), areas))
    }

    private static func cell(_ arrangement: CardArrangement, _ id: String) -> Cell? {
        arrangement.screen.first { $0.card == id }?.cell
    }

    private static func overlaps(_ arrangement: CardArrangement) -> Bool {
        let areas = arrangement.screen.map(\.area)
        return areas.indices.contains { i in areas.indices.contains { j in i < j && areas[i].overlaps(areas[j]) } }
    }

    // MARK: - Remove and add

    @Test
    func a_removed_card_stays_seen() {
        var arrangement = Self.arrangement
        arrangement.removeFromScreen("a/Medium")
        #expect(Self.cell(arrangement, "a/Medium") == nil)
        #expect(arrangement.seen.contains("a/Medium"))
        // So the next resolve does not add it again.
        let offer = CardOffer(id: "a/Medium", places: [.screen], size: .medium)
        let resolved = CardArrangement.resolve(stored: arrangement, extensionOffers: [offer], settled: ["a"])
        #expect(Self.cell(resolved, "a/Medium") == nil)
    }

    @Test
    func an_added_card_takes_the_first_free_place_in_reading_order() {
        var arrangement = Self.arrangement
        arrangement.removeFromScreen("a/Small")
        arrangement.addToScreen(Self.images, size: .small)
        // Rows 0 and 1 have the project card at all 4 columns, so it goes to row 2.
        #expect(Self.cell(arrangement, Self.images.id) == Cell(column: 2, row: 2))
        #expect(arrangement.seen.last == Self.images.id)
        #expect(!Self.overlaps(arrangement))
    }

    @Test
    func an_added_card_with_a_size_that_it_does_not_have_gets_its_own() {
        var arrangement = CardArrangement(screen: [], insights: [], seen: [])
        arrangement.addToScreen(CardOffer.shortcuts, size: .large)
        #expect(arrangement.screen == [Self.placed(CardOffer.shortcuts.id, .wide, 0, 0)])
    }

    @Test
    func a_card_on_the_screen_is_not_added_twice() {
        var arrangement = Self.arrangement
        arrangement.addToScreen(CardOffer.project, size: .wide)
        #expect(arrangement.screen.count(where: { $0.card == CardOffer.project.id }) == 1)
    }

    // MARK: - Drop

    @Test
    func a_drop_on_a_free_place_lands_there() {
        var arrangement = Self.arrangement
        arrangement.drop("a/Small", at: Cell(column: 5, row: 2), columns: 6, drawn: Self.drawn(arrangement, columns: 6))
        #expect(Self.cell(arrangement, "a/Small") == Cell(column: 5, row: 2))
    }

    @Test
    func a_drop_on_another_card_takes_its_place_and_pushes_it_aside() {
        var arrangement = Self.arrangement
        // On the right half of the medium card: the small card takes that
        // cell, and the medium card takes the place that the small card left.
        arrangement.drop("a/Small", at: Cell(column: 1, row: 2), columns: 6, drawn: Self.drawn(arrangement, columns: 6))
        #expect(Self.cell(arrangement, "a/Small") == Cell(column: 1, row: 2))
        #expect(Self.cell(arrangement, "a/Medium") == Cell(column: 4, row: 2))
        #expect(Self.cell(arrangement, "macterm/project") == Cell(column: 0, row: 0))
        #expect(!Self.overlaps(arrangement))
    }

    /// As on the iOS home screen (Ethan, issue 1047): two cards of the same
    /// size change places.
    @Test
    func a_drop_on_a_card_of_the_same_size_swaps_the_two() {
        var arrangement = CardArrangement(
            screen: [Self.placed("a/One", .small, 0, 0), Self.placed("a/Two", .small, 1, 0), Self.placed("a/Three", .small, 2, 0)],
            insights: [],
            seen: []
        )
        arrangement.drop("a/One", at: Cell(column: 1, row: 0), columns: 4, drawn: Self.drawn(arrangement, columns: 4))
        #expect(arrangement.screen.map(\.cell) == [Cell(column: 1, row: 0), Cell(column: 0, row: 0), Cell(column: 2, row: 0)])
    }

    @Test
    func a_drop_on_the_card_under_it_swaps_the_two() {
        var arrangement = CardArrangement(
            screen: [Self.placed("a/One", .small, 0, 0), Self.placed("a/Two", .small, 0, 2)],
            insights: [],
            seen: []
        )
        arrangement.drop("a/One", at: Cell(column: 0, row: 2), columns: 4, drawn: Self.drawn(arrangement, columns: 4))
        #expect(arrangement.screen.map(\.cell) == [Cell(column: 0, row: 2), Cell(column: 0, row: 0)])
    }

    /// A pushed card that does not fit in the place that the dragged card
    /// left goes to the free place nearest to where it draws, and two
    /// pushed cards never take one place.
    @Test
    func a_pushed_card_that_does_not_fit_the_left_place_goes_to_the_nearest_free_place() {
        var arrangement = CardArrangement(
            screen: [Self.placed("a/Small", .small, 0, 0), Self.placed("a/One", .medium, 1, 0), Self.placed("a/Two", .small, 3, 0)],
            insights: [],
            seen: []
        )
        // The small card on the medium card. The medium card does not fit
        // at column 0 beside the small card.
        arrangement.drop("a/Small", at: Cell(column: 1, row: 0), columns: 4, drawn: Self.drawn(arrangement, columns: 4))
        #expect(Self.cell(arrangement, "a/Small") == Cell(column: 1, row: 0))
        #expect(Self.cell(arrangement, "a/One") == Cell(column: 1, row: 2))
        #expect(Self.cell(arrangement, "a/Two") == Cell(column: 3, row: 0))
        #expect(!Self.overlaps(arrangement))
    }

    @Test
    func a_large_card_pushes_each_card_that_it_covers() {
        var arrangement = CardArrangement(
            screen: [Self.placed("a/One", .small, 0, 0), Self.placed("a/Two", .small, 1, 0), Self.placed("a/Large", .large, 2, 0)],
            insights: [],
            seen: []
        )
        arrangement.drop("a/Large", at: Cell(column: 0, row: 0), columns: 4, drawn: Self.drawn(arrangement, columns: 4))
        // The two small cards take the place that the large card left, in
        // reading order. The second goes to the free cell nearest to it in
        // whole cells: one cell down and right, not two cells right.
        #expect(arrangement.screen.map(\.cell) == [Cell(column: 2, row: 0), Cell(column: 2, row: 2), Cell(column: 0, row: 0)])
        #expect(!Self.overlaps(arrangement))
    }

    @Test
    func a_drop_on_a_free_place_pushes_no_card() throws {
        let arrangement = Self.arrangement
        let cells = try #require(arrangement.dropCells(
            of: "a/Small",
            at: Cell(column: 5, row: 2),
            columns: 6,
            drawn: Self.drawn(arrangement, columns: 6)
        ))
        #expect(cells == ["a/Small": Cell(column: 5, row: 2)])
    }

    /// A card that the window draws cut to its width cannot move, so a
    /// drop does not push it: the dropped card goes to the free place
    /// nearest to the pointer.
    @Test
    func a_card_wider_than_the_window_is_not_pushed() {
        var arrangement = Self.arrangement
        let drawn = Self.drawn(arrangement, columns: 3)
        arrangement.drop("a/Medium", at: Cell(column: 0, row: 0), columns: 3, drawn: drawn)
        #expect(Self.cell(arrangement, "macterm/project") == Cell(column: 0, row: 0))
        #expect(Self.cell(arrangement, "a/Medium") == Cell(column: 0, row: 2))
        #expect(!Self.overlaps(arrangement))
    }

    /// Customize never puts a card past the grid's maximum (issue 0982):
    /// even the widest window has `CardLattice.maximumColumns` columns.
    @Test
    func no_edit_in_the_widest_window_goes_past_the_maximum() {
        let columns = ProjectScreenGrid.columns(forWidth: 4000)
        #expect(columns == CardLattice.maximumColumns)
        var arrangement = Self.arrangement
        arrangement.drop("a/Medium", at: Cell(column: 9, row: 4), columns: columns, drawn: Self.drawn(arrangement, columns: columns))
        #expect(Self.cell(arrangement, "a/Medium") == Cell(column: 2, row: 4))
        arrangement.move("a/Medium", .right, columns: columns, drawn: Self.drawn(arrangement, columns: columns))
        arrangement.resize("a/Medium", to: .large, columns: columns, drawn: Self.drawn(arrangement, columns: columns))
        // a/Small keeps its stored column 4 of the fixture, which it did not edit.
        for card in arrangement.screen where card.card != "a/Small" {
            #expect(card.cell.column + card.size.span.columns <= columns, "\(card.card)")
        }
    }

    @Test
    func a_drop_past_the_right_edge_stays_in_the_window() {
        var arrangement = Self.arrangement
        arrangement.drop("a/Medium", at: Cell(column: 9, row: 4), columns: 6, drawn: Self.drawn(arrangement, columns: 6))
        #expect(Self.cell(arrangement, "a/Medium") == Cell(column: 4, row: 4))
    }

    @Test
    func a_narrow_window_writes_only_the_cards_that_moved() throws {
        let arrangement = Self.arrangement
        // In 4 columns the small card at column 4 draws at the first free
        // cell: column 2, row 2.
        let drawn = Self.drawn(arrangement, columns: 4)
        #expect(drawn["a/Small"]?.cell == Cell(column: 2, row: 2))
        var edited = arrangement
        edited.drop("a/Medium", at: Cell(column: 2, row: 4), columns: 4, drawn: drawn)
        // The others keep their stored cells.
        #expect(Self.cell(edited, "a/Medium") == Cell(column: 2, row: 4))
        #expect(Self.cell(edited, "a/Small") == Cell(column: 4, row: 2))
        #expect(Self.cell(edited, "macterm/project") == Cell(column: 0, row: 0))
        let moved = try #require(edited.screen.first { $0.card == "a/Medium" }?.area)
        #expect(try !moved.overlaps(#require(drawn["a/Small"])))
        #expect(!Self.overlaps(edited))
        #expect(moved.fits(columns: 4))
    }

    /// A pushed card gets a cell of the window where it draws, so the
    /// window shows what the drag showed.
    @Test
    func a_narrow_window_writes_a_pushed_card_where_it_draws() {
        let arrangement = Self.arrangement
        let drawn = Self.drawn(arrangement, columns: 4)
        var edited = arrangement
        // On the small card, where it draws in 4 columns.
        edited.drop("a/Medium", at: Cell(column: 2, row: 2), columns: 4, drawn: drawn)
        #expect(Self.cell(edited, "a/Medium") == Cell(column: 2, row: 2))
        #expect(Self.cell(edited, "a/Small") == Cell(column: 0, row: 2), "the place that the medium card left")
        #expect(Self.cell(edited, "macterm/project") == Cell(column: 0, row: 0))
        #expect(!Self.overlaps(edited))
        for card in edited.screen {
            #expect(card.area.fits(columns: 4), "\(card.card)")
        }
    }

    /// A short drag that ends on the card's own cell writes no cell, also
    /// in a narrow window where other cards draw away from their stored
    /// cells.
    @Test
    func a_drop_at_the_cell_where_the_card_draws_changes_nothing() throws {
        let arrangement = CardArrangement(
            screen: [Self.placed("a/A", .small, 0, 0), Self.placed("a/B", .medium, 1, 0), Self.placed("a/C", .small, 3, 0)],
            insights: [],
            seen: []
        )
        let drawn = Self.drawn(arrangement, columns: 2)
        let here = try #require(drawn["a/C"]?.cell)
        var edited = arrangement
        edited.drop("a/C", at: here, columns: 2, drawn: drawn)
        #expect(edited == arrangement)
    }

    /// In a narrow window a card can draw away from its stored cell. A drop
    /// that covers only its stored cell gives it the cell where it draws:
    /// the window shows no change, and a wide window shows no overlap.
    @Test
    func a_card_covered_only_at_its_stored_cell_keeps_the_cell_where_it_draws() throws {
        var arrangement = CardArrangement(
            screen: [
                Self.placed("a/B", .small, 0, 0),
                Self.placed("a/A", .small, 1, 0),
                Self.placed("a/C", .small, 0, 2),
                Self.placed("a/M", .medium, 2, 0),
            ],
            insights: [],
            seen: []
        )
        // In 3 columns the medium card at column 2 does not fit.
        let drawn = Self.drawn(arrangement, columns: 3)
        let shown = try #require(drawn["a/M"]?.cell)
        #expect(shown != Cell(column: 2, row: 0))
        arrangement.drop("a/C", at: Cell(column: 2, row: 0), columns: 3, drawn: drawn)
        #expect(Self.cell(arrangement, "a/C") == Cell(column: 2, row: 0))
        #expect(Self.cell(arrangement, "a/M") == shown)
        #expect(Self.cell(arrangement, "a/A") == Cell(column: 1, row: 0))
        #expect(Self.cell(arrangement, "a/B") == Cell(column: 0, row: 0))
        #expect(!Self.overlaps(arrangement))
    }

    /// A card that draws nothing is not pushed and keeps its cell.
    @Test
    func a_card_that_draws_nothing_is_not_pushed() {
        var arrangement = CardArrangement(
            screen: [Self.placed("a/One", .small, 0, 0), Self.placed("gone/Hidden", .small, 1, 0), Self.placed("a/Two", .small, 2, 0)],
            insights: [],
            seen: []
        )
        var drawn = Self.drawn(arrangement, columns: 4)
        drawn["gone/Hidden"] = nil
        arrangement.drop("a/One", at: Cell(column: 1, row: 0), columns: 4, drawn: drawn)
        #expect(arrangement.screen.map(\.cell) == [Cell(column: 1, row: 0), Cell(column: 1, row: 0), Cell(column: 2, row: 0)])
    }

    // MARK: - Size

    @Test
    func a_size_that_fits_keeps_the_place() {
        var arrangement = Self.arrangement
        arrangement.resize("a/Medium", to: .large, columns: 6, drawn: Self.drawn(arrangement, columns: 6))
        #expect(arrangement.screen.first { $0.card == "a/Medium" } == Self.placed("a/Medium", .large, 0, 2))
    }

    @Test
    func a_size_that_does_not_fit_moves_the_card_to_the_nearest_free_place() throws {
        var arrangement = Self.arrangement
        // A small card under the medium one: a large size there would cover it.
        arrangement.screen.append(Self.placed("a/Other", .small, 0, 4))
        arrangement.resize("a/Medium", to: .large, columns: 6, drawn: Self.drawn(arrangement, columns: 6))
        let resized = try #require(arrangement.screen.first { $0.card == "a/Medium" })
        #expect(resized.size == .large)
        #expect(resized.cell != Cell(column: 0, row: 2))
        #expect(!Self.overlaps(arrangement))
    }

    // MARK: - Move in four directions

    @Test
    func a_move_steps_over_a_card_to_the_next_free_place() {
        let arrangement = Self.arrangement
        let drawn = Self.drawn(arrangement, columns: 6)
        #expect(arrangement.place(of: "a/Small", moved: .left, columns: 6, drawn: drawn) == Cell(column: 3, row: 2))
        #expect(arrangement.place(of: "a/Small", moved: .right, columns: 6, drawn: drawn) == Cell(column: 5, row: 2))
        // Up: the project card covers columns 0 to 3 of rows 0 and 1, not column 4.
        #expect(arrangement.place(of: "a/Small", moved: .up, columns: 6, drawn: drawn) == Cell(column: 4, row: 0))
        // The medium card cannot go up past the project card: there is no row above it.
        #expect(arrangement.place(of: "a/Medium", moved: .up, columns: 6, drawn: drawn) == nil)
        #expect(arrangement.place(of: "a/Medium", moved: .left, columns: 6, drawn: drawn) == nil)
        // A move is one whole cell (issue 1580).
        #expect(arrangement.place(of: "a/Medium", moved: .down, columns: 6, drawn: drawn) == Cell(column: 0, row: 4))
    }

    @Test
    func a_move_at_the_right_edge_of_a_narrow_window_has_no_place() {
        let arrangement = Self.arrangement
        let drawn = Self.drawn(arrangement, columns: 4)
        // The small card draws at column 2; column 3 is free in the window
        // and in the stored arrangement.
        #expect(arrangement.place(of: "a/Small", moved: .right, columns: 4, drawn: drawn) == Cell(column: 3, row: 2))
        var moved = arrangement
        moved.move("a/Small", .right, columns: 4, drawn: drawn)
        #expect(Self.cell(moved, "a/Small") == Cell(column: 3, row: 2))
        #expect(moved.place(of: "a/Small", moved: .right, columns: 4, drawn: Self.drawn(moved, columns: 4)) == nil)
    }

    // MARK: - No empty rows

    @Test
    func a_drop_far_below_the_cards_lands_right_under_them() {
        var arrangement = Self.arrangement
        let drawn = Self.drawn(arrangement, columns: 6)
        arrangement.drop("a/Small", at: Cell(column: 5, row: 10), columns: 6, drawn: drawn)
        // The cards end at row 3, so the small card goes to row 4, not row 10.
        #expect(Self.cell(arrangement, "a/Small") == Cell(column: 5, row: 4))
        #expect(arrangement.dropPlace(of: "a/Small", at: Cell(column: 5, row: 10), columns: 6, drawn: drawn)?.cell == Cell(
            column: 5,
            row: 4
        ))
    }

    @Test
    func a_smaller_size_and_a_remove_leave_no_empty_row() {
        var arrangement = Self.arrangement
        arrangement.screen.append(Self.placed("a/Bottom", .small, 0, 6))
        // The large card covers rows 2 to 5. As medium it covers 2 and 3,
        // and rows 4 and 5 close.
        arrangement.resize("a/Medium", to: .large, columns: 6, drawn: Self.drawn(arrangement, columns: 6))
        arrangement.resize("a/Medium", to: .medium, columns: 6, drawn: Self.drawn(arrangement, columns: 6))
        #expect(Self.cell(arrangement, "a/Bottom") == Cell(column: 0, row: 4))
        arrangement.removeFromScreen("a/Medium")
        arrangement.removeFromScreen("a/Small")
        #expect(Self.cell(arrangement, "a/Bottom") == Cell(column: 0, row: 2))
        #expect(!Self.overlaps(arrangement))
    }

    @Test
    func close_empty_rows_keeps_columns_and_order() {
        var arrangement = CardArrangement(
            screen: [Self.placed("a", .small, 0, 2), Self.placed("b", .medium, 3, 6), Self.placed("c", .small, 5, 8)],
            insights: [],
            seen: []
        )
        arrangement.closeEmptyRows()
        #expect(arrangement.screen.map(\.cell) == [Cell(column: 0, row: 0), Cell(column: 3, row: 2), Cell(column: 5, row: 4)])
    }

    // MARK: - A card that draws nothing

    /// The arrangement with a card of an extension that is not installed
    /// at rows 4 to 7, under the others: the screen does not draw it.
    private static let withHidden: CardArrangement = {
        var arrangement = Self.arrangement
        arrangement.screen.append(Self.placed("gone/Hidden", .large, 2, 4))
        return arrangement
    }()

    private static let shown: Set<String> = ["macterm/project", "a/Medium", "a/Small"]

    /// Where the drawn cards draw: the hidden card has no area.
    private static func drawnWithoutHidden(_ arrangement: CardArrangement) -> [String: CardLattice.Area] {
        drawn(arrangement, columns: 6).filter { shown.contains($0.key) }
    }

    @Test
    func a_card_that_draws_nothing_covers_no_row() {
        var arrangement = Self.withHidden
        arrangement.screen.append(Self.placed("a/Low", .small, 0, 8))
        let rows = CardArrangement.closingEmptyRows(arrangement.screen, counting: Self.shown.union(["a/Low"]))
        // Rows 4 to 7 have only the hidden card, so they close.
        #expect(rows.first { $0.card == "a/Low" }?.cell == Cell(column: 0, row: 4))
    }

    @Test
    func the_screen_draws_no_row_of_a_card_that_draws_nothing() {
        let placed = [Self.placed("macterm/project", .wide, 0, 0), Self.placed("a/Low", .small, 0, 8)]
        let layout = ProjectScreenGrid.layout(placed, width: 2 * ProjectScreenGrid.padding + ProjectScreenGrid.length(6))
        #expect(layout.frames.first { $0.card == "a/Low" }?.area?.cell == Cell(column: 0, row: 2))
    }

    @Test
    func an_added_card_ignores_the_cells_of_a_card_that_draws_nothing() {
        // No card draws ("No Cards"). Shortcuts goes to the top, not under
        // the hidden card.
        var arrangement = CardArrangement(screen: [Self.placed("gone/Hidden", .large, 0, 0)], insights: [], seen: [])
        arrangement.addToScreen(CardOffer.shortcuts, size: .wide, shown: [])
        #expect(Self.cell(arrangement, CardOffer.shortcuts.id) == Cell(column: 0, row: 0))
    }

    @Test
    func a_move_down_in_the_bottom_row_is_off_above_a_card_that_draws_nothing() {
        // The bottom card is alone at rows 4 and 5, beside the hidden card
        // at rows 4 to 7. A step down leaves rows 4 and 5 with no drawn
        // card, so they close again.
        var arrangement = Self.withHidden
        arrangement.screen.append(Self.placed("a/Bottom", .small, 5, 4))
        var drawn = Self.drawn(arrangement, columns: 6)
        drawn["gone/Hidden"] = nil
        #expect(arrangement.place(of: "a/Bottom", moved: .down, columns: 6, drawn: drawn) == nil)
    }

    @Test
    func a_drop_below_the_cards_ignores_a_card_that_draws_nothing() {
        var arrangement = Self.withHidden
        let drawn = Self.drawnWithoutHidden(arrangement)
        arrangement.drop("a/Small", at: Cell(column: 4, row: 8), columns: 6, drawn: drawn)
        // The drawn cards end at row 3, so the small card lands at row 4.
        #expect(Self.cell(arrangement, "a/Small") == Cell(column: 4, row: 4))
    }

    @Test
    func a_remove_closes_rows_that_only_a_card_that_draws_nothing_covers() {
        var arrangement = Self.withHidden
        arrangement.screen.append(Self.placed("a/Low", .small, 0, 8))
        arrangement.removeFromScreen("a/Medium", shown: Self.shown.union(["a/Low"]))
        // Rows 2 to 7 have no drawn card but the small one at rows 2 and 3.
        #expect(Self.cell(arrangement, "a/Low") == Cell(column: 0, row: 4))
    }

    // MARK: - A window narrower than the card

    @Test
    func a_card_wider_than_the_window_does_not_move() {
        // In 3 columns the 4-column card draws cut to 3: its full width
        // cannot be checked there, so it keeps its stored cell.
        let arrangement = Self.arrangement
        let drawn = Self.drawn(arrangement, columns: 3)
        var edited = arrangement
        edited.drop("macterm/project", at: Cell(column: 0, row: 6), columns: 3, drawn: drawn)
        #expect(edited == arrangement)
        for direction in CardMoveDirection.allCases {
            #expect(arrangement.place(of: "macterm/project", moved: direction, columns: 3, drawn: drawn) == nil)
        }
    }

    @Test
    func a_size_wider_than_the_window_is_refused() {
        var arrangement = Self.arrangement
        arrangement.resize("a/Small", to: .medium, columns: 1, drawn: [:])
        #expect(arrangement == Self.arrangement)
        #expect(!CardArrangement.canPlace(.wide, columns: 3))
        #expect(CardArrangement.canPlace(.medium, columns: 3))
        #expect(!CardArrangement.canPlace(.small, columns: 1), "stacked cards have no lattice")
    }

    @Test
    func a_narrow_window_moves_down_past_the_cards_that_draw_there() {
        let arrangement = Self.arrangement
        let drawn = Self.drawn(arrangement, columns: 4)
        // The small card draws at (2, 2). Down, column 2 is free from row 4.
        #expect(arrangement.place(of: "a/Small", moved: .down, columns: 4, drawn: drawn) == Cell(column: 2, row: 4))
    }

    @Test
    func a_move_down_from_the_bottom_row_is_off() {
        // A step down would leave an empty row, which closes again.
        var arrangement = Self.arrangement
        arrangement.screen.append(Self.placed("a/Bottom", .small, 5, 4))
        let drawn = Self.drawn(arrangement, columns: 6)
        #expect(arrangement.place(of: "a/Bottom", moved: .down, columns: 6, drawn: drawn) == nil)
        #expect(arrangement.place(of: "a/Small", moved: .down, columns: 6, drawn: drawn) == Cell(column: 4, row: 4))
    }

    // MARK: - Points and cells

    @Test
    func a_point_goes_to_the_nearest_cell_and_a_cell_to_its_rect() {
        let pitch = CardLattice.cell + CardLattice.gap
        let rowPitch = CardLattice.row + CardLattice.gap
        // A row goes to the nearest whole cell (issue 1580).
        #expect(ProjectScreenGrid.cell(nearest: CGPoint(x: pitch * 2.4, y: rowPitch * 1.4)) == Cell(column: 2, row: 2))
        #expect(ProjectScreenGrid.cell(nearest: CGPoint(x: pitch * 2.4, y: rowPitch * 0.9)) == Cell(column: 2, row: 0))
        #expect(ProjectScreenGrid.cell(nearest: CGPoint(x: -pitch * 0.4, y: 0)) == Cell(column: 0, row: 0))
        let rect = ProjectScreenGrid.rect(of: CardLattice.Area(cell: Cell(column: 1, row: 2), span: CardSize.medium.span))
        #expect(rect == CGRect(x: pitch, y: rowPitch * 2, width: 280, height: 134))
        let layout = ProjectScreenGrid.layout(Self.arrangement.screen, width: 2 * ProjectScreenGrid.padding + ProjectScreenGrid.length(6))
        #expect(layout.frames.allSatisfy { $0.area.map(ProjectScreenGrid.rect(of:)) == $0.rect })
    }

    // MARK: - The first edit with no file

    @Test
    func the_first_edit_starts_from_the_default() {
        let offers = [Self.containers, Self.images]
        let first = CardArrangement.resolve(stored: nil, extensionOffers: offers, settled: ["docker"])
        // The project card and Shortcuts only: the user adds an extension
        // card from the gallery (issue 1369).
        #expect(first.screen.map(\.card) == CardOffer.defaultScreen.map(\.id))
        #expect(Set(first.seen) == Set((CardOffer.builtIn + offers).map(\.id)))
    }

    @Test
    func an_edit_with_no_change_has_no_changes() {
        var draft = CardEditDraft(projectID: UUID(), arrangement: Self.arrangement)
        #expect(!draft.hasChanges)
        draft.arrangement.removeFromScreen("a/Small")
        #expect(draft.hasChanges)
    }
}
