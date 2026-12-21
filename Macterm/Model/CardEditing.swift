import Foundation

/// The arrangement that one window edits (design 018 §3, Edit Cards). The
/// window keeps it until the edit ends, so another window shows the change
/// only when the end writes `cards.yaml` (`AppState.endEditingCards`).
struct CardEditDraft: Equatable {
    /// The project whose screen the window edits.
    let projectID: UUID
    /// The arrangement when the edit started. An edit that changes nothing
    /// writes no file.
    let original: CardArrangement
    var arrangement: CardArrangement

    init(projectID: UUID, arrangement: CardArrangement) {
        self.projectID = projectID
        original = arrangement
        self.arrangement = arrangement
    }

    var hasChanges: Bool { arrangement != original }
}

/// A direction of a move from the context menu of a card.
enum CardMoveDirection: CaseIterable {
    case up
    case down
    case left
    case right

    var step: (columns: Int, rows: Int) {
        switch self {
        case .up: (0, -1)
        case .down: (0, 1)
        case .left: (-1, 0)
        case .right: (1, 0)
        }
    }
}

/// The edits of the project screen's arrangement (design 018 §3 and its
/// Decision, free positions). Pure, so the rules have unit tests.
///
/// A move, a drop and a size change write only the cell and size of the
/// card that the user changed. The place comes from the window that edits:
/// `columns` is its number of lattice columns and `drawn` has the area where
/// each card draws in it (`CardLattice.layout`). A narrow window draws some
/// cards away from their stored cells, so the new place must be free there
/// and in the stored arrangement. Then the card overlaps nothing that the
/// window shows now, and nothing in a wide window. A card wider than the
/// window draws cut to its width, so its full width cannot be checked
/// there: it does not move, and a size wider than the window is not
/// offered (`canPlace`).
///
/// **No edit leaves an empty row** (`closeEmptyRows`, UI review 0961): after
/// each edit, a row that no card covers goes, and the cards under it move
/// up. A drop below the cards therefore lands right under them, and a
/// smaller size or a removed card leaves no hole that reads as a bug.
///
/// **Only the cards that the screen draws count** (UI review 0970). A
/// card that draws nothing (an extension that is not installed, a card
/// that shows nothing) keeps its stored cell, but it covers no row and
/// takes no place in the rules: `shown` names the cards that draw, and
/// for a drop, a move and a size change they are the keys of `drawn`. When
/// it draws again, `CardLattice.layout` gives it a free cell if its own is
/// taken.
extension CardArrangement {
    /// Whether a card of `size` can get a new place in a window of
    /// `columns` columns: its full width fits the window.
    static func canPlace(_ size: CardSize, columns: Int) -> Bool {
        columns >= 2 && size.span.columns <= columns
    }

    /// Takes a card off the screen. It stays in `seen`, so it stays removed.
    /// `shown`: the cards that the screen draws (nil: all).
    mutating func removeFromScreen(_ id: String, shown: Set<String>? = nil) {
        screen.removeAll { $0.card == id }
        closeEmptyRows(counting: shown)
    }

    /// Removes each row above the last card that no card of `shown` (nil:
    /// any card) covers. The cards under such a row move up one row for
    /// it, so the columns and the order of the cards stay.
    mutating func closeEmptyRows(counting shown: Set<String>? = nil) {
        screen = Self.closingEmptyRows(screen, counting: shown)
    }

    /// `placed` with the empty rows closed (`closeEmptyRows`). The project
    /// screen draws its cards so too, so a card that draws nothing leaves
    /// no hole before the first edit.
    static func closingEmptyRows(_ placed: [Placed], counting shown: Set<String>? = nil) -> [Placed] {
        var covered = Set<Int>()
        for card in placed where shown?.contains(card.card) ?? true {
            covered.formUnion(card.cell.row ..< card.cell.row + card.size.span.rows)
        }
        let last = covered.max() ?? 0
        let empty = (0 ..< last).filter { !covered.contains($0) }
        guard !empty.isEmpty else { return placed }
        return placed.map { card in
            var card = card
            let row = card.cell.row
            card.cell.row = max(0, row - empty.count(where: { $0 < row }))
            return card
        }
    }

    /// The arrangement with the card `id` at `cell`, after the empty rows
    /// close: what a drop or a move there gives.
    func placing(_ id: String, at cell: CardLattice.Cell, shown: Set<String>? = nil) -> CardArrangement {
        var arrangement = self
        if let index = arrangement.screen.firstIndex(where: { $0.card == id }) {
            arrangement.screen[index].cell = cell
        }
        arrangement.closeEmptyRows(counting: shown)
        return arrangement
    }

    /// The cards that draw, for the rules of a drop, a move and a size
    /// change: the keys of `drawn`.
    private static func shown(_ drawn: [String: CardLattice.Area]) -> Set<String> {
        Set(drawn.keys)
    }

    /// Puts `offer` on the screen at `size`, at the first free cell in
    /// reading order of the full lattice among the cards of `shown` (nil:
    /// all), as Macterm adds a new card.
    mutating func addToScreen(_ offer: CardOffer, size: CardSize, shown: Set<String>? = nil) {
        guard !screen.contains(where: { $0.card == offer.id }) else { return }
        let size = offer.sizes.contains(size) ? size : offer.size
        let taken = screen.filter { shown?.contains($0.card) ?? true }.map(\.area)
        let cell = CardLattice.firstFree(size.span, columns: CardLattice.maximumColumns, occupied: taken)
        screen.append(Placed(card: offer.id, size: size, cell: cell))
        if !seen.contains(offer.id) { seen.append(offer.id) }
        closeEmptyRows(counting: shown.map { $0.union([offer.id]) })
    }

    /// The areas that the card `id` must not overlap: the stored area of
    /// each other card that draws, and the area where it draws in the
    /// window. A card that draws nothing takes no place.
    func occupied(besides id: String, drawn: [String: CardLattice.Area]) -> [CardLattice.Area] {
        screen.filter { $0.card != id }.flatMap { card -> [CardLattice.Area] in
            guard let area = drawn[card.card] else { return [] }
            return [card.area, area]
        }
    }

    /// The free place nearest to `target` for the card `id` at `size`, in
    /// a window of `columns` columns: where a drop or a size change puts it.
    func nearestPlace(
        for id: String,
        size: CardSize,
        to target: CardLattice.Cell,
        columns: Int,
        drawn: [String: CardLattice.Area]
    ) -> CardLattice.Cell {
        CardLattice.nearestFree(size.span, to: target, columns: columns, occupied: occupied(besides: id, drawn: drawn))
    }

    /// Drops the card `id` at the free place nearest to `target`.
    mutating func drop(_ id: String, at target: CardLattice.Cell, columns: Int, drawn: [String: CardLattice.Area]) {
        guard let index = screen.firstIndex(where: { $0.card == id }),
              Self.canPlace(screen[index].size, columns: columns)
        else { return }
        self = placing(
            id,
            at: nearestPlace(for: id, size: screen[index].size, to: target, columns: columns, drawn: drawn),
            shown: Self.shown(drawn)
        )
    }

    /// Where a drop of the card `id` at `target` puts it, after the empty
    /// rows close: the place that the drag shows.
    func dropPlace(of id: String, at target: CardLattice.Cell, columns: Int, drawn: [String: CardLattice.Area]) -> Placed? {
        var arrangement = self
        arrangement.drop(id, at: target, columns: columns, drawn: drawn)
        return arrangement.screen.first { $0.card == id }
    }

    /// The first free place from where the card draws, one step at a time
    /// in `direction`, that changes the arrangement after the empty rows
    /// close. nil at the edge of the window, or when no place in that line
    /// is free: the menu item is then off. A move down from the bottom row
    /// gives nil, because the empty row it leaves closes again.
    func place(
        of id: String,
        moved direction: CardMoveDirection,
        columns: Int,
        drawn: [String: CardLattice.Area]
    ) -> CardLattice.Cell? {
        guard let card = screen.first(where: { $0.card == id }), Self.canPlace(card.size, columns: columns) else { return nil }
        let start = drawn[id]?.cell ?? card.cell
        let occupied = occupied(besides: id, drawn: drawn)
        let bottom = occupied.map { $0.cell.row + $0.span.rows }.max() ?? 0
        let unmoved = placing(id, at: start, shown: Self.shown(drawn))
        var cell = start
        while true {
            cell.column += direction.step.columns
            cell.row += direction.step.rows
            let area = CardLattice.Area(cell: cell, span: card.size.span)
            guard area.fits(columns: columns), cell.row <= max(bottom, start.row + 1) else { return nil }
            if !occupied.contains(where: area.overlaps),
               placing(id, at: cell, shown: Self.shown(drawn)).screen != unmoved.screen { return cell }
        }
    }

    /// Moves the card `id` one place in `direction` (`place(of:moved:)`).
    mutating func move(_ id: String, _ direction: CardMoveDirection, columns: Int, drawn: [String: CardLattice.Area]) {
        guard let cell = place(of: id, moved: direction, columns: columns, drawn: drawn) else { return }
        self = placing(id, at: cell, shown: Self.shown(drawn))
    }

    /// Gives the card `id` the size `size`. It keeps the place where it
    /// draws when the new size fits there, else it goes to the free place
    /// nearest to it.
    mutating func resize(_ id: String, to size: CardSize, columns: Int, drawn: [String: CardLattice.Area]) {
        guard let index = screen.firstIndex(where: { $0.card == id }), screen[index].size != size,
              Self.canPlace(size, columns: columns)
        else { return }
        let start = drawn[id]?.cell ?? screen[index].cell
        screen[index].size = size
        self = placing(id, at: nearestPlace(for: id, size: size, to: start, columns: columns, drawn: drawn), shown: Self.shown(drawn))
    }
}

/// The edits of the Project Insights list (design 018 §4): an order with
/// no cells and no sizes. `shown` names the cards that Insights shows, in
/// their order (`ProjectCardGrid.Screen.insights`). A card that shows
/// nothing (an extension that is not installed) keeps its place among the
/// others, as on the screen.
extension CardArrangement {
    /// The cards of Insights that a project can show, in their order:
    /// Macterm's own sections, and the extension cards of `drawing`.
    func insightsShown(drawing: Set<String>) -> [String] {
        let builtIn = Set(CardOffer.builtIn.filter { $0.places.contains(.insights) }.map(\.id))
        return insights.filter { builtIn.contains($0) || drawing.contains($0) }
    }

    /// Takes a card out of `place`. It stays in `seen`, so it stays removed.
    /// `shown`: the cards that the screen draws (nil: all).
    mutating func remove(_ id: String, from place: CardPlace, shown: Set<String>? = nil) {
        switch place {
        case .screen: removeFromScreen(id, shown: shown)
        case .insights: removeFromInsights(id)
        }
    }

    /// Takes a card out of Insights. It stays in `seen`, so it stays removed.
    mutating func removeFromInsights(_ id: String) {
        insights.removeAll { $0 == id }
    }

    /// Puts `offer` at the end of Insights, as the card gallery adds it.
    mutating func addToInsights(_ offer: CardOffer) {
        guard offer.places.contains(.insights), !insights.contains(offer.id) else { return }
        insights.append(offer.id)
        if !seen.contains(offer.id) { seen.append(offer.id) }
    }

    /// Puts the card `id` at `index` among the other cards of `shown`: before
    /// the card that has that index, or after the last one.
    mutating func moveInInsights(_ id: String, to index: Int, among shown: [String]) {
        let others = shown.filter { $0 != id }
        guard insights.contains(id), let last = others.last else { return }
        var list = insights.filter { $0 != id }
        if index < others.count, let place = list.firstIndex(of: others[max(index, 0)]) {
            list.insert(id, at: place)
        } else if let place = list.firstIndex(of: last) {
            list.insert(id, at: place + 1)
        }
        insights = list
    }

    /// The index among the other cards of `shown` that a move of `id` one
    /// place up or down gives. nil at the top or the bottom, and for a move
    /// to the left or the right: the list has one column.
    static func insightsIndex(of id: String, moved direction: CardMoveDirection, among shown: [String]) -> Int? {
        guard let index = shown.firstIndex(of: id) else { return nil }
        switch direction {
        case .up: return index > 0 ? index - 1 : nil
        case .down: return index < shown.count - 1 ? index + 1 : nil
        case .left,
             .right: return nil
        }
    }

    /// The index among the other cards of `shown` where a drag of `id` by
    /// `translation` points: the number of other cards whose middle is above
    /// the middle of the dragged card. The places come from the list before
    /// the drag, from the height of each card and the `spacing` between them.
    static func insightsDropIndex(
        of id: String,
        translation: CGFloat,
        in shown: [String],
        heights: [String: CGFloat],
        spacing: CGFloat
    ) -> Int {
        var middles: [String: CGFloat] = [:]
        var top: CGFloat = 0
        for card in shown {
            let height = heights[card] ?? 0
            middles[card] = top + height / 2
            top += height + spacing
        }
        let dragged = (middles[id] ?? 0) + translation
        return shown.count { $0 != id && (middles[$0] ?? 0) < dragged }
    }
}
