import AppKit
import Foundation

/// Centralizes focus-restoration timing. Several code paths need to hand first
/// responder to a terminal NSView *after* some AppKit/SwiftUI state has settled
/// (command palette close, pane close + tree reshape, quick terminal show, tab
/// switch). The common failure mode is calling `makeFirstResponder` before the
/// NSView has been attached to a window or the new pane's NSView has been
/// materialized by SwiftUI. This helper retries on the run loop until the view
/// is in a window, with a bounded attempt cap so we never spin forever.
@MainActor
enum FocusRestoration {
    /// Max retries (each at `retryInterval`) before giving up. 40 * 50ms = 2s —
    /// long enough for any SwiftUI/AppKit churn we've observed.
    private static let maxAttempts = 40
    private static let retryInterval: TimeInterval = 0.05

    /// Set while a sidebar row's inline rename field is open (see
    /// `SidebarPresentationState.beginRename`).
    ///
    /// Restoration is a *retry loop*, so it can land long after the call that
    /// started it. Double-clicking an inactive tab's title both switches tabs
    /// and opens the rename field in one gesture: the newly activated pane
    /// transitions to focused, `TerminalSurface.updateNSView` asks for
    /// restoration, and — when that pane's view isn't in the window yet (a
    /// project that no window showed yet, a pinned tab rebuilt from its declaration) — the
    /// retry resolves several ticks later and takes first responder back off
    /// the caret. The field stays on screen while the keystrokes go to the
    /// shell. Return and Escape call `restoreFocusToActivePane()`, so the
    /// terminal gets focus the moment editing ends. A rename that ends because
    /// the focus went to another place does not.
    static var isEditingInlineName = false

    /// For each window, the pane of the tab that the user selected in its
    /// sidebar (Ethan in issue 0820). The pane shows, and its render does
    /// not take the keys from the sidebar: the arrows, Return and Cmd-Delete
    /// still act on the rows. The hold ends when a terminal of the window
    /// takes the keys (a click on a pane, a new pane, an explicit restore).
    private static let sidebarHolds = NSMapTable<NSWindow, NSUUID>.weakToStrongObjects()

    /// Keeps the keys of `window` in its sidebar while `paneID` shows.
    static func keepSidebarKeys(over paneID: UUID, in window: NSWindow) {
        sidebarHolds.setObject(paneID as NSUUID, forKey: window)
    }

    /// A terminal of `window` has the keys: the sidebar holds nothing.
    static func terminalTookKeys(in window: NSWindow) {
        sidebarHolds.removeObject(forKey: window)
    }

    /// True while the sidebar of `window` keeps the keys over `paneID`.
    static func sidebarKeepsKeys(over paneID: UUID, in window: NSWindow) -> Bool {
        sidebarHolds.object(forKey: window) as UUID? == paneID
    }

    /// For each window, the sidebar whose rename can hold the keys.
    private static let renameHolds = NSMapTable<NSWindow, SidebarPresentationState>.weakToWeakObjects()

    /// While `sidebar` waits for the field of a rename, no pane of `window`
    /// takes the keys, also not for a restore that started before it (issue
    /// 1472, `SidebarPresentationState.holdsKeysForRename`).
    static func keepKeysForRename(of sidebar: SidebarPresentationState, in window: NSWindow) {
        renameHolds.setObject(sidebar, forKey: window)
    }

    /// For each window, its state, to ask if its palette is open.
    private static let paletteHolds = NSMapTable<NSWindow, WindowState>.weakToWeakObjects()

    /// While the palette of `state` is open, no pane of `window` takes the
    /// keys: a restore of a new split can land after the user opened the
    /// palette on it, and what the user types then would run in the shell.
    static func keepKeysForPalette(of state: WindowState, in window: NSWindow) {
        paletteHolds.setObject(state, forKey: window)
    }

    /// Restore first responder to the pane's NSView inside `window`. If the
    /// view isn't in `window` yet (tree reshape, split tear-down), retry on the
    /// main run loop until it is or we hit the attempt cap. Safe to call from
    /// any pane-close / tab-switch / palette-dismiss path.
    static func restoreFocus(to paneID: UUID, finder: @escaping () -> Pane?, in window: NSWindow?) {
        // A nil window here is "no target", not "not yet": these callers name
        // the window themselves (`NSApp.keyWindow`, a pane tree's window), and
        // retrying would hand focus to whatever window turned up later.
        guard let window else { return }
        restoreFocus(to: paneID, finder: finder, window: { window }, attempt: 0)
    }

    /// Convenience: look up the pane via a SplitNode tree.
    static func restoreFocus(to paneID: UUID, in tree: SplitNode, window: NSWindow?) {
        restoreFocus(to: paneID, finder: { tree.findPane(id: paneID) }, in: window)
    }

    /// Restore first responder to the pane's own NSView, in whichever window it
    /// lands in — for the representable that just built it, which cannot name
    /// that window yet.
    ///
    /// `makeNSView` runs before SwiftUI has added the host to the window, so
    /// the view's `window` is often still nil a tick later; passing it made the
    /// whole restore a no-op. With two windows on one tab that is a keyboard
    /// dead end rather than a blink: a window standing aside renders no panes
    /// at all, so AppKit resets its first responder to the window, and the
    /// re-render that follows it becoming key is the ONLY thing that hands
    /// focus back — miss it and the window is on screen, frontmost, and typing
    /// nowhere until the user clicks a pane. A pane's view lives in one
    /// hierarchy, so "whichever window it lands in" is exactly the caller's.
    ///
    /// The render of a pane that the user selected in the sidebar does not
    /// take the keys (`keepSidebarKeys`).
    ///
    /// `stillWanted` is false when the focus went to another place after the
    /// call (a key, a click, the CLI): the newest choice wins (issue 1570).
    static func restoreFocusWhenAttached(_ surface: PaneSurface, stillWanted: @escaping () -> Bool = { true }) {
        restoreFocus(
            viewIn: { _ in stillWanted() ? surface : nil },
            window: { surface.contentView?.window },
            yieldsToSidebar: true,
            attempt: 0
        )
    }

    private static func restoreFocus(
        to paneID: UUID,
        finder: @escaping () -> Pane?,
        window resolve: @escaping () -> NSWindow?,
        attempt: Int
    ) {
        // A pane has one view in each window that draws it: the one that is in
        // the target window is the one to focus.
        restoreFocus(
            viewIn: { window in
                finder().map { SurfaceRegistry.shared.surfaces(of: $0) }?
                    .first(where: { $0.contentView?.window === window })
            },
            window: resolve,
            yieldsToSidebar: false,
            attempt: attempt
        )
    }

    private static func restoreFocus(
        viewIn find: @escaping (NSWindow) -> PaneSurface?,
        window resolve: @escaping () -> NSWindow?,
        yieldsToSidebar: Bool,
        attempt: Int
    ) {
        let window = resolve()
        // Paired conditions on purpose: the flag alone would wedge terminal
        // focus app-wide if a rename ever ended without clearing it (its row
        // closing mid-edit, say), and the field-editor check alone would break
        // the search bar, which restores focus *out* of its own text field.
        if isEditingInlineName, (window?.firstResponder as? NSTextView)?.isFieldEditor == true {
            return
        }
        if let window, let surface = find(window), surface.contentView?.window === window {
            if yieldsToSidebar, sidebarKeepsKeys(over: surface.pane.id, in: window) { return }
            if renameHolds.object(forKey: window)?.holdsKeysForRename == true { return }
            if paletteHolds.object(forKey: window)?.isCommandPaletteVisible == true { return }
            surface.content.focus(in: window)
            return
        }
        guard attempt < maxAttempts else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + retryInterval) {
            restoreFocus(viewIn: find, window: resolve, yieldsToSidebar: yieldsToSidebar, attempt: attempt + 1)
        }
    }
}
