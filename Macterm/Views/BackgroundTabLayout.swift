import AppKit

/// Gives the panes of a tab that no window shows their size in a window's
/// pane area (Ethan, UI review of issue 1103, option B). A view draws its
/// picture, and its surface sets its pty, at the size of the view. The rules
/// are in `Macterm/Views/AGENTS.md`, "The sidebar tab preview".
@MainActor
enum BackgroundTabLayout {
    /// The size of each pane of `tab` in a pane area of `size`: the leaves of
    /// `SplitLayout`, with the hairlines between them. A zoomed pane fills the
    /// whole area, as in the window.
    static func paneSizes(of tab: TerminalTab, in size: CGSize) -> [UUID: CGSize] {
        guard size.width > 0, size.height > 0 else { return [:] }
        let bounds = CGRect(origin: .zero, size: size)
        var sizes: [UUID: CGSize] = [:]
        for leaf in SplitLayout.resolve(tab.splitRoot, in: bounds).leaves {
            sizes[leaf.pane.id] = leaf.rect.size
        }
        if let zoomed = tab.zoomedPaneID, sizes[zoomed] != nil {
            sizes[zoomed] = size
        }
        return sizes
    }

    /// Lay out each pane of `tab` at its size in a pane area of `size`, and
    /// return the panes whose view got a new size. The caller makes sure
    /// that no window shows `tab`.
    @discardableResult
    static func layOut(_ tab: TerminalTab, in size: CGSize) -> [Pane] {
        let sizes = paneSizes(of: tab, in: size)
        var resized: [Pane] = []
        for pane in tab.splitRoot.allPanes() {
            guard let paneSize = sizes[pane.id] else { continue }
            for surface in SurfaceRegistry.shared.existingSurfaces(of: pane) {
                guard let view = movableView(of: surface), view.frame.size != paneSize else { continue }
                SurfaceIncubator.shared.place(view, size: paneSize)
                if !resized.contains(where: { $0 === pane }) { resized.append(pane) }
            }
        }
        return resized
    }

    /// The view of `surface` that a layout may move: its terminal's scroll
    /// view once the surface exists, or its document view. Nil for a view
    /// that a window draws, and for a terminal with no surface, which a move
    /// into a window would start.
    private static func movableView(of surface: PaneSurface) -> NSView? {
        let view: NSView
        if let terminal = surface.nsView {
            guard terminal.surface != nil, let scroll = surface.scrollView else { return nil }
            view = scroll
        } else if let document = surface.markdownView {
            view = document
        } else {
            return nil
        }
        guard view.window == nil || view.window is SurfaceIncubatorWindow else { return nil }
        return view
    }
}
