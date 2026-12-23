import AppKit

/// The Markdown document of one host's view of a pane (design/019 §2): the
/// `PaneContent` of a pane that shows a file.
///
/// It owns the `MarkdownView` for the reason that `TerminalContent` owns a
/// terminal view: a tab switch or a new split must not lose the scroll place,
/// the find bar and the history. Each host has its own, so two windows on one
/// tab scroll and find apart.
@MainActor @Observable
final class DocumentContent: PaneContent {
    @ObservationIgnored
    private unowned let pane: Pane
    /// The surface that owns this content. Set once, by the surface.
    @ObservationIgnored
    weak var surface: PaneSurface?

    /// Back can go to an earlier file in this host's view. It shows the
    /// Back pill. The view keeps the history, so `MarkdownPane` copies this
    /// after each change of the file.
    var canGoBack = false

    /// The height of the find bar of this host's document, 0 with none. The
    /// pills of the pane are below it.
    private(set) var findBarHeight: CGFloat = 0

    init(pane: Pane) {
        self.pane = pane
    }

    /// The document view. Not observed.
    @ObservationIgnored
    private(set) var markdownView: MarkdownView?

    var view: NSView? { markdownView }

    /// The document view, made at the first ask. Nil after `destroy`, and
    /// for a file that this Mac cannot read: a file of a remote host (issue
    /// 1011 adds it).
    func ensureMarkdownView() -> MarkdownView? {
        if let existing = markdownView { return existing }
        guard surface?.isDestroyed == false, let url = pane.localMarkdownURL else { return nil }
        let view = MarkdownView(url: url)
        view.onFindBarHeight = { [weak self] in self?.findBarHeight = $0 }
        markdownView = view
        return view
    }

    @discardableResult
    func ensureView() -> NSView? {
        ensureMarkdownView()
    }

    /// Make the view in the incubator's window, so that a tab that no window
    /// shows has a picture of the document. `MarkdownHostView.adopt` takes it
    /// out when a window draws the pane.
    func incubate(in container: NSView) {
        guard markdownView == nil, let view = ensureMarkdownView() else { return }
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
        view.layoutSubtreeIfNeeded()
    }

    /// A bitmap of the view, drawn now. The view draws no background, so
    /// `background` goes under it, as under a frame of a terminal. Each ask
    /// draws again: the view has no frame identity, as an IOSurface is for a
    /// terminal. A scroll, a find match, a GIF or a video changes the picture
    /// with no change that the content sees, so a kept picture could be
    /// wrong.
    func preview(reusing _: PanePreview?, background: NSColor, longEdge: CGFloat?, fillsBackground: Bool) -> PanePreview {
        guard let markdownView else { return PanePreview(image: nil, background: background, aspectRatio: nil) }
        return PanePreviewCapture.snapshot(
            of: markdownView, background: background, fillsBackground: fillsBackground, longEdge: longEdge
        )
    }

    func focus(in _: NSWindow) {
        markdownView?.focus()
    }

    /// AppKit draws the view into the bitmap at each ask, so there is no
    /// renderer to wake.
    var rendersForPreview: Bool {
        get { false }
        set { _ = newValue }
    }

    func destroy() {
        canGoBack = false
        findBarHeight = 0
        guard let document = markdownView else { return }
        markdownView = nil
        document.onFindBarHeight = { _ in }
        document.onNavigate = {}
        document.onFocus = {}
        document.openInEditor = { _ in }
        document.contextMenu = nil
        DispatchQueue.main.async { document.removeFromSuperview() }
    }
}
