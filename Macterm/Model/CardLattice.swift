import Foundation

/// The lattice of the cards on the project screen (design 018, Decision):
/// at most `maximumColumns` columns of `cell` with `gap`, and no row limit.
/// The maximum keeps the grid in the center of a wide window, so a user
/// cannot put too many cards in one row, and a narrower window reflows
/// it to fewer columns (Ethan, issue 0982). Four columns are the width of
/// Macterm's own wide cards (`CardSize.wide`), so the maximum cannot be
/// lower, and each row lines up with them.
/// A row is half a cell high (`row`), so that two rows and their gap are
/// one cell: a 134 pt card spans 2 rows. A card stands on whole cells only
/// (`rowsPerCell`, Ethan, issue 1580): each size spans an even number of
/// rows (`CardSize.span`), and each place that this type gives starts on
/// an even row, so no gap of half a cell stays. `cards.yaml` keeps the
/// half rows, so an older Macterm reads the file and loses no card.
/// A card has a stored cell (the top-left of its span) and stays there.
/// Pure and in whole cells. The idea is
/// `DesktopWidgetGrid`'s: spans on one lattice, never two on one cell, and
/// the nearest free cell in rings of growing distance.
enum CardLattice {
    static let maximumColumns = 4
    /// The width of a column.
    static let cell: CGFloat = 134
    static let gap: CGFloat = 12
    /// The height of a row: half a cell less half a gap.
    static let row: CGFloat = (cell - gap) / 2
    /// The rows of one cell. A card starts and ends on a whole cell.
    static let rowsPerCell = 2

    /// `row` moved down to the start of the next whole cell, or `row`
    /// when it starts a cell.
    static func wholeCellRow(_ row: Int) -> Int {
        (row + rowsPerCell - 1) / rowsPerCell * rowsPerCell
    }

    struct Cell: Hashable, CustomStringConvertible {
        var column: Int
        var row: Int

        var description: String { "(\(column), \(row))" }
    }

    /// The cells that a span covers with its top-left at a cell.
    struct Area: Equatable {
        var cell: Cell
        var span: DesktopWidgetSpan

        func overlaps(_ other: Area) -> Bool {
            cell.column < other.cell.column + other.span.columns
                && other.cell.column < cell.column + span.columns
                && cell.row < other.cell.row + other.span.rows
                && other.cell.row < cell.row + span.rows
        }

        func fits(columns: Int) -> Bool {
            cell.column >= 0 && cell.row >= 0 && cell.column + span.columns <= columns
        }
    }

    /// The first cell in reading order (row by row, left to right) where
    /// `span` fits in `columns` columns and overlaps nothing in `occupied`.
    /// It starts on a whole cell.
    static func firstFree(_ span: DesktopWidgetSpan, columns: Int, occupied: [Area]) -> Cell {
        let span = fitted(span, columns: columns)
        let columns = max(1, columns)
        var row = 0
        while true {
            for column in 0 ... (columns - span.columns) {
                let area = Area(cell: Cell(column: column, row: row), span: span)
                if !occupied.contains(where: area.overlaps) { return area.cell }
            }
            row += rowsPerCell
        }
    }

    /// The free cell nearest to `target` that holds `span` in `columns`
    /// columns. It searches square rings of growing size around `target`.
    /// In the first ring with a free cell, it takes the cell with the
    /// shortest straight distance, then the first in reading order. It
    /// gives a cell that starts on a whole cell only. Below every occupied
    /// cell there is always room, so it always finds one.
    static func nearestFree(_ span: DesktopWidgetSpan, to target: Cell, columns: Int, occupied: [Area]) -> Cell {
        let span = fitted(span, columns: columns)
        let lastColumn = max(1, columns) - span.columns
        let start = Cell(column: min(max(target.column, 0), lastColumn), row: wholeCellRow(max(target.row, 0)))
        let bottom = occupied.map { $0.cell.row + $0.span.rows }.max() ?? 0
        // The distance is in whole cells: one cell down is as near as one
        // cell to the side. At the distance down to `bottom`, the cell
        // under `start` is free.
        let reach = max(lastColumn, (bottom - start.row + rowsPerCell - 1) / rowsPerCell, 0)
        for distance in 0 ... reach {
            var best: (cell: Cell, score: Int)?
            for cellRow in max(-start.row / rowsPerCell, -distance) ... distance {
                let row = start.row + cellRow * rowsPerCell
                for column in max(0, start.column - distance) ... min(lastColumn, start.column + distance)
                    where max(abs(column - start.column), abs(cellRow)) == distance
                {
                    let area = Area(cell: Cell(column: column, row: row), span: span)
                    guard !occupied.contains(where: area.overlaps) else { continue }
                    let dx = column - start.column
                    let score = dx * dx + cellRow * cellRow
                    if best.map({ score < $0.score }) ?? true { best = (area.cell, score) }
                }
            }
            if let best { return best.cell }
        }
        return firstFree(span, columns: columns, occupied: occupied)
    }

    /// Where each card draws in a window of `columns` columns, in the order
    /// of `stored`. The stored places never change for it. A card that
    /// fits keeps its stored cell (the first of two that overlap keeps it).
    /// Each other card takes the first free cell in reading order, and the
    /// cards move in the reading order of their stored cells. A span wider
    /// than the window is cut to its width.
    static func layout(_ stored: [Area], columns: Int) -> [Area] {
        let columns = max(1, columns)
        var placed: [Area?] = Array(repeating: nil, count: stored.count)
        var occupied: [Area] = []
        for (index, area) in stored.enumerated() {
            let area = Area(cell: area.cell, span: fitted(area.span, columns: columns))
            if area.fits(columns: columns), !occupied.contains(where: area.overlaps) {
                placed[index] = area
                occupied.append(area)
            }
        }
        let moving = stored.indices.filter { placed[$0] == nil }.sorted { first, second in
            let (a, b) = (stored[first].cell, stored[second].cell)
            return (a.row, a.column, first) < (b.row, b.column, second)
        }
        for index in moving {
            let area = stored[index]
            let span = fitted(area.span, columns: columns)
            let moved = Area(cell: firstFree(span, columns: columns, occupied: occupied), span: span)
            placed[index] = moved
            occupied.append(moved)
        }
        return placed.compactMap(\.self)
    }

    private static func fitted(_ span: DesktopWidgetSpan, columns: Int) -> DesktopWidgetSpan {
        DesktopWidgetSpan(columns: min(span.columns, max(1, columns)), rows: span.rows)
    }
}
