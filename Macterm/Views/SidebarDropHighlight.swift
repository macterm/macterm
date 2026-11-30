import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The system drop highlight on the row of a project header while a drop on
/// the header goes into that project. It is the highlight that
/// AppKit draws round the target row of a drop on an item, in the Finder
/// sidebar and in Mail: `NSTableRowView.isTargetForDropOperation`.
///
/// The outline view cannot draw it by itself here: a header has its own drop
/// view, which takes the drag from the outline view. So this view is a
/// `.background` of the header. It finds the row view that holds it and sets
/// the property while `isOn`. The property is public AppKit. If SwiftUI
/// stops putting rows in an `NSTableRowView`, no highlight shows, and the
/// drop works as before. The highlight has no animation.
///
/// A drop between rows shows the gap (`SidebarDragFeedback`), not this.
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

        /// The row view that has the highlight from this view. The property
        /// is cleared only on it: the outline view sets the property too.
        private weak var highlighted: NSTableRowView?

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
                highlighted.isTargetForDropOperation = false
                self.highlighted = nil
            }
            guard let target else { return }
            target.isTargetForDropOperation = true
            highlighted = target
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
}
