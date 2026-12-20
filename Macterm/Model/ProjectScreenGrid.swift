import CoreGraphics

/// Where each panel of the project screen draws at a width (design 018 §1,
/// free positions). Pure, so the rules have unit tests.
///
/// - A window of 2 or more columns draws the lattice (`PanelLattice.layout`):
///   at most `PanelLattice.maximumColumns` (4) columns of `PanelLattice.cell`, rows of `PanelLattice.row`,
///   and `PanelLattice.gap` between them. A
///   panel that fits keeps its stored cell, and each other takes the first
///   free cell in reading order. The stored cells never change, so a wide
///   window shows the stored layout again.
/// - A window of fewer than 2 columns draws each panel at the full width,
///   one under the other, in the reading order of the stored cells. A panel
///   is as high as on the lattice, or `PanelOffer.stackedRows` high.
enum ProjectScreenGrid {
    /// The space around the panels.
    static let padding: CGFloat = 32

    struct Frame: Equatable {
        let panel: String
        let size: PanelSize
        let rect: CGRect
        /// The lattice area where it draws; nil while the panels are stacked.
        var area: PanelLattice.Area?
    }

    struct Layout: Equatable {
        /// The frames, in reading order, from the top left of `size`.
        let frames: [Frame]
        /// The size of the panels' area, with no padding.
        let size: CGSize
        /// The number of lattice columns; 1 when the panels are stacked.
        let columns: Int
    }

    /// The panels of one project's screen.
    struct Panels: Equatable {
        /// The panels that draw, in stored order.
        let placed: [PanelArrangement.Placed]
        /// The ids of the extension panels that run while the screen shows.
        let running: [String]
    }

    /// The panels of a project's screen.
    ///
    /// - `stored`: the arrangement of `panels.yaml`, nil with no file.
    /// - `installed`: the offers of the installed extension panels and the
    ///   settled extensions (`ExtensionPanel.read`), for
    ///   `PanelArrangement.resolve`.
    /// - `extensionPanels`: false for a remote project and a project with
    ///   no folder, which draw no extension panel (design 017 §4, option A).
    /// - `drawing`: the extension panels that draw. For a local project
    ///   with a folder, that is every installed extension panel: a card
    ///   that cannot run shows why (Ethan, UI review 0927).
    ///
    /// Macterm's own panels always draw. With a file, a panel that draws
    /// nothing keeps its cells. With no file,
    /// the derived default is made from the panels that draw, so it has no
    /// hole, and it has Shortcuts when no extension panel draws.
    static func panels(
        stored: PanelArrangement?,
        installed: (offers: [PanelOffer], settled: Set<String>),
        extensionPanels: Bool,
        drawing: Set<String>
    ) -> Panels {
        let offers = installed.offers
        let screenOffers = extensionPanels ? offers.filter { $0.places.contains(.screen) } : []
        let arrangement: PanelArrangement
        let running: [String]
        if let stored {
            arrangement = PanelArrangement.resolve(stored: stored, extensionOffers: offers, settled: installed.settled)
            let onScreen = Set(arrangement.screen.map(\.panel))
            running = screenOffers.map(\.id).filter(onScreen.contains)
        } else {
            arrangement = PanelArrangement.derived(extensionOffers: screenOffers.filter { drawing.contains($0.id) })
            running = screenOffers.map(\.id)
        }
        let runs = Set(running)
        let placed = arrangement.screen.filter { panel in
            PanelOffer.owner(of: panel.panel) == PanelOffer.macterm
                || runs.contains(panel.panel) && drawing.contains(panel.panel)
        }
        return Panels(placed: placed, running: running)
    }

    /// The number of lattice columns in `width` points of the screen (the
    /// padding included), at most `PanelLattice.maximumColumns`.
    static func columns(forWidth width: CGFloat) -> Int {
        let content = width - 2 * padding
        let pitch = PanelLattice.cell + PanelLattice.gap
        let fit = Int(((content + PanelLattice.gap) / pitch).rounded(.down))
        return min(PanelLattice.maximumColumns, max(0, fit))
    }

    /// The width of `columns` lattice columns with the gaps between them.
    static func length(_ columns: Int) -> CGFloat {
        CGFloat(columns) * PanelLattice.cell + CGFloat(max(0, columns - 1)) * PanelLattice.gap
    }

    /// The height of `rows` lattice rows with the gaps between them.
    static func height(_ rows: Int) -> CGFloat {
        CGFloat(rows) * PanelLattice.row + CGFloat(max(0, rows - 1)) * PanelLattice.gap
    }

    /// The layout of `placed` (the panels that draw, in stored order) in a
    /// screen `width` points wide. A row that none of them covers does not
    /// draw (`PanelArrangement.closingEmptyRows`): a panel that draws
    /// nothing keeps its stored cell, and leaves no hole (UI review 0970).
    static func layout(_ placed: [PanelArrangement.Placed], width: CGFloat) -> Layout {
        let placed = PanelArrangement.closingEmptyRows(placed)
        let columns = columns(forWidth: width)
        guard columns >= 2 else { return stack(placed, width: max(0, width - 2 * padding)) }
        let areas = PanelLattice.layout(placed.map(\.area), columns: columns)
        let frames = zip(placed, areas).map { panel, area in
            Frame(panel: panel.panel, size: panel.size, rect: rect(of: area), area: area)
        }
        let bottom = frames.map(\.rect.maxY).max() ?? 0
        return Layout(frames: readingOrder(frames), size: CGSize(width: length(columns), height: bottom), columns: columns)
    }

    /// Where `area` draws, from the top left of the panels' area.
    static func rect(of area: PanelLattice.Area) -> CGRect {
        CGRect(
            x: CGFloat(area.cell.column) * (PanelLattice.cell + PanelLattice.gap),
            y: CGFloat(area.cell.row) * (PanelLattice.row + PanelLattice.gap),
            width: length(area.span.columns),
            height: height(area.span.rows)
        )
    }

    /// The lattice cell nearest to `point`, a top-left corner in the
    /// panels' area: where a drag puts a panel.
    static func cell(nearest point: CGPoint) -> PanelLattice.Cell {
        PanelLattice.Cell(
            column: Int((point.x / (PanelLattice.cell + PanelLattice.gap)).rounded()),
            row: Int((point.y / (PanelLattice.row + PanelLattice.gap)).rounded())
        )
    }

    /// The cell where a drag of `frame` by `translation` drops it: the cell
    /// nearest to the panel's moved top-left corner.
    static func dropCell(of frame: Frame, translation: CGSize) -> PanelLattice.Cell {
        cell(nearest: CGPoint(x: frame.rect.minX + translation.width, y: frame.rect.minY + translation.height))
    }

    /// Where the dragged `frame` draws while the drag goes on: at the free
    /// place where its drop puts it (`PanelArrangement.nearestPlace`), so
    /// it snaps from cell to cell (Ethan, issue 1036). Nil where no drop
    /// is: then it stays at its frame.
    ///
    /// It is the place before the empty rows close. The other panels draw
    /// at their places until the drop, so the place after the close can be
    /// under one of them. The drop then closes the rows, as each edit does.
    static func dragRect(
        of frame: Frame,
        translation: CGSize,
        in arrangement: PanelArrangement,
        columns: Int,
        drawn: [String: PanelLattice.Area]
    ) -> CGRect? {
        guard let span = frame.area?.span, PanelArrangement.canPlace(frame.size, columns: columns) else { return nil }
        let target = dropCell(of: frame, translation: translation)
        let cell = arrangement.nearestPlace(for: frame.panel, size: frame.size, to: target, columns: columns, drawn: drawn)
        return rect(of: PanelLattice.Area(cell: cell, span: span))
    }

    /// The frames in the order that a reader sees them, so VoiceOver reads
    /// the panels as they draw.
    private static func readingOrder(_ frames: [Frame]) -> [Frame] {
        frames.enumerated().sorted { first, second in
            let (a, b) = (first.element.rect.origin, second.element.rect.origin)
            return (a.y, a.x, first.offset) < (b.y, b.x, second.offset)
        }.map(\.element)
    }

    /// Each panel at `width`, one under the other, in reading order.
    private static func stack(_ placed: [PanelArrangement.Placed], width: CGFloat) -> Layout {
        let ordered = placed.enumerated().sorted { first, second in
            let (a, b) = (first.element.cell, second.element.cell)
            if a.row != b.row { return a.row < b.row }
            if a.column != b.column { return a.column < b.column }
            return first.offset < second.offset
        }
        var frames: [Frame] = []
        var y: CGFloat = 0
        for (_, panel) in ordered {
            let tall = height(PanelOffer.stackedRows(of: panel.panel, size: panel.size))
            frames.append(Frame(panel: panel.panel, size: panel.size, rect: CGRect(x: 0, y: y, width: width, height: tall)))
            y += tall + PanelLattice.gap
        }
        return Layout(frames: frames, size: CGSize(width: width, height: max(0, y - PanelLattice.gap)), columns: 1)
    }
}
