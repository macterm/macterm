import AppKit

/// What a pane shows in one host: its terminal (`TerminalContent`) or its
/// Markdown document (`DocumentContent`), as `Pane.Content` says (design/019
/// §2). A `PaneSurface` owns one, made with the surface, because a pane never
/// changes from one kind to the other.
///
/// Every feature of a host goes through this interface: the incubator, the
/// previews of the tab switcher and the sidebar, the closing ghost, focus and
/// teardown. A Markdown pane then gets each of them with no rule of its own.
/// Code that needs a terminal asks the surface for `terminal`, and code that
/// needs a session unwraps `Pane.sessionName`.
@MainActor
protocol PaneContent: AnyObject {
    /// The view of the content, nil before `ensureView` and after `destroy`.
    var view: NSView? { get }

    /// Make the view if it does not exist, and return it. Return nil after
    /// `destroy`, and for a file that this Mac cannot read.
    @discardableResult
    func ensureView() -> NSView?

    /// Give the content a view in the incubator's hidden window, so that a
    /// pane of a tab that no window draws has a view and a picture. A
    /// terminal also starts its shell there. `size` is the pane's size in a
    /// window's pane area, nil for the size of `container`. Does nothing
    /// when the content has a view already.
    func incubate(in container: NSView, size: CGSize?)

    /// The view that a layout of a tab that no window shows may move and
    /// size (`BackgroundTabLayout`). Nil when a move would start something:
    /// a terminal with no surface starts its shell in a window.
    var placeableView: NSView? { get }

    /// A picture of the view for an overlay, over `background`. `previous` is
    /// the last picture of this content: when nothing was drawn since, the
    /// content can return it as it is. A picture with no image means that
    /// the view has no whole picture now, and `TabCycler.store` keeps the
    /// last one. See `PanePreviewCapture.capture`.
    func preview(reusing previous: PanePreview?, background: NSColor, longEdge: CGFloat?, fillsBackground: Bool) -> PanePreview

    /// Give the keys to the view in `window`.
    func focus(in window: NSWindow)

    /// Keep the content drawing while a preview samples it, also when no
    /// window shows it. A document draws when it is asked for a picture, so
    /// only a terminal has something to wake.
    var rendersForPreview: Bool { get set }

    /// The picture of the view is zoomed (a pinch, design/012, issue 1090).
    var isZoomed: Bool { get }

    /// Set the zoom back to 1x: the Reset Zoom command.
    func resetZoom()

    /// End the view and its callbacks. Safe to call more than once.
    func destroy()
}
