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
        win.appearance = MactermTheme.appearance
        win.orderOut(nil)
        return win
    }()

    /// The window has the light or dark look of the main windows
    /// (`MactermTheme.appearance`), also after a change of the theme or of
    /// the system's look. SwiftUI gives that look only to the windows that
    /// it shows. With the system's look, a document drew black text on a
    /// dark theme in the previews of a tab that no window showed (UI review
    /// 1122). A terminal takes its scheme from the theme, not from the
    /// window, so this changes nothing for it.
    private var themeObserver: NSObjectProtocol?

    private init() {
        themeObserver = NotificationCenter.default.addObserver(
            forName: .mactermConfigDidChange, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { SurfaceIncubator.shared.followTheme() }
        }
    }

    /// Give the window the look of the theme now. A config reload and a
    /// change of the system's look call it.
    func followTheme() {
        let appearance = MactermTheme.appearance
        if window.appearance?.name != appearance?.name { window.appearance = appearance }
    }

    /// The look of the window, for a test.
    var appearance: NSAppearance? { window.appearance }

    /// Give `pane`'s content a view off-screen if it has none yet
    /// (`PaneContent.incubate`): a terminal starts its shell, a document
    /// reads its file. Idempotent.
    ///
    /// `size` is the pane's size in a window's pane area
    /// (`AppState.backgroundPaneSize`), so the view starts at the size that
    /// the tab gets when a window shows it. Nil (no window settled its pane
    /// area yet) keeps the incubator's own size.
    func warm(_ pane: Pane, size: CGSize? = nil) {
        guard let content = window.contentView else { return }
        SurfaceRegistry.shared.preferredSurface(of: pane).content.incubate(in: content, size: size)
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
