import Foundation

/// The arrangement that one window edits (design 018 §3, Edit Panels). The
/// window keeps it until the edit ends, so another window shows the change
/// only when the end writes `panels.yaml` (`AppState.endEditingPanels`).
struct PanelEditDraft: Equatable {
    /// The project whose screen the window edits.
    let projectID: UUID
    /// The arrangement when the edit started. An edit that changes nothing
    /// writes no file.
    let original: PanelArrangement
    var arrangement: PanelArrangement

    init(projectID: UUID, arrangement: PanelArrangement) {
        self.projectID = projectID
        original = arrangement
        self.arrangement = arrangement
    }

    var hasChanges: Bool { arrangement != original }
}

/// A direction of a move from the context menu of a panel.
enum PanelMoveDirection: CaseIterable {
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
/// panel that the user changed. The place comes from the window that edits:
/// `columns` is its number of lattice columns and `drawn` has the area where
/// each panel draws in it (`PanelLattice.layout`). A narrow window draws some
/// panels away from their stored cells, so the new place must be free there
/// and in the stored arrangement. Then the panel overlaps nothing that the
/// window shows now, and nothing in a wide window. A panel wider than the
/// window draws cut to its width, so its full width cannot be checked
/// there: it does not move, and a size wider than the window is not
/// offered (`canPlace`).
extension PanelArrangement {
    /// Whether a panel of `size` can get a new place in a window of
    /// `columns` columns: its full width fits the window.
    static func canPlace(_ size: PanelSize, columns: Int) -> Bool {
        columns >= 2 && size.span.columns <= columns
    }

    /// Takes a panel off the screen. It stays in `seen`, so it stays removed.
    mutating func removeFromScreen(_ id: String) {
        screen.removeAll { $0.panel == id }
    }

    /// Puts `offer` on the screen at `size`, at the first free cell in
    /// reading order of the full lattice, as Macterm adds a new panel.
    mutating func addToScreen(_ offer: PanelOffer, size: PanelSize) {
        guard !screen.contains(where: { $0.panel == offer.id }) else { return }
        let size = offer.sizes.contains(size) ? size : offer.size
        let cell = PanelLattice.firstFree(size.span, columns: PanelLattice.maximumColumns, occupied: screen.map(\.area))
        screen.append(Placed(panel: offer.id, size: size, cell: cell))
        if !seen.contains(offer.id) { seen.append(offer.id) }
    }

    /// The areas that the panel `id` must not overlap: the stored area of
    /// each other panel and the area where it draws in the window.
    func occupied(besides id: String, drawn: [String: PanelLattice.Area]) -> [PanelLattice.Area] {
        screen.filter { $0.panel != id }.flatMap { panel in
            [panel.area] + (drawn[panel.panel].map { [$0] } ?? [])
        }
    }

    /// The free place nearest to `target` for the panel `id` at `size`, in
    /// a window of `columns` columns: where a drop or a size change puts it.
    func nearestPlace(
        for id: String,
        size: PanelSize,
        to target: PanelLattice.Cell,
        columns: Int,
        drawn: [String: PanelLattice.Area]
    ) -> PanelLattice.Cell {
        PanelLattice.nearestFree(size.span, to: target, columns: columns, occupied: occupied(besides: id, drawn: drawn))
    }

    /// Drops the panel `id` at the free place nearest to `target`.
    mutating func drop(_ id: String, at target: PanelLattice.Cell, columns: Int, drawn: [String: PanelLattice.Area]) {
        guard let index = screen.firstIndex(where: { $0.panel == id }),
              Self.canPlace(screen[index].size, columns: columns)
        else { return }
        screen[index].cell = nearestPlace(for: id, size: screen[index].size, to: target, columns: columns, drawn: drawn)
    }

    /// The first free place from where the panel draws, one step at a time
    /// in `direction`. nil at the edge of the window, or when no place in
    /// that line is free: the menu item is then off.
    func place(
        of id: String,
        moved direction: PanelMoveDirection,
        columns: Int,
        drawn: [String: PanelLattice.Area]
    ) -> PanelLattice.Cell? {
        guard let panel = screen.first(where: { $0.panel == id }), Self.canPlace(panel.size, columns: columns) else { return nil }
        let start = drawn[id]?.cell ?? panel.cell
        let occupied = occupied(besides: id, drawn: drawn)
        let bottom = occupied.map { $0.cell.row + $0.span.rows }.max() ?? 0
        var cell = start
        while true {
            cell.column += direction.step.columns
            cell.row += direction.step.rows
            let area = PanelLattice.Area(cell: cell, span: panel.size.span)
            guard area.fits(columns: columns), cell.row <= max(bottom, start.row + 1) else { return nil }
            if !occupied.contains(where: area.overlaps) { return cell }
        }
    }

    /// Moves the panel `id` one place in `direction` (`place(of:moved:)`).
    mutating func move(_ id: String, _ direction: PanelMoveDirection, columns: Int, drawn: [String: PanelLattice.Area]) {
        guard let index = screen.firstIndex(where: { $0.panel == id }),
              let cell = place(of: id, moved: direction, columns: columns, drawn: drawn)
        else { return }
        screen[index].cell = cell
    }

    /// Gives the panel `id` the size `size`. It keeps the place where it
    /// draws when the new size fits there, else it goes to the free place
    /// nearest to it.
    mutating func resize(_ id: String, to size: PanelSize, columns: Int, drawn: [String: PanelLattice.Area]) {
        guard let index = screen.firstIndex(where: { $0.panel == id }), screen[index].size != size,
              Self.canPlace(size, columns: columns)
        else { return }
        let start = drawn[id]?.cell ?? screen[index].cell
        screen[index].size = size
        screen[index].cell = nearestPlace(for: id, size: size, to: start, columns: columns, drawn: drawn)
    }
}
