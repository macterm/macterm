@testable import Macterm
import Testing

/// The lattice of the project screen (design 018, Decision): free places,
/// no overlap, reading order for a new card, and a derived layout for a
/// narrow window that never changes the stored places.
struct CardLatticeTests {
    private typealias Cell = CardLattice.Cell
    private typealias Area = CardLattice.Area

    private static let small = CardSize.small.span
    private static let medium = CardSize.medium.span
    private static let large = CardSize.large.span

    private static func area(_ column: Int, _ row: Int, _ span: DesktopWidgetSpan) -> Area {
        Area(cell: Cell(column: column, row: row), span: span)
    }

    /// A size is in columns and half rows: a 134 pt cell is 2 rows (UI
    /// review 0919), and each size is whole cells (issue 1580). The other
    /// tests use these spans, so each of their rows is even.
    @Test
    func the_sizes_are_the_spans_of_the_design() {
        #expect(CardSize.small.span == DesktopWidgetSpan(columns: 1, rows: 2))
        #expect(CardSize.medium.span == DesktopWidgetSpan(columns: 2, rows: 2))
        #expect(CardSize.large.span == DesktopWidgetSpan(columns: 2, rows: 4))
        #expect(CardSize.wide.span == DesktopWidgetSpan(columns: 4, rows: 2))
    }

    @Test
    func areas_overlap_only_on_a_shared_cell() {
        #expect(Self.area(0, 0, Self.large).overlaps(Self.area(1, 2, Self.small)))
        #expect(!Self.area(0, 0, Self.large).overlaps(Self.area(2, 0, Self.small)), "edges touch, no shared cell")
        #expect(!Self.area(0, 0, Self.medium).overlaps(Self.area(0, 2, Self.medium)))
    }

    @Test
    func the_first_free_cell_is_in_reading_order() {
        #expect(CardLattice.firstFree(Self.medium, columns: 6, occupied: []) == Cell(column: 0, row: 0))
        let occupied = [Self.area(0, 0, Self.medium), Self.area(2, 0, Self.medium)]
        #expect(CardLattice.firstFree(Self.medium, columns: 6, occupied: occupied) == Cell(column: 4, row: 0))
        #expect(CardLattice.firstFree(Self.large, columns: 4, occupied: occupied) == Cell(column: 0, row: 2))
    }

    @Test
    func a_gap_takes_a_card_that_fits_it() {
        // A large card at the left leaves a column of one cell beside it.
        let occupied = [Self.area(0, 0, Self.large), Self.area(3, 0, Self.small)]
        #expect(CardLattice.firstFree(Self.small, columns: 4, occupied: occupied) == Cell(column: 2, row: 0))
        #expect(CardLattice.firstFree(Self.medium, columns: 4, occupied: occupied) == Cell(column: 2, row: 2))
    }

    @Test
    func the_nearest_free_cell_is_the_target_when_it_is_free() {
        #expect(CardLattice.nearestFree(Self.medium, to: Cell(column: 3, row: 4), columns: 6, occupied: []) == Cell(column: 3, row: 4))
    }

    @Test
    func the_nearest_free_cell_is_next_to_a_taken_target() {
        let occupied = [Self.area(2, 0, Self.medium)]
        // One step right is free, two cells left is not nearer.
        #expect(CardLattice.nearestFree(Self.small, to: Cell(column: 2, row: 0), columns: 6, occupied: occupied) == Cell(
            column: 1,
            row: 0
        ))
        #expect(CardLattice.nearestFree(Self.small, to: Cell(column: 3, row: 0), columns: 6, occupied: occupied) == Cell(
            column: 4,
            row: 0
        ))
    }

    @Test
    func the_nearest_free_cell_stays_in_the_columns() {
        #expect(CardLattice.nearestFree(Self.medium, to: Cell(column: 5, row: 0), columns: 6, occupied: []) == Cell(column: 4, row: 0))
        #expect(CardLattice.nearestFree(Self.medium, to: Cell(column: -3, row: -2), columns: 6, occupied: []) == Cell(column: 0, row: 0))
    }

    @Test
    func a_large_card_finds_the_nearest_free_square() {
        let occupied = [Self.area(0, 0, Self.medium), Self.area(2, 2, Self.small)]
        // (1, 1) and (2, 0) cover the small card; (0, 1) is in the first ring and free.
        #expect(CardLattice.nearestFree(Self.large, to: Cell(column: 1, row: 0), columns: 6, occupied: occupied) == Cell(
            column: 0,
            row: 2
        ))
        // With the left side taken too, the nearest free square is at the right.
        let more = occupied + [Self.area(0, 2, Self.medium)]
        #expect(CardLattice.nearestFree(Self.large, to: Cell(column: 1, row: 0), columns: 6, occupied: more) == Cell(column: 3, row: 0))
    }

    @Test
    func a_full_row_sends_a_card_below() {
        let occupied = [Self.area(0, 0, Self.medium), Self.area(2, 0, Self.medium), Self.area(4, 0, Self.medium)]
        #expect(CardLattice.nearestFree(Self.medium, to: Cell(column: 2, row: 0), columns: 6, occupied: occupied) == Cell(
            column: 2,
            row: 2
        ))
    }

    @Test
    func a_wide_window_draws_the_stored_places_with_their_gaps() {
        let stored = [Self.area(0, 0, Self.medium), Self.area(4, 4, Self.small)]
        #expect(CardLattice.layout(stored, columns: 6) == stored)
    }

    @Test
    func a_narrow_window_moves_only_the_cards_that_do_not_fit() {
        let stored = [Self.area(0, 0, Self.medium), Self.area(4, 0, Self.medium), Self.area(2, 2, Self.small)]
        let laid = CardLattice.layout(stored, columns: 4)
        #expect(laid[0] == stored[0])
        #expect(laid[2] == stored[2])
        // The card at column 4 takes the first free cell in reading order.
        #expect(laid[1] == Self.area(2, 0, Self.medium))
    }

    @Test
    func the_cards_that_move_go_in_the_reading_order_of_their_cells() {
        // The card lower on the screen is first in the list.
        let stored = [Self.area(5, 6, Self.small), Self.area(5, 0, Self.small)]
        let laid = CardLattice.layout(stored, columns: 2)
        #expect(laid == [Self.area(1, 0, Self.small), Self.area(0, 0, Self.small)])
    }

    @Test
    func two_stored_cards_on_one_cell_do_not_overlap() {
        let stored = [Self.area(0, 0, Self.medium), Self.area(1, 0, Self.small)]
        let laid = CardLattice.layout(stored, columns: 6)
        #expect(laid[0] == stored[0], "the first keeps its cell")
        #expect(laid[1] == Self.area(2, 0, Self.small))
    }

    @Test
    func a_span_wider_than_the_window_is_cut_to_its_width() {
        let laid = CardLattice.layout([Self.area(0, 0, Self.large), Self.area(2, 0, Self.small)], columns: 1)
        #expect(laid == [Self.area(0, 0, DesktopWidgetSpan(columns: 1, rows: 2)), Self.area(0, 4, Self.small)])
        for (index, area) in laid.enumerated() {
            #expect(!laid.enumerated().contains { $0.offset != index && $0.element.overlaps(area) })
        }
    }
}
