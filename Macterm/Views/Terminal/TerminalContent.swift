import AppKit

/// The terminal of one host's view of a pane: the libghostty view, its scroll
/// view and the UI state that belongs to that view alone (search, copy mode,
/// read-only, the hover link). The `PaneContent` of a pane with a session.
///
/// It owns the view, not a cache or SwiftUI: the ghostty surface is welded to
/// its `NSView` and `CAMetalLayer`, and it must live across every SwiftUI
/// change (tab switches, split reshapes, window hide and show) until the pane
/// closes for good (`SurfaceRegistry.destroySurfaces`).
@MainActor @Observable
final class TerminalContent: PaneContent {
    @ObservationIgnored
    private unowned let pane: Pane
    /// The surface that owns this content. Set once, by the surface.
    @ObservationIgnored
    weak var surface: PaneSurface?

    let searchState = TerminalSearchState()
    /// What the copy-mode pill says (`CopyModeKeymap.label(for:)`), nil
    /// while the mode is off. The view's `CopyModeController` owns the mode
    /// and reports it here. Live UI state only — never persisted.
    var copyModeLabel: String?
    /// The surface is read-only (ghostty's `toggle_readonly`): libghostty sends
    /// no input to the pty. Drives the Read-Only pill. A new surface starts
    /// writable, so `destroy` clears it. Live UI state only.
    var isReadOnly = false
    /// The OSC 8 link URL under the mouse, for the hover banner
    /// (`GHOSTTY_ACTION_MOUSE_OVER_LINK`). Live UI state only.
    var hoverURL: String?
    /// Bumped when the scroll view finds itself orphaned with no living
    /// container to heal into (#227 — SwiftUI can deallocate a transient
    /// container outright, killing the weak re-attach pointer).
    /// `TerminalPane` reads this, so a bump re-renders the pane's subtree and
    /// `TerminalSurface.updateNSView` re-attaches on a container SwiftUI
    /// guarantees is alive.
    var reattachTick = 0

    init(pane: Pane) {
        self.pane = pane
    }

    /// A destroyed surface never gets a view again (`PaneSurface.isDestroyed`).
    private var isDestroyed: Bool { surface?.isDestroyed ?? true }

    func requestReattach() {
        reattachTick &+= 1
    }

    /// The live terminal view. Made the first time it is asked for,
    /// destroyed with the pane or when its window goes. Not observed.
    @ObservationIgnored
    private(set) var nsView: GhosttyTerminalNSView?

    /// The `NSScrollView` that hosts the view and draws the native overlay
    /// scrollbar. Owned here for the reason that `nsView` is: it must survive
    /// tab switches and split reshapes, and it sidesteps Ghostty's #9444 bug
    /// where the scroll wrapper is not persisted. Not observed.
    @ObservationIgnored
    private(set) var scrollView: SurfaceScrollView?

    var view: NSView? { nsView }

    func ensureNSView() -> GhosttyTerminalNSView {
        if let existing = nsView { return existing }
        let view = SurfaceRegistry.shared.makeView(for: pane)
        view.owningPane = pane
        view.owningSurface = surface
        nsView = view
        connectUICallbacks(view)
        pane.connectViewCallbacks(view)
        // The quick terminal's and the widgets' panes are in projects that
        // no window selects: the pane entities do not name them.
        let addressable = NotificationHandler.shared.appState?.model.project(pane.projectID)?.isSelectable ?? true
        MactermPaneEntity.annotate(view, for: pane, addressable: addressable)
        return view
    }

    func ensureScrollView() -> SurfaceScrollView {
        if let existing = scrollView { return existing }
        let scroll = SurfaceScrollView(surfaceView: ensureNSView())
        scroll.scrollerInsets.top = surface?.scrollerTopInset ?? 0
        scrollView = scroll
        return scroll
    }

    @discardableResult
    func ensureView() -> NSView? {
        isDestroyed ? nil : ensureNSView()
    }

    /// Start the shell off-screen: the view needs a window with a size for
    /// `createSurface()` to succeed. `TerminalSurface.makeNSView` takes the
    /// scroll view back out when a window draws the pane.
    func incubate(in container: NSView, size: CGSize?) {
        guard !isDestroyed, nsView?.surface == nil else { return }
        let scroll = ensureScrollView()
        scroll.frame = CGRect(origin: .zero, size: size ?? container.bounds.size)
        container.addSubview(scroll)
        scroll.layoutSubtreeIfNeeded()
        // The pane connected the view's callbacks when it made the view
        // (`Pane.connectViewCallbacks`). AppState's shared `warmPane` connects
        // `onProcessExit` after every warm, so never-viewed panes close too.
        nsView?.createSurface()
    }

    /// The scroll view, once the surface exists. A move of a view with no
    /// surface into a window would start the shell.
    var placeableView: NSView? {
        nsView?.surface == nil ? nil : scrollView
    }

    func preview(reusing previous: PanePreview?, background: NSColor, longEdge: CGFloat?, fillsBackground: Bool) -> PanePreview {
        guard let nsView else { return PanePreview(image: nil, background: background, aspectRatio: nil) }
        return PanePreviewCapture.frame(
            of: nsView, reusing: previous, background: background, longEdge: longEdge, fillsBackground: fillsBackground
        )
    }

    func focus(in window: NSWindow) {
        guard let nsView else { return }
        window.makeFirstResponder(nsView)
        nsView.notifySurfaceFocused()
    }

    /// `GhosttyTerminalNSView.rendersForPreview`: an off-screen renderer is
    /// parked and holds no frame, so a preview wakes it.
    var rendersForPreview: Bool {
        get { nsView?.rendersForPreview ?? false }
        set { nsView?.rendersForPreview = newValue }
    }

    /// `PaneZoomController`: libghostty draws the zoom.
    var isZoomed: Bool { nsView?.pictureZoom.isZoomed ?? false }

    func resetZoom() {
        nsView?.pictureZoom.reset()
    }

    /// The callbacks that belong to this view alone: search, copy mode, the
    /// hover link and read-only. Every surface of a pane gets them.
    private func connectUICallbacks(_ view: GhosttyTerminalNSView) {
        view.onLead = { [weak self] leader in self?.surface?.receiveLead(leader) }
        view.copyMode.onLabelChange = { [weak self] label in self?.copyModeLabel = label }
        view.onSearchStart = { [weak self, weak view] needle in
            guard let self else { return }
            // Cmd+F toggles: if the search bar is already open, a second
            // start_search closes it (and returns focus to the terminal),
            // mirroring the close button rather than re-opening.
            if searchState.isVisible {
                guard let view else { return }
                view.endSearch()
                // Closing the search bar is a reshape — route focus through
                // FocusRestoration, not a bare makeFirstResponder (see onClose).
                FocusRestoration.restoreFocus(to: pane.id, finder: { [weak pane] in pane }, in: view.window)
                return
            }
            if let needle, !needle.isEmpty { searchState.needle = needle }
            searchState.isVisible = true
            searchState.startPublishing { [weak view] q in
                view?.sendSearchQuery(q)
            }
            if !searchState.needle.isEmpty { searchState.pushNeedle() }
        }
        view.onSearchEnd = { [weak self] in
            guard let self else { return }
            searchState.stopPublishing()
            searchState.isVisible = false
            searchState.needle = ""
            searchState.total = nil
            searchState.selected = nil
            scrollView?.clearSearchTicks()
        }
        view.onSearchTotal = { [weak self] total in
            guard let self else { return }
            searchState.total = total
            if total == nil {
                scrollView?.clearSearchTicks()
            } else {
                scrollView?.refreshSearchTicks()
            }
        }
        view.onSearchSelected = { [weak self] sel in
            guard let self else { return }
            searchState.selected = sel
            // The end of a search clears the count, and then the selection.
            if searchState.total != nil { scrollView?.refreshSearchTicks() }
        }
        view.onLinkHover = { [weak self] url in
            self?.hoverURL = url
        }
        view.onReadOnlyChange = { [weak self] isReadOnly in
            self?.isReadOnly = isReadOnly
        }
    }

    /// Tear down the ghostty surface and null out the callbacks.
    func destroy() {
        isReadOnly = false
        guard let view = nsView else { return }
        // Null callbacks before destroy so any in-flight ghostty events
        // triggered by destroySurface() itself can't re-enter.
        view.onProcessExit = nil
        view.onTitleChange = nil
        view.onSearchStart = nil
        view.onSearchEnd = nil
        view.onSearchTotal = nil
        view.onSearchSelected = nil
        view.onFocus = nil
        view.onInteraction = nil
        view.onModifierKeys = nil
        view.onSplitRequest = nil
        view.onOpenLink = nil
        view.onDesktopNotification = nil
        view.onCommandFinished = nil
        view.onTerminalRender = nil
        view.onBackgroundColorChange = nil
        view.onAdaptiveBackgroundChange = nil
        view.onProgramBackgroundChange = nil
        view.onOutputActivity = nil
        view.onScrollbarUpdate = nil
        view.onLinkHover = nil
        view.onReadOnlyChange = nil
        view.onLead = nil
        view.onMouseShapeChange = nil
        view.onPromptTitle = nil
        view.onSetTabTitle = nil
        view.titleProvider = nil
        // Release any secure-input scope this view holds (a pane closed
        // mid-password-prompt must not leave the OS state stuck on).
        view.passwordInput = false
        view.detectedPasswordInput = false
        // Drop any prompt, pending save or bubble this view anchors — a
        // captured password must not outlive its pane.
        PasswordPromptMonitor.shared.forget(view)
        view.destroySurface()
        let scroll = scrollView
        // Disarm the orphan-healing re-attach BEFORE the removal below —
        // otherwise a destroyed pane would climb back into its old container.
        scroll?.reattachHost = nil
        scroll?.onOrphaned = nil
        scrollView = nil
        nsView = nil
        // Keep the NSView (and its scroll-view host) alive for a runloop tick so
        // any in-flight ghostty callback (which holds an unretained pointer to
        // the view) can drain before the view is deallocated. Without this,
        // SwiftUI can remove the view from its superview the same turn we
        // destroy the surface, deallocating the NSView before ghostty has
        // finished unwinding.
        DispatchQueue.main.async {
            _ = view
            // Detach the scroll view from whatever still hosts it — notably the
            // SurfaceIncubator's hidden window, which never removes warmed
            // views itself — so the dead view pair can actually deallocate.
            scroll?.removeFromSuperview()
        }
    }
}
