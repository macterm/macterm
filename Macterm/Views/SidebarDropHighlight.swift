import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The drop highlight on the row of a project header while a drop goes into
/// that project: on the header, or at a slot among its rows. It is the
/// emphasized selection of the row: the inset rounded pill in the accent
/// color, of the same size and shape as a selected row, because the row view
/// draws it.
///
/// Not `NSTableRowView.isTargetForDropOperation`: in a SwiftUI sidebar, the
/// row view then also draws a bar across the full width of the row. The
/// feedback style of the outline view does not change this. A unit test
/// measures the two.
///
/// The outline view cannot draw a drop on a header by itself here: a header
/// has its own drop view, which takes the drag from the outline view. So
/// this view is a `.background` of the header. It finds the row view that
/// holds it and sets `isSelected` and `isEmphasized` while `isOn`. Then it
/// gives the row the selection of the outline view again. The outline's own
/// selection does not change. If SwiftUI stops putting rows in an
/// `NSTableRowView`, no highlight shows, and the drop works as before. The
/// highlight has no animation.
///
/// A drop between rows also shows the insertion line.
struct SidebarRowDropHighlight: NSViewRepresentable {
    let isOn: Bool

    func makeNSView(context _: Context) -> ProbeView {
        ProbeView()
    }

    func updateNSView(_ view: ProbeView, context _: Context) {
        view.isOn = isOn
    }

    static func dismantleNSView(_ view: ProbeView, coordinator _: ()) {
        view.isOn = false
    }

    final class ProbeView: NSView {
        var isOn = false {
            didSet { if isOn != oldValue { apply() } }
        }

        /// The row view that has the highlight from this view.
        private weak var highlighted: NSTableRowView?
        /// The emphasis of `highlighted` before the highlight.
        private var wasEmphasized = false

        override func hitTest(_: NSPoint) -> NSView? {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        /// The row view that holds this view, or nil.
        var rowView: NSTableRowView? {
            sequence(first: superview, next: { $0?.superview }).lazy.compactMap { $0 as? NSTableRowView }.first
        }

        private func apply() {
            let target = isOn && window != nil ? rowView : nil
            if let highlighted, highlighted !== target {
                restore(highlighted)
                self.highlighted = nil
            }
            guard let target else { return }
            if highlighted !== target {
                wasEmphasized = target.isEmphasized
                highlighted = target
            }
            target.isSelected = true
            target.isEmphasized = true
        }

        /// Gives `row` the selection of its outline view again.
        private func restore(_ row: NSTableRowView) {
            let table = sequence(first: row.superview, next: { $0?.superview }).lazy.compactMap { $0 as? NSTableView }.first
            let index = table?.row(for: row) ?? -1
            row.isSelected = index >= 0 && table?.isRowSelected(index) == true
            row.isEmphasized = wasEmphasized
        }
    }
}

/// Whether a drop on the header of a project goes into it, for the drag on
/// `pasteboard`. A tab and a pane always do. A project does when the tree
/// accepts the move (`SidebarTree.accepts`). Anything else does not.
///
/// For a project drag it reads `dragged`, the project whose drag began
/// (`MovableProject.lastDragged`), and not the pasteboard data: SwiftUI
/// writes that data late, and a read of it can wait.
@MainActor
enum SidebarDropTarget {
    static func highlights(
        _ pasteboard: NSPasteboard,
        onto target: Project,
        in store: ProjectStore,
        dragged: UUID? = MovableProject.lastDragged
    ) -> Bool {
        let tab = NSPasteboard.PasteboardType(UTType.mactermTab.identifier)
        let project = NSPasteboard.PasteboardType(UTType.mactermProject.identifier)
        guard let types = pasteboard.types else { return false }
        if types.contains(tab) || types.contains(.mactermPaneID) { return true }
        guard types.contains(project), let dragged else { return false }
        return SidebarTree.accepts(dragged, onto: target, in: store)
    }

    /// Whether a drop of the drag on `pasteboard` on the header of `target`
    /// is refused: a project drag that the tree does not accept
    /// (`SidebarTree.accepts`). A closed project that refuses the drop does
    /// not open under the drag. Any other drag is not refused here.
    static func refuses(
        _ pasteboard: NSPasteboard,
        onto target: Project,
        in store: ProjectStore,
        dragged: UUID? = MovableProject.lastDragged
    ) -> Bool {
        let project = NSPasteboard.PasteboardType(UTType.mactermProject.identifier)
        guard pasteboard.types?.contains(project) == true, let dragged else { return false }
        return !SidebarTree.accepts(dragged, onto: target, in: store)
    }
}
