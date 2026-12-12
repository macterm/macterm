import CoreGraphics

/// Where each panel of the project screen draws at a width (design 018 §1,
/// free positions). Pure, so the rules have unit tests.
///
/// - A window of 2 or more columns draws the lattice (`PanelLattice.layout`):
///   at most 6 columns of `PanelLattice.cell` with `PanelLattice.gap`, a
///   panel that fits keeps its stored cell, and each other takes the first
///   free cell in reading order. The stored cells never change, so a wide
///   window shows the stored layout again.
/// - A window of fewer than 2 columns draws each panel at the full width,
///   one under the other, in the reading order of the stored cells.
enum ProjectScreenGrid {
    /// The space around the panels.
    static let padding: CGFloat = 32

    struct Frame: Equatable {
        let panel: String
        let size: PanelSize
        let rect: CGRect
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
        /// A panel whose card shows nothing still runs, so it can come back.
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
    /// - `drawing`: the extension panels whose card shows something now.
    ///
    /// With a file, a panel that draws nothing keeps its cells. With no file,
    /// the derived default is made from the panels that draw, so it has no
    /// hole, and it has Shortcuts when no extension panel draws.
    static func panels(
        stored: PanelArrangement?,
        installed: (offers: [PanelOffer], settled: Set<String>),
        extensionPanels: Bool,
        hasFolder: Bool,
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
            switch panel.panel {
            case PanelOffer.title.id,
                 PanelOffer.shortcuts.id: true
            case PanelOffer.folder.id: hasFolder
            default: runs.contains(panel.panel) && drawing.contains(panel.panel)
            }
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

    /// The length of `cells` lattice cells with the gaps between them.
    static func length(_ cells: Int) -> CGFloat {
        CGFloat(cells) * PanelLattice.cell + CGFloat(max(0, cells - 1)) * PanelLattice.gap
    }

    /// The layout of `placed` (the panels that draw, in stored order) in a
    /// screen `width` points wide.
    static func layout(_ placed: [PanelArrangement.Placed], width: CGFloat) -> Layout {
        let columns = columns(forWidth: width)
        guard columns >= 2 else { return stack(placed, width: max(0, width - 2 * padding)) }
        let areas = PanelLattice.layout(placed.map(\.area), columns: columns)
        let pitch = PanelLattice.cell + PanelLattice.gap
        let frames = zip(placed, areas).map { panel, area in
            Frame(panel: panel.panel, size: panel.size, rect: CGRect(
                x: CGFloat(area.cell.column) * pitch,
                y: CGFloat(area.cell.row) * pitch,
                width: length(area.span.columns),
                height: length(area.span.rows)
            ))
        }
        let bottom = frames.map(\.rect.maxY).max() ?? 0
        return Layout(frames: readingOrder(frames), size: CGSize(width: length(columns), height: bottom), columns: columns)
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
            let height = length(panel.size.span.rows)
            frames.append(Frame(panel: panel.panel, size: panel.size, rect: CGRect(x: 0, y: y, width: width, height: height)))
            y += height + PanelLattice.gap
        }
        return Layout(frames: frames, size: CGSize(width: width, height: max(0, y - PanelLattice.gap)), columns: 1)
    }
}
