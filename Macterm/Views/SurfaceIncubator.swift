import AppKit

/// Gives a pane a view *before* its tab is ever viewed: a terminal starts its
/// shell, and a document reads its file, so both have a picture for the
/// previews.
///
/// A pane's shell spawns only when its `GhosttyTerminalNSView.createSurface()`
/// succeeds, which needs the view to be in a window with a non-zero size. SwiftUI
/// only renders the active tab, so non-active tabs' views never attach to a
/// window and their shells never start until the tab is first viewed.
///
/// The incubator is a single never-shown `NSWindow` that gives those off-screen
/// panes a real window + size, so `createSurface()` succeeds and the shell runs.
/// Surface *creation* is enough to start the process — rendering stays lazy. When
/// the tab is finally viewed, SwiftUI adopts the same surface-owned view; the
/// representable removes it from the incubator first (a view can't live in two
/// superviews), and the already-created surface is reused.
///
/// Each content decides what it does here (`PaneContent.incubate`).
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

    /// Give `pane`'s content a view off-screen if it has none yet
    /// (`PaneContent.incubate`): a terminal starts its shell, a document
    /// reads its file. Idempotent.
    func warm(_ pane: Pane) {
        guard let content = window.contentView else { return }
        SurfaceRegistry.shared.preferredSurface(of: pane).content.incubate(in: content)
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
