import AppKit

/// Keeps the keys in the window of the user while the launch opens the other
/// saved windows behind it (issue 1493).
///
/// SwiftUI makes each window that it opens the key window, and no scene
/// option turns that off. So text that the user typed at the launch went to
/// the shell of another project. A window that opens here gives the keys back
/// a turn after it registered, when SwiftUI is done with it.
///
/// AppKit gives the keys of about 0.3 s to a window that opens. They wait
/// here and go to the owner of the keys, because a command that loses some of
/// its letters can do harm. When the user clicked another window in that
/// time, they go nowhere. A chord with Command always goes nowhere.
///
/// Only one window opens at a time (`AppState.openNextRestoredWindow`). After
/// `finish`, a window that becomes key is the choice of the user.
@MainActor
final class RestoredWindowKeys: KeyResponder {
    private weak var opening: NSWindow?
    private weak var owner: NSWindow?
    private var events: [NSEvent] = []
    /// The router that has this responder.
    weak var router: KeyRouter?
    private let keyWindow: () -> NSWindow?

    init(keyWindow: @escaping () -> NSWindow? = { NSApp.keyWindow }) {
        self.keyWindow = keyWindow
    }

    /// `window` opens, and AppKit did not show it yet. The keys stay in the
    /// key window of this moment, so a click of the user before it counts.
    /// With no key window (an inactive app), they stay in `fallback`.
    func begin(_ window: NSWindow, fallback: NSWindow?) {
        cancel()
        opening = window
        owner = [keyWindow(), fallback].compactMap(\.self).first { $0 !== window && $0.isVisible }
    }

    func isOpening(_ window: NSWindow) -> Bool {
        opening === window
    }

    /// `window` is open: give the keys back, and put the window behind their
    /// owner. Returns true when the window keeps the keys, because the owner
    /// is gone. A window that the user clicked in the meantime stays key.
    func finish(_ window: NSWindow) -> Bool {
        guard opening === window else { return false }
        let owner = owner
        let events = events
        cancel()
        guard let owner, owner.isVisible else { return window.isKeyWindow }
        let key = keyWindow()
        // An inactive app has no key window. AppKit then gives the keys to
        // the last window that asked, when the app becomes active.
        if key == nil || key === window { owner.makeKeyAndOrderFront(nil) }
        if key === window {
            for event in events where router?.dispatch(event) != true {
                owner.sendEvent(event)
            }
        }
        return false
    }

    /// The window never registered.
    func cancel() {
        opening = nil
        owner = nil
        events = []
    }

    func handle(_ event: NSEvent) -> KeyDisposition {
        guard let opening, event.window === opening || keyWindow() === opening else { return .passThrough }
        if !event.modifierFlags.contains(.command) { events.append(event) }
        return .handled
    }
}
