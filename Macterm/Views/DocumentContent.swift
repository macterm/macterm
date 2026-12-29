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

    /// The document can open in the editor (`MarkdownView.canEdit`). It shows
    /// the Edit pill.
    private(set) var canEdit = true

    init(pane: Pane) {
        self.pane = pane
    }

    /// The document view. Not observed.
    @ObservationIgnored
    private(set) var markdownView: MarkdownView?

    var view: NSView? { markdownView }

    /// The document view, made at the first ask. Nil after `destroy`, and
    /// for a file with no URL (`Pane.markdownURL`).
    func ensureMarkdownView() -> MarkdownView? {
        if let existing = markdownView { return existing }
        guard surface?.isDestroyed == false, let url = pane.markdownURL else { return nil }
        let view = MarkdownView(url: url)
        view.onFindBarHeight = { [weak self] in self?.findBarHeight = $0 }
        view.onCanEdit = { [weak self] in self?.canEdit = $0 }
        view.scrollerTopInset = surface?.scrollerTopInset ?? 0
        markdownView = view
        return view
    }

    @discardableResult
    func ensureView() -> NSView? {
        ensureMarkdownView()
    }

    /// Make the view in the incubator's window, so that a tab that no window
    /// shows has a picture of the document. `MarkdownHostView.adopt` takes it
    /// out when a window draws the pane. The view has `size`, the pane's size
    /// in a window's pane area, so its picture has the shape and the text
    /// size that the pane has in the window.
    func incubate(in container: NSView, size: CGSize?) {
        guard markdownView == nil, let view = ensureMarkdownView() else { return }
        view.autoresizingMask = []
        view.frame = CGRect(origin: .zero, size: size ?? container.bounds.size)
        container.addSubview(view)
        view.layoutSubtreeIfNeeded()
    }

    /// `MarkdownView.zoom`: the magnification of the document's scroll view.
    var isZoomed: Bool { markdownView?.isZoomed ?? false }

    func resetZoom() {
        markdownView?.resetZoom()
    }

    /// The document view. A move into the incubator's window starts nothing.
    var placeableView: NSView? { markdownView }

    /// A bitmap of the view at the view's size (`MarkdownView.picture`). The
    /// view draws no background, so `background` goes under it, as under a
    /// frame of a terminal.
    ///
    /// A document has no frames, so its rule for a new and whole picture is
    /// its own. A new picture comes only after a change of what the view
    /// shows (`MarkdownView.pictureStamp`). With no change, `previous` comes
    /// back as it is, so a card that stays up costs nothing. Before the first
    /// read of the file shows text or an empty state (`hasWholePicture`), the
    /// picture has no image, and `TabCycler.store` keeps the last one.
    func preview(reusing previous: PanePreview?, background: NSColor, longEdge: CGFloat?, fillsBackground: Bool) -> PanePreview {
        guard let markdownView, hasWholePicture else {
            return PanePreview(image: nil, background: background, aspectRatio: nil)
        }
        // A tab that a window stopped showing leaves the view in no window,
        // with no look of the theme and no backing scale. The incubator's
        // window gives both, at the size that the view had in the window.
        if markdownView.window == nil {
            SurfaceIncubator.shared.place(markdownView, size: markdownView.frame.size)
        }
        let stamp = markdownView.pictureStamp
        if var previous, previous.image != nil, previous.frame == stamp, previous.background == background {
            previous.videos = markdownView.previewVideos()
            return previous
        }
        guard let rep = markdownView.picture() else {
            return PanePreview(image: nil, background: background, aspectRatio: nil)
        }
        var preview = PanePreviewCapture.preview(
            of: rep, background: background, fillsBackground: fillsBackground, longEdge: longEdge, frame: stamp
        )
        preview.videos = markdownView.previewVideos()
        return preview
    }

    /// The view shows the file or an empty state, not the blank view or the
    /// spinner of a read that runs.
    var hasWholePicture: Bool {
        guard let markdownView else { return false }
        return markdownView.content != nil && !markdownView.showsSpinner
    }

    func focus(in _: NSWindow) {
        markdownView?.focus()
    }

    /// AppKit draws the view into the bitmap when a sample asks, so there is
    /// no renderer to wake. A preview that starts takes one new still of each
    /// video that plays, so its card shows where the video is (issue 1273).
    var rendersForPreview: Bool {
        get { false }
        set { if newValue { markdownView?.takeVideoStills() } }
    }

    func destroy() {
        canGoBack = false
        findBarHeight = 0
        guard let document = markdownView else { return }
        markdownView = nil
        document.onFindBarHeight = { _ in }
        document.onCanEdit = { _ in }
        document.onNavigate = {}
        document.onFocus = {}
        document.openInEditor = { _ in }
        document.contextMenu = nil
        DispatchQueue.main.async { document.removeFromSuperview() }
    }
}
