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
/// time, they go nowhere.
///
/// Command-backtick waits too, and the text after it goes to the window that
/// it chose. AppKit changes the key window some milliseconds after it got the
/// chord, so the text waits for that change. Any other chord with Command goes nowhere: AppKit can give it to
/// the window that the event names, which is the one that opens.
///
/// Only one window opens at a time (`AppState.openNextRestoredWindow`). After
/// `finish`, a window that becomes key is the choice of the user.
@MainActor
final class RestoredWindowKeys: KeyResponder {
    private weak var opening: NSWindow?
    private weak var owner: NSWindow?
    private weak var fallback: NSWindow?
    private var events: [NSEvent] = []
    /// The kept keys that go to `target` now, in their order. New keys go to
    /// the end while some are left.
    private var givingKeys: [NSEvent] = []
    private weak var target: NSWindow?
    private var giving: Task<Void, Never>?
    /// AppKit gets Command-backtick from here, and `handle` sees it again.
    private var isCyclingWindows = false
    private static let cycleCheckInterval: Duration = .milliseconds(2)
    /// AppKit changes no key window when there is no other window.
    private static let cycleLimit: Duration = .milliseconds(500)
    /// The router that has this responder.
    weak var router: KeyRouter?
    private let keyWindow: () -> NSWindow?
    /// Gives Command-backtick to AppKit. It cycles only for the event of the
    /// real key press, not for a copy of it.
    private let cycleWindows: (NSEvent) -> Void

    init(
        keyWindow: @escaping () -> NSWindow? = { NSApp.keyWindow },
        cycleWindows: @escaping (NSEvent) -> Void = { NSApp.sendEvent($0) }
    ) {
        self.keyWindow = keyWindow
        self.cycleWindows = cycleWindows
    }

    /// `window` opens, and AppKit did not show it yet. The keys stay in the
    /// key window of this moment, so a click of the user before it counts.
    /// With no key window (an inactive app), or when the user closes it, they
    /// stay in `fallback`.
    func begin(_ window: NSWindow, fallback: NSWindow?) {
        cancel()
        // The keys that still wait for Command-backtick go with the next ones.
        giving?.cancel()
        giving = nil
        events = givingKeys
        givingKeys = []
        opening = window
        owner = keyWindow()
        self.fallback = fallback
    }

    func isOpening(_ window: NSWindow) -> Bool {
        opening === window
    }

    /// `window` is open: make the owner of the keys the key window again. Call
    /// `giveKeys` when `window` is in its place behind it. Returns true when the window keeps the keys, because no window
    /// is there to take them. A window that the user clicked in the meantime
    /// stays key.
    func finish(_ window: NSWindow) -> Bool {
        guard opening === window else { return false }
        let owner = [owner, fallback].compactMap(\.self).first { $0 !== window && $0.isVisible }
        let events = events
        cancel()
        guard let owner else { return window.isKeyWindow }
        let key = keyWindow()
        // An inactive app has no key window. AppKit then gives the keys to
        // the last window that asked, when the app becomes active.
        if key == nil || key === window { owner.makeKeyAndOrderFront(nil) }
        if key === window || key === owner {
            givingKeys = events
            target = owner
        }
        return false
    }

    /// Sends the kept keys to the owner. It is after `finish`, because
    /// Command-backtick reads the order of the windows on the screen.
    func giveKeys() {
        while !givingKeys.isEmpty {
            let event = givingKeys.removeFirst()
            guard Self.isWindowCycle(event) else {
                if router?.dispatch(event) != true { target?.sendEvent(event) }
                continue
            }
            let before = keyWindow()
            isCyclingWindows = true
            cycleWindows(event)
            isCyclingWindows = false
            giving = Task { [weak self] in
                let deadline = ContinuousClock.now + Self.cycleLimit
                while let self, keyWindow() === before, ContinuousClock.now < deadline {
                    try? await Task.sleep(for: Self.cycleCheckInterval)
                    if Task.isCancelled { return }
                }
                guard let self, !Task.isCancelled else { return }
                giving = nil
                target = keyWindow() ?? target
                giveKeys()
            }
            return
        }
    }

    /// The window never registered.
    func cancel() {
        opening = nil
        owner = nil
        fallback = nil
        events = []
    }

    func handle(_ event: NSEvent) -> KeyDisposition {
        guard !isCyclingWindows else { return .passThrough }
        let isKept = !event.modifierFlags.contains(.command) || Self.isWindowCycle(event)
        if let opening, event.window === opening || keyWindow() === opening {
            if isKept { events.append(event) }
            return .handled
        }
        guard giving != nil else { return .passThrough }
        if isKept { givingKeys.append(event) }
        return .handled
    }

    /// Command-backtick, or with Shift for the other direction.
    private static func isWindowCycle(_ event: NSEvent) -> Bool {
        event.modifierFlags.contains(.command) && ["`", "~"].contains(event.charactersIgnoringModifiers)
    }
}
