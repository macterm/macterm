import AppKit

/// Starts a pane's shell process *before* its tab is ever viewed.
///
/// A pane's shell spawns only when its `GhosttyTerminalNSView.createSurface()`
/// succeeds, which needs the view to be in a window with a non-zero size. SwiftUI
/// only renders the active tab, so non-active tabs' views never attach to a
/// window and their shells never start until the tab is first viewed.
///
/// The incubator is a single never-shown `NSWindow` that gives those off-screen
/// panes a real window + size, so `createSurface()` succeeds and the shell runs.
/// Surface *creation* is enough to start the process — rendering stays lazy. When
/// the tab is finally viewed, SwiftUI adopts the same pane-owned scroll view; the
/// `TerminalSurface` representable removes it from the incubator first (a view
/// can't live in two superviews), and the already-created surface is reused.
@MainActor
final class SurfaceIncubator {
    static let shared = SurfaceIncubator()

    private lazy var window: NSWindow = {
        // Borderless, never ordered on-screen. A generous size so the warmed
        // surface's backing buffer is non-trivial; the real size is applied when
        // the view moves to the visible window.
        let win = SurfaceIncubatorWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1024, height: 768),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.orderOut(nil)
        return win
    }()

    private init() {}

    /// Start `pane`'s surface (and thus its shell) off-screen if it isn't running
    /// yet. Idempotent: a no-op once the surface exists. The pane's scroll view is
    /// parked in the incubator window only long enough for `createSurface()` to
    /// succeed; `TerminalSurface.makeNSView` pulls it back out when the tab is
    /// viewed. A pane with no session has no shell, so it gets no view.
    ///
    /// `size` is the pane's size in a window's pane area
    /// (`AppState.backgroundPaneSize`), so the pty opens at the size that the
    /// tab gets when a window shows it. Nil (no window settled its pane area
    /// yet) keeps the incubator's own size.
    func warm(_ pane: Pane, size: CGSize? = nil) {
        guard pane.sessionName != nil else { return }
        guard SurfaceRegistry.shared.view(of: pane)?.surface == nil else { return }
        let scroll = SurfaceRegistry.shared.ensureScrollView(of: pane)
        guard let content = window.contentView else { return }
        scroll.frame = CGRect(origin: .zero, size: size ?? content.bounds.size)
        content.addSubview(scroll)
        scroll.layoutSubtreeIfNeeded()
        // The pane connected the view's callbacks when it made the view
        // (`Pane.connectViewCallbacks`). AppState's shared `warmPane` connects
        // `onProcessExit` after every warm, so never-viewed panes close too.
        SurfaceRegistry.shared.view(of: pane)?.createSurface()
    }

    /// Put `view` in the incubator's window at `size`: the view of a pane of
    /// a tab that no window shows (`BackgroundTabLayout`). A view needs a
    /// window for a size push, and the view of a tab that a window stopped
    /// showing is in a host that SwiftUI removed. The window that shows the
    /// tab later takes the view, as it takes a warmed one.
    func place(_ view: NSView, size: CGSize) {
        guard let content = window.contentView else { return }
        if view.superview !== content {
            view.removeFromSuperview()
            content.addSubview(view)
        }
        view.autoresizingMask = []
        view.frame = CGRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
    }
}

/// Marks the incubator's window so the window-identity heuristics can tell it
/// apart from the terminal window.
///
/// It is a plain (non-panel) `NSWindow` that lives in `NSApp.windows` and is
/// never visible — which is *exactly* the shape `AppDelegate` used to use for
/// "the ordered-out terminal window". Ordering it in shows a blank black
/// 1024×768 rectangle, and adopting it as the cached terminal window breaks
/// every key-window-gated hotkey. A marker subclass (mirroring
/// `QuickTerminalPanel`) makes the exclusion a type check with no side effects
/// — asking `SurfaceIncubator.shared` would instead *create* the window from
/// inside a predicate that is asking whether it exists.
final class SurfaceIncubatorWindow: NSWindow {}
