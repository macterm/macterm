import AppKit
import UniformTypeIdentifiers

/// The rows of the sidebar List that come from the model: the pinned
/// records, the project tree, the tabs of each project and the scratch
/// tabs. While a drag is on the sidebar, the List draws a held copy
/// (`SidebarDragPresence.heldRows`).
struct SidebarRows {
    var pinned: [PinnedTabRecord]
    var nodes: [SidebarNode]
    /// The tabs of each project of `nodes` and of `bottom`.
    var tabs: [UUID: [TerminalTab]]
    /// The project of the scratch rows, when the List draws them.
    var bottom: Project?

    func tabs(of projectID: UUID) -> [TerminalTab] {
        tabs[projectID] ?? []
    }
}

/// Whether a drag is on the sidebar, and the rows that the List draws
/// during the drag. Each drop view of the sidebar tells when it holds a
/// drag or lets it go: the rows (`OutlineGapDropGuard.observeRowDrag`), a
/// project header and the pin strip. A drop anywhere in the sidebar clears
/// all of them (`reset`). The rows report their drop after
/// `performDragOperation:`.
///
/// **The List does not change its rows under a drag.** The first view that
/// holds a drag takes a copy of the rows (`heldRows`). The List draws the
/// copy until the drag ends, and then it draws the model again, with each
/// change that came during the drag. A model change during a drag (a batch
/// of the server, a tab that the CLI closes) therefore moves no row under
/// the pointer and no open drop gap (issue 0728). The rows that open and
/// close are not in the copy: a closed project opens under a held drag,
/// and `OutlineGapDropGuard` keeps the gap through that row update.
///
/// A drag that goes from one drop view to the next leaves the first view
/// before it enters the second. Thus the drag ends one turn of the run
/// loop after the last view lets go, and only if no view took the drag.
/// If the pin band closed at once, the rows would move up under the
/// pointer. The rows would then take the drag, and the band would open
/// again.
@MainActor @Observable
final class SidebarDragPresence {
    enum Holder: Hashable {
        case rows
        case header(UUID)
        case strip
    }

    /// True while a drag that can pin (a tab or a pane) is on the sidebar.
    /// With no pinned tab, the pin strip then opens its band
    /// (`PinTabDropZone`).
    private(set) var isPinDragActive = false
    /// The rows that the List draws while a drag is on the sidebar. Nil
    /// when no drag is on it.
    private(set) var heldRows: SidebarRows?
    /// Each view that holds the drag, and whether the drag can pin.
    @ObservationIgnored
    private var holders: [Holder: Bool] = [:]

    /// `holder` takes the drag or lets it go. `rows` gives the rows to hold
    /// when no view held a drag before.
    func set(_ holder: Holder, holds: Bool, canPin: Bool, rows: () -> SidebarRows) {
        if holds {
            if heldRows == nil { heldRows = rows() }
            holders[holder] = canPin
            if canPin, !isPinDragActive { isPinDragActive = true }
        } else if holders.removeValue(forKey: holder) != nil, holders.isEmpty {
            DispatchQueue.main.async { [weak self] in
                guard let self, holders.isEmpty else { return }
                if isPinDragActive { isPinDragActive = false }
                if heldRows != nil { heldRows = nil }
            }
        }
    }

    /// Clears every holder at once: the drag dropped.
    func reset() {
        holders.removeAll()
        if isPinDragActive { isPinDragActive = false }
        if heldRows != nil { heldRows = nil }
    }

    /// True when `pasteboard` has a tab or a pane: the drags that can pin.
    static func isPinnable(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.availableType(from: [
            NSPasteboard.PasteboardType(UTType.mactermTab.identifier),
            .mactermPaneID,
        ]) != nil
    }
}
