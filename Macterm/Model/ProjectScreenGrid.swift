import CoreGraphics

/// Where each card of the project screen draws at a width (design 018 §1,
/// free positions). Pure, so the rules have unit tests.
///
/// - A window of 2 or more columns draws the lattice (`CardLattice.layout`):
///   at most `CardLattice.maximumColumns` (4) columns of `CardLattice.cell`, rows of `CardLattice.row`,
///   and `CardLattice.gap` between them. A
///   card that fits keeps its stored cell, and each other takes the first
///   free cell in reading order. The stored cells never change, so a wide
///   window shows the stored layout again.
/// - A window of fewer than 2 columns draws each card at the full width,
///   one under the other, in the reading order of the stored cells. A card
///   is as high as on the lattice.
enum ProjectScreenGrid {
    /// The space around the cards.
    static let padding: CGFloat = 32

    struct Frame: Equatable {
        let card: String
        let size: CardSize
        let rect: CGRect
        /// The lattice area where it draws; nil while the cards are stacked.
        var area: CardLattice.Area?
    }

    struct Layout: Equatable {
        /// The frames, in reading order, from the top left of `size`.
        let frames: [Frame]
        /// The size of the cards' area, with no padding.
        let size: CGSize
        /// The number of lattice columns; 1 when the cards are stacked.
        let columns: Int
    }

    /// The cards of one project's screen.
    struct Cards: Equatable {
        /// The cards that draw, in stored order.
        let placed: [CardArrangement.Placed]
        /// The ids of the extension cards that run while the screen shows.
        let running: [String]
    }

    /// The cards of a project's screen.
    ///
    /// - `stored`: the arrangement of `cards.yaml`, nil with no file.
    /// - `installed`: the offers of the installed extension cards and the
    ///   settled extensions (`ExtensionCard.read`), for
    ///   `CardArrangement.resolve`.
    /// - `extensionCards`: false for a remote project and a project with
    ///   no folder, which draw no extension card (design 017 §4, option A).
    /// - `drawing`: the extension cards that draw. For a local project
    ///   with a folder, that is every installed extension card: a card
    ///   that cannot run shows why (Ethan, UI review 0927).
    ///
    /// Macterm's own cards always draw. A card that draws nothing keeps its
    /// cells. With no file, the screen is the derived default: the project
    /// card and Shortcuts.
    static func cards(
        stored: CardArrangement?,
        installed: (offers: [CardOffer], settled: Set<String>),
        extensionCards: Bool,
        drawing: Set<String>
    ) -> Cards {
        let offers = installed.offers
        let screenOffers = extensionCards ? offers.filter { $0.places.contains(.screen) } : []
        let arrangement = CardArrangement.resolve(stored: stored, extensionOffers: offers, settled: installed.settled)
        let onScreen = Set(arrangement.screen.map(\.card))
        let running = screenOffers.map(\.id).filter(onScreen.contains)
        let runs = Set(running)
        let placed = arrangement.screen.filter { card in
            CardOffer.owner(of: card.card) == CardOffer.macterm
                || runs.contains(card.card) && drawing.contains(card.card)
        }
        return Cards(placed: placed, running: running)
    }

    /// The number of lattice columns in `width` points of the screen (the
    /// padding included), at most `CardLattice.maximumColumns`.
    static func columns(forWidth width: CGFloat) -> Int {
        let content = width - 2 * padding
        let pitch = CardLattice.cell + CardLattice.gap
        let fit = Int(((content + CardLattice.gap) / pitch).rounded(.down))
        return min(CardLattice.maximumColumns, max(0, fit))
    }

    /// The width of `columns` lattice columns with the gaps between them.
    static func length(_ columns: Int) -> CGFloat {
        CGFloat(columns) * CardLattice.cell + CGFloat(max(0, columns - 1)) * CardLattice.gap
    }

    /// The height of `rows` lattice rows with the gaps between them.
    static func height(_ rows: Int) -> CGFloat {
        CGFloat(rows) * CardLattice.row + CGFloat(max(0, rows - 1)) * CardLattice.gap
    }

    /// The layout of `placed` (the cards that draw, in stored order) in a
    /// screen `width` points wide. A row that none of them covers does not
    /// draw (`CardArrangement.closingEmptyRows`): a card that draws
    /// nothing keeps its stored cell, and leaves no hole (UI review 0970).
    static func layout(_ placed: [CardArrangement.Placed], width: CGFloat) -> Layout {
        let placed = CardArrangement.closingEmptyRows(placed)
        let columns = columns(forWidth: width)
        guard columns >= 2 else { return stack(placed, width: max(0, width - 2 * padding)) }
        let areas = CardLattice.layout(placed.map(\.area), columns: columns)
        let frames = zip(placed, areas).map { card, area in
            Frame(card: card.card, size: card.size, rect: rect(of: area), area: area)
        }
        let bottom = frames.map(\.rect.maxY).max() ?? 0
        return Layout(frames: readingOrder(frames), size: CGSize(width: length(columns), height: bottom), columns: columns)
    }

    /// Where `area` draws, from the top left of the cards' area.
    static func rect(of area: CardLattice.Area) -> CGRect {
        CGRect(
            x: CGFloat(area.cell.column) * (CardLattice.cell + CardLattice.gap),
            y: CGFloat(area.cell.row) * (CardLattice.row + CardLattice.gap),
            width: length(area.span.columns),
            height: height(area.span.rows)
        )
    }

    /// The lattice cell nearest to `point`, a top-left corner in the
    /// cards' area: where a drag puts a card. It starts on a whole cell
    /// (`CardLattice.rowsPerCell`).
    static func cell(nearest point: CGPoint) -> CardLattice.Cell {
        let cellHeight = CGFloat(CardLattice.rowsPerCell) * (CardLattice.row + CardLattice.gap)
        return CardLattice.Cell(
            column: Int((point.x / (CardLattice.cell + CardLattice.gap)).rounded()),
            row: Int((point.y / cellHeight).rounded()) * CardLattice.rowsPerCell
        )
    }

    /// The cell where a drag of `frame` by `translation` drops it: the cell
    /// nearest to the card's moved top-left corner.
    static func dropCell(of frame: Frame, translation: CGSize) -> CardLattice.Cell {
        cell(nearest: CGPoint(x: frame.rect.minX + translation.width, y: frame.rect.minY + translation.height))
    }

    /// Where the cards draw while a drag of `frame` goes on: the layout of
    /// the window after the drop (`CardArrangement.drop`, Ethan, issues
    /// 1036 and 1047). The dragged card is at the cell under it, each card
    /// that it pushes aside is at its new place, the empty rows are closed,
    /// and a card that a narrow window draws away from its stored cell is
    /// where the drop puts it. So the drag shows what the drop gives. The
    /// dragged card snaps from cell to cell: no card follows the pointer.
    /// A pushed card goes back when the drag leaves it. Empty when the card
    /// cannot move: then each card stays at its frame.
    static func dragRects(
        of frame: Frame,
        translation: CGSize,
        in arrangement: CardArrangement,
        columns: Int,
        drawn: [String: CardLattice.Area]
    ) -> [String: CGRect] {
        guard CardArrangement.canPlace(frame.size, columns: columns),
              arrangement.screen.contains(where: { $0.card == frame.card })
        else { return [:] }
        var dropped = arrangement
        dropped.drop(frame.card, at: dropCell(of: frame, translation: translation), columns: columns, drawn: drawn)
        let placed = CardArrangement.closingEmptyRows(dropped.screen.filter { drawn[$0.card] != nil })
        let areas = CardLattice.layout(placed.map(\.area), columns: columns)
        return Dictionary(zip(placed.map(\.card), areas.map(rect(of:)))) { first, _ in first }
    }

    /// The number of lattice rows that `height` points of cards cover:
    /// the rows of the gridlines in edit mode.
    static func rows(forHeight height: CGFloat) -> Int {
        max(0, Int(((height + CardLattice.gap) / (CardLattice.row + CardLattice.gap)).rounded()))
    }

    /// The free places that the gridlines of edit mode outline in `rows`
    /// lattice rows of `columns` columns: one for each whole cell, because
    /// every card stands on whole cells (issue 1580).
    static func gridCells(columns: Int, rows: Int) -> [CardLattice.Area] {
        let cellRows = (rows + CardLattice.rowsPerCell - 1) / CardLattice.rowsPerCell
        return (0 ..< cellRows * max(columns, 0)).map { index in
            CardLattice.Area(
                cell: CardLattice.Cell(column: index % columns, row: index / columns * CardLattice.rowsPerCell),
                span: DesktopWidgetSpan(columns: 1, rows: CardLattice.rowsPerCell)
            )
        }
    }

    /// The frames in the order that a reader sees them, so VoiceOver reads
    /// the cards as they draw.
    private static func readingOrder(_ frames: [Frame]) -> [Frame] {
        frames.enumerated().sorted { first, second in
            let (a, b) = (first.element.rect.origin, second.element.rect.origin)
            return (a.y, a.x, first.offset) < (b.y, b.x, second.offset)
        }.map(\.element)
    }

    /// Each card at `width`, one under the other, in reading order.
    private static func stack(_ placed: [CardArrangement.Placed], width: CGFloat) -> Layout {
        let ordered = placed.enumerated().sorted { first, second in
            let (a, b) = (first.element.cell, second.element.cell)
            if a.row != b.row { return a.row < b.row }
            if a.column != b.column { return a.column < b.column }
            return first.offset < second.offset
        }
        var frames: [Frame] = []
        var y: CGFloat = 0
        for (_, card) in ordered {
            let tall = height(card.size.span.rows)
            frames.append(Frame(card: card.card, size: card.size, rect: CGRect(x: 0, y: y, width: width, height: tall)))
            y += tall + CardLattice.gap
        }
        return Layout(frames: frames, size: CGSize(width: width, height: max(0, y - CardLattice.gap)), columns: 1)
    }
}
