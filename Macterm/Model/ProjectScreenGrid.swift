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
        /// The frames, in the order of the stored panels, from the top left
        /// of `size`.
        let frames: [Frame]
        /// The size of the panels' area, with no padding.
        let size: CGSize
        /// The number of lattice columns; 1 when the panels are stacked.
        let columns: Int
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
        return Layout(frames: frames, size: CGSize(width: length(columns), height: bottom), columns: columns)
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
