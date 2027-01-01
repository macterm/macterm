import AppKit

/// Gives each key to the window that it is for: during a launch, and after
/// Command-backtick at all times.
///
/// It keeps the keys in the window of the user while the launch opens the other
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
/// A chord with Command waits too, so that Command-W and Command-Q act on the
/// window that the user sees in front. It names the owner when it goes on:
/// AppKit can give a chord to the window that its event names, which is the
/// one that opened. The text after a chord is dropped until the focus moved,
/// because the chord can change the pane (Command-T, Command-P) some frames
/// later, and the text must not run in the old one. The next chord waits for
/// that too, because Command-V can paste a command. Only the text after
/// Command-backtick goes on, to the window that it chose. AppKit can change
/// the key window a second after it got the chord, because the app is busy,
/// and the pane of that window takes the focus later still. The text waits
/// for both. When the chord moves nothing, the text goes to the key window.
///
/// The rule for Command-backtick applies at all times, not only at a launch
/// (issue 1547). In an idle app, AppKit changes the key window about 0.1 s
/// after the chord. A Command-W in that time closed the tab of the window that
/// the user left. Only the keys of that time wait. The text after a chord that
/// waited goes on when the focus moved, or after the time that the user took
/// between the two, so that it does not overtake the new pane of Command-T. After a launch, text is
/// dropped only when the user went to another app in that time.
///
/// The pane of a window of the launch takes the focus some tenths of a second
/// after the window shows. Until then, each key waits for the pane, also in
/// the launch window and before a window is there (issue 1536). A key that no
/// pane takes is dropped. It never goes to another control of the window: Tab
/// moved the keys to the sidebar, where text selected another project and
/// Return renamed it. Only a click of the user ends this. A window that shows
/// no pane (a project screen) takes its keys after a second, because its
/// project can come a moment after it.
///
/// Only one window opens at a time (`AppState.openNextRestoredWindow`). After
/// `finish`, a window that becomes key is the choice of the user.
@MainActor
final class RestoredWindowKeys: KeyResponder {
    private weak var opening: NSWindow?
    /// The last window that opened. A key that AppKit queued before `finish`
    /// can still name it.
    private weak var opened: NSWindow?
    private weak var owner: NSWindow?
    private weak var fallback: NSWindow?
    private var events: [NSEvent] = []
    /// The kept keys that go to `target` now, in their order. New keys go to
    /// the end while some are left.
    private var givingKeys: [NSEvent] = []
    private weak var target: NSWindow?
    private var giving: Task<Void, Never>?
    /// Some of `givingKeys` are from the launch.
    private var givesLaunchKeys = false
    /// The app gets a kept key from here, and `handle` sees it again.
    private var isSending = false
    /// The focus did not move yet after a chord. The text is for no view.
    private var dropsText = false
    private static let checkInterval: Duration = .milliseconds(2)
    /// The windows of the launch, until their pane had the keys for
    /// `settleTime`. SwiftUI can move the view of a pane that has the keys, and
    /// AppKit then takes them.
    private let withoutPane = NSMapTable<NSWindow, PaneWait>.weakToStrongObjects()
    private final class PaneWait {
        var tookKeysAt: ContinuousClock.Instant?
        /// The window showed no pane from then on.
        var noPaneSince: ContinuousClock.Instant?
    }

    private static let settleTime: Duration = .seconds(1)
    /// The app started, and its first window did not come yet.
    private var awaitsLaunchWindow = false
    private weak var launchWindow: NSWindow?
    private var clicks: Any?
    /// The key window that got Command-backtick, until AppKit changes it. After
    /// some quick chords, each window on the way to the last one. The text
    /// after the chord is not for this window.
    private weak var cycledFrom: NSWindow?
    private var cycledAt: ContinuousClock.Instant?
    /// After some quick chords: the moves that did not come yet, and whether
    /// one came.
    private var movesLeft = 0
    private var movedSinceCycle = false
    /// When the last window that opened gave the keys back.
    private var finishedAt: ContinuousClock.Instant?
    /// When a window last got the keys.
    private var keyedAt: ContinuousClock.Instant?
    /// AppKit ignores Command-backtick for about 0.1 s after a window got the
    /// keys, also the real key press. The chord waits for this time, also
    /// after an earlier Command-backtick.
    static let cycleDelay: Duration = .milliseconds(150)
    /// The longest delay that we measured is 1 s. After this time, the chord
    /// moved nothing, and the text goes to the key window.
    static let cycleLimit: Duration = .milliseconds(1500)
    /// The longest time between the moves of some quick chords.
    static let nextMoveLimit: Duration = .milliseconds(250)
    /// A chord that moves no focus (Command-C) drops the text for this time.
    private static let focusLimit: Duration = .milliseconds(500)
    /// Text that no pane takes in this time goes nowhere, and the chords after
    /// it too (`dropKeys`).
    static let paneLimit: Duration = .seconds(2)
    /// The same limit while the window waits for the server's model.
    private static let launchLimit: Duration = .seconds(10)
    /// The router that has this responder.
    weak var router: KeyRouter?
    private let keyWindow: () -> NSWindow?
    /// Gives a chord to the app, through the monitors, the other responders
    /// and the menus.
    private let sendChord: (NSEvent) -> Void
    /// The view of the window that has the focus. Without one, AppKit gives
    /// the keys to the window itself, and they are lost.
    private let focusedView: (NSWindow) -> NSResponder?
    /// Whether a view is one that text is for: a pane or a text field.
    private let isForText: (NSResponder) -> Bool
    /// Whether a view is a document, which passes Tab on to the next view.
    private let isDocument: (NSResponder) -> Bool
    /// Whether the window shows a pane. nil while it does not show yet, or has
    /// no project yet.
    var showsPane: (NSWindow) -> Bool?
    /// Whether Command-backtick has another window to go to.
    private let canCycle: (NSWindow, NSEvent) -> Bool
    /// The user's chord for the next window. nil when it is off.
    private let cycleShortcut: () -> WindowCycleShortcut?
    private let cycleDelay: Duration
    private let paneLimit: Duration

    init(
        keyWindow: @escaping () -> NSWindow? = { NSApp.keyWindow },
        sendChord: @escaping (NSEvent) -> Void = { NSApp.sendEvent($0) },
        focusedView: @escaping (NSWindow) -> NSResponder? = { $0.firstResponder === $0 ? nil : $0.firstResponder },
        isForText: @escaping (NSResponder) -> Bool = { RestoredWindowKeys.takesText($0) },
        isDocument: @escaping (NSResponder) -> Bool = { RestoredWindowKeys.isDocument($0) },
        showsPane: @escaping (NSWindow) -> Bool? = { _ in true },
        canCycle: @escaping (NSWindow, NSEvent) -> Bool = {
            RestoredWindowKeys.hasOtherWindow(than: $0) && RestoredWindowKeys.macOSCycles($1, in: $0)
        },
        cycleShortcut: @escaping () -> WindowCycleShortcut? = { .current },
        cycleDelay: Duration = RestoredWindowKeys.cycleDelay,
        paneLimit: Duration = RestoredWindowKeys.paneLimit
    ) {
        self.keyWindow = keyWindow
        self.sendChord = sendChord
        self.focusedView = focusedView
        self.isForText = isForText
        self.isDocument = isDocument
        self.showsPane = showsPane
        self.canCycle = canCycle
        self.cycleShortcut = cycleShortcut
        self.cycleDelay = cycleDelay
        self.paneLimit = paneLimit
    }

    /// A window that still opens is transparent.
    private static func hasOtherWindow(than window: NSWindow) -> Bool {
        guard NSApp.isActive, NSApp.modalWindow == nil else { return false }
        // A sheet and a popover belong to their window: the chord does not go
        // from one to the other. From the quick terminal and a widget, it goes
        // on from the main window.
        let own = root(of: window is NSPanel ? NSApp.mainWindow ?? window : window)
        return NSApp.windows.contains {
            root(of: $0) !== own && $0.isVisible && $0.alphaValue > 0 && $0.canBecomeKey && $0.isOnActiveSpace
                && AppDelegate.isTerminalWindowCandidate($0)
        }
    }

    static func root(of window: NSWindow) -> NSWindow {
        var root = window
        while let next = root.sheetParent ?? root.parent {
            root = next
        }
        return root
    }

    /// No keybind of Macterm or ghostty has the chord. macOS then moves the
    /// keys to another window.
    private static func macOSCycles(_ event: NSEvent, in window: NSWindow) -> Bool {
        if HotkeyAction.allCases.contains(where: { HotkeyRegistry.matches(event, action: $0) })
            || PaletteHotkeys.shared.matchingPaletteID(for: event) != nil
            || (window.firstResponder as? GhosttyTerminalNSView)?.isGhosttyBinding(event) == true
        {
            return false
        }
        return true
    }

    private func takesText(_ window: NSWindow) -> Bool {
        focusedView(window).map(isForText) ?? false
    }

    /// A text field, or a pane. A terminal with no surface yet loses its text.
    static func takesText(_ responder: NSResponder) -> Bool {
        if let terminal = responder as? GhosttyTerminalNSView { return terminal.surface != nil }
        guard let view = responder as? NSView else { return false }
        return view is NSText || SurfaceRegistry.shared.isInPane(view)
    }

    static func isDocument(
        _ responder: NSResponder,
        isInPane: (NSView) -> Bool = { SurfaceRegistry.shared.isInPane($0) }
    ) -> Bool {
        guard let view = responder as? NSView, !(view is GhosttyTerminalNSView) else { return false }
        // The find field of a document takes each key.
        if view is NSText, !(view is MarkdownTextView) { return false }
        return isInPane(view)
    }

    /// A key can go to `window`: to its pane or a text field, or after the
    /// hold to what the user chose there.
    private func takesKeys(_ window: NSWindow) -> Bool {
        takesText(window) || (withoutPane.object(forKey: window) == nil && focusedView(window) != nil)
    }

    /// Holds the keys of `window` for its pane. The hold must end with no key,
    /// or a key long after the launch would still find it.
    private func hold(_ window: NSWindow) {
        withoutPane.setObject(PaneWait(), forKey: window)
        Task { [weak self, weak window] in
            for tries in 0... {
                // A pane that never takes the keys (a host that does not
                // answer) must not keep the app busy.
                try? await Task.sleep(for: tries < 100 ? .milliseconds(100) : .seconds(1))
                guard let self, let window, withoutPane.object(forKey: window) != nil else { return }
                _ = waitsForPane(window)
            }
        }
    }

    /// During the hold, a document gets only the keys that scroll it. Tab and
    /// Return would move the keys to another view, and then the arrows do not
    /// scroll it (UI review 1555). A keybind of Macterm still acts.
    private func isLost(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard withoutPane.object(forKey: window) != nil, !isChord(event),
              focusedView(window).map(isDocument) == true
        else { return false }
        return !(event.specialKey.map(Self.scrollKeys.contains) ?? (event.characters == " "))
    }

    private static let scrollKeys: Set<NSEvent.SpecialKey> = [
        .upArrow, .downArrow, .leftArrow, .rightArrow, .pageUp, .pageDown, .home, .end,
    ]

    /// The app starts. Its keys wait for the first window.
    func awaitLaunchWindow() {
        awaitsLaunchWindow = launchWindow == nil
        guard clicks == nil else { return }
        clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            if let window = event.window { self?.clicked(in: window) }
            return event
        }
    }

    /// AppKit is about to show the first window of the launch.
    func launchWindowOpens(_ window: NSWindow) {
        guard launchWindow == nil else { return }
        awaitsLaunchWindow = false
        launchWindow = window
        hold(window)
        guard giving == nil, !givingKeys.isEmpty else { return }
        givesLaunchKeys = true
        target = window
        giveKeys()
    }

    /// The user chose what has the keys of `window`. The text from before the
    /// click goes on only when a pane or a text field has the keys after it.
    func clicked(in window: NSWindow) {
        guard withoutPane.object(forKey: window) != nil else { return }
        // The click moves the focus after the monitors. The hold stays until
        // then, so that the kept text does not go to what the user clicked.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            withoutPane.removeObject(forKey: window)
            guard !takesText(window) else { return }
            if opening != nil, owner === window { events = [] }
            guard giving != nil, target === window, cycledFrom == nil else { return }
            giving?.cancel()
            giving = nil
            dropKeys()
            giveKeys()
        }
    }

    /// `window` opens, and AppKit did not show it yet. The keys stay in the
    /// key window of this moment, so a click of the user before it counts.
    /// With no key window (an inactive app), or when the user closes it, they
    /// stay in `fallback`.
    func begin(_ window: NSWindow, fallback: NSWindow?) {
        cancel()
        let key = keyWindow()
        if key !== cycledFrom { cycledFrom = nil }
        // The keys that still wait for Command-backtick go with the next ones.
        giving?.cancel()
        giving = nil
        if dropsText { dropText() }
        events = givingKeys
        givingKeys = []
        opening = window
        owner = key
        self.fallback = fallback
    }

    /// The user chose `window`. When another one opens, the kept text after
    /// Command-backtick is for `window`. After a click, the kept keys are for
    /// no window.
    func windowBecameKey(_ window: NSWindow) {
        guard let opening else { return noteKeysMoved(to: window) }
        guard window !== opening, window !== owner else { return }
        owner = window
        if cycledFrom == nil || cycleTimeLeft <= .zero { events = [] }
        cycledFrom = nil
    }

    /// AppKit gave the keys to `window`, which can be Settings too.
    /// Command-backtick reads this time.
    func noteKeysMoved(to window: NSWindow) {
        // The moves that AppKit dropped are not the ones of a later click.
        let isPending = cycleTimeLeft > .zero
        // One move can come here two times, so the count goes too.
        if !isPending { movesLeft = 0 }
        keyedAt = .now
        if movesLeft > 1, !isLaunching {
            // One move can come here two times.
            guard window !== cycledFrom else { return }
            movesLeft -= 1
            movedSinceCycle = true
            cycledFrom = window
            return
        }
        if opening == nil, giving == nil, window !== cycledFrom { cycledFrom = nil }
    }

    /// The window that opens never registered. The kept keys go to the owner.
    func abandon() {
        guard let opening else { return cancel() }
        _ = finish(opening)
        giveKeys()
    }

    func isOpening(_ window: NSWindow) -> Bool {
        opening === window
    }

    /// `window` is open: make the owner of the keys the key window again. Call
    /// `giveKeys` when `window` is in its place behind it. Returns true when
    /// `window` keeps the keys, because no window is there to take them. A
    /// window that the user clicked in the meantime stays key.
    func finish(_ window: NSWindow) -> Bool {
        guard opening === window else { return false }
        let owner = [owner, fallback].compactMap(\.self).first { $0 !== window && $0.isVisible }
        let events = events
        cancel()
        opened = window
        hold(window)
        finishedAt = .now
        guard let owner else {
            // The user closed the window that had the keys. Command-Q is for
            // the app, and the other keys were not for `window`.
            givingKeys = events.filter(Self.isQuit)
            cycledFrom = nil
            return window.isKeyWindow
        }
        let key = keyWindow()
        // An inactive app has no key window. AppKit then gives the keys to
        // the last window that asked, when the app becomes active.
        if key == nil || key === window { owner.makeKeyAndOrderFront(nil) }
        if key === window || key === owner {
            givesLaunchKeys = !events.isEmpty
            givingKeys = events
            target = owner
        }
        return false
    }

    /// Sends the kept keys to the owner. It is after `finish`, because
    /// Command-backtick reads the order of the windows on the screen.
    func giveKeys() {
        // Also with no key left: the next ones wait too. A second chord goes to
        // AppKit at once.
        if isLaunching || !(givingKeys.first.map(isWindowCycle) ?? false), waitsForCycle() { return }
        while let event = givingKeys.first {
            if isWindowCycle(event), cycleWait > .zero {
                return giveKeys(after: { $0.cycleWait <= .zero }, limit: cycleWait, then: { _ in })
            }
            if isChord(event) {
                givingKeys.removeFirst()
                let before = keyWindow()
                let view = (before ?? target).flatMap(focusedView)
                if isWindowCycle(event) { noteCycle(event, from: before) }
                isSending = true
                // AppKit cycles the windows only for the event of the real key
                // press, not for a copy of it.
                sendChord(isWindowCycle(event) ? event : Self.copy(of: event, naming: before ?? target))
                isSending = false
                guard isWindowCycle(event) || !isLaunching else {
                    dropsText = true
                    return giveKeys(
                        after: { $0.focusMoved(from: view, in: before) },
                        limit: Self.focusLimit,
                        then: {
                            $0.target = $0.keyWindow() ?? $0.target
                            $0.dropText()
                        }
                    )
                }
                target = keyWindow() ?? target
                if isWindowCycle(event) { return giveKeys() }
                // No longer than the user took to the next key, so that the
                // repeats of a held chord do not fall behind.
                let next = givingKeys.first?.timestamp ?? .infinity
                let waited = Duration.seconds(min(ProcessInfo.processInfo.systemUptime, next) - event.timestamp)
                return giveKeys(
                    after: { $0.focusMoved(from: view, in: before) },
                    limit: min(waited, Self.focusLimit),
                    then: { $0.target = $0.keyWindow() ?? $0.target }
                )
            }
            guard let target else {
                dropText()
                continue
            }
            guard takesKeys(target) || !isLaunching else {
                // A click on another window ends the wait. The app has no key
                // window for a moment at its launch.
                let isLoading = showsPane(target) == nil
                let start = ContinuousClock.now
                return giveKeys(
                    after: {
                        if $0.takesKeys(target) { return true }
                        // A chord goes with the text on a slow server.
                        if start.duration(to: .now) > $0.paneLimit, $0.givingKeys.contains(where: $0.isChord) { return true }
                        if let key = $0.keyWindow(), key !== target { return true }
                        let shows = $0.showsPane(target)
                        // The project can come a moment after the window.
                        if shows == false { return $0.withoutPane.object(forKey: target) == nil }
                        return isLoading && shows != nil
                    },
                    limit: isLoading ? Self.launchLimit : paneLimit,
                    then: {
                        // The window shows its pane now: the keys wait for it.
                        let waitsOn = isLoading && $0.showsPane(target) == true
                            && ($0.keyWindow().map { $0 === target } ?? true)
                        guard !$0.takesKeys(target), !waitsOn else { return }
                        if $0.showsPane(target) == false { $0.dropText() } else { $0.dropKeys() }
                    }
                )
            }
            givingKeys.removeFirst()
            isSending = true
            if !isLaunching {
                // It names its window, for the other monitors and responders.
                sendChord(Self.copy(of: event, naming: target))
            } else if router?.dispatch(event) != true, !isLost(event, in: target) {
                target.sendEvent(event)
            }
            isSending = false
        }
        givesLaunchKeys = false
    }

    private func noteCycle(_ event: NSEvent, from window: NSWindow?) {
        let isNext = window.map(isCyclePending) ?? false
        cycledFrom = window.flatMap { canCycle($0, event) ? $0 : nil }
        movesLeft = isNext ? movesLeft + 1 : 1
        if !isNext { movedSinceCycle = false }
        cycledAt = .now
    }

    /// True when `giveKeys` goes on later, in the window that
    /// Command-backtick chose.
    private func waitsForCycle() -> Bool {
        guard let from = cycledFrom else { return false }
        let key = keyWindow()
        guard key == nil || key === from, cycleTimeLeft > .zero else {
            cycledFrom = nil
            // A chord moved nothing. A kept Command-W was for another window,
            // and it must not close a tab of this one. The text after it can
            // be for a new pane, so it goes too.
            if key === from, !isLaunching {
                let next = givingKeys.firstIndex(where: isWindowCycle) ?? givingKeys.count
                let first = givingKeys[..<next].firstIndex { isChord($0) && !Self.isQuit($0) } ?? next
                givingKeys = givingKeys[..<first] + givingKeys[first ..< next].filter(Self.isQuit) + givingKeys[next...]
            }
            // No key window: the app is not active.
            if let key { target = key } else { dropKeys() }
            return false
        }
        giveKeys(
            after: { $0.keyWindow().map { $0 !== from } ?? false },
            limit: cycleTimeLeft,
            then: { _ in }
        )
        return true
    }

    /// AppKit can drop one of some quick chords. After a first move, a missing
    /// one counts as dropped after `nextMoveLimit`.
    private var cycleTimeLeft: Duration {
        guard let cycledAt else { return .zero }
        guard !isLaunching, movedSinceCycle, let keyedAt else { return Self.cycleLimit - cycledAt.duration(to: .now) }
        return Self.nextMoveLimit - max(keyedAt, cycledAt).duration(to: .now)
    }

    /// AppKit got Command-backtick, and `key` still has the keys. The keys
    /// after the chord are for the next window.
    private func isCyclePending(_ key: NSWindow) -> Bool {
        key === cycledFrom && cycleTimeLeft > .zero
    }

    /// The rules of a launch hold until its last kept key went, and in a
    /// window of the launch until its pane has the keys.
    private var isLaunching: Bool {
        opening != nil || justOpened || givesLaunchKeys || awaitsLaunchWindow
            || [target, keyWindow()].contains { $0.map { withoutPane.object(forKey: $0) != nil } ?? false }
    }

    private var justOpened: Bool {
        finishedAt.map { $0.duration(to: .now) <= paneLimit } ?? false
    }

    /// `window` is one of the launch, and its pane does not have the keys yet.
    private func waitsForPane(_ window: NSWindow) -> Bool {
        guard let wait = withoutPane.object(forKey: window) else { return false }
        guard takesText(window) else {
            wait.tookKeysAt = nil
            guard showsPane(window) == false else {
                wait.noPaneSince = nil
                return true
            }
            let since = wait.noPaneSince ?? .now
            wait.noPaneSince = since
            guard since.duration(to: .now) > Self.settleTime else { return true }
            withoutPane.removeObject(forKey: window)
            // The kept text was for a pane, not for the sidebar.
            if target === window { dropText() }
            if owner === window { events.removeFirst(events.firstIndex(where: isChord) ?? events.count) }
            return false
        }
        if let took = wait.tookKeysAt {
            if took.duration(to: .now) > Self.settleTime { withoutPane.removeObject(forKey: window) }
        } else {
            wait.tookKeysAt = .now
        }
        return false
    }

    /// How long Command-backtick waits from now.
    private var cycleWait: Duration {
        [finishedAt, keyedAt].compactMap(\.self).max().map { cycleDelay - $0.duration(to: .now) } ?? .zero
    }

    /// Up to the next chord. The text after that one follows its own rule.
    private func dropText() {
        givingKeys.removeFirst(givingKeys.firstIndex(where: isChord) ?? givingKeys.count)
        dropsText = false
    }

    /// The pane did not come, so the commands go with the text before them: a
    /// command that closes a tab or pastes must not act alone. Command-Q is
    /// for the app, and the keys from Command-backtick on for the next window.
    private func dropKeys() {
        let next = givingKeys.firstIndex(where: isWindowCycle) ?? givingKeys.count
        givingKeys = givingKeys[..<next].filter(Self.isQuit) + givingKeys[next...]
        dropsText = false
    }

    private func focusMoved(from view: NSResponder?, in window: NSWindow?) -> Bool {
        guard let key = keyWindow(), let now = focusedView(key) else { return false }
        return key !== window || now !== view
    }

    private func isChord(_ event: NSEvent) -> Bool {
        event.modifierFlags.contains(.command) || isWindowCycle(event)
    }

    /// Goes on with `giveKeys` when `isReady` is true, or at the limit.
    private func giveKeys(
        after isReady: @escaping (RestoredWindowKeys) -> Bool,
        limit: Duration,
        then: @escaping (RestoredWindowKeys) -> Void
    ) {
        giving = Task { [weak self] in
            let deadline = ContinuousClock.now + limit
            while let self, !isReady(self), ContinuousClock.now < deadline {
                try? await Task.sleep(for: Self.checkInterval)
                if Task.isCancelled { return }
            }
            guard let self, !Task.isCancelled else { return }
            giving = nil
            then(self)
            giveKeys()
        }
    }

    /// No window opens now. The keys that waited for it are dropped.
    private func cancel() {
        opening = nil
        owner = nil
        fallback = nil
        events = []
    }

    func handle(_ event: NSEvent) -> KeyDisposition {
        guard !isSending else { return .passThrough }
        if awaitsLaunchWindow, keyWindow() == nil, !Self.isQuit(event) {
            givingKeys.append(event)
            return .handled
        }
        // AppKit has no key window for a moment between the two, and the
        // launch window does not have the keys for a moment.
        let key = keyWindow() ?? cycledFrom.flatMap { isCyclePending($0) ? $0 : nil }
            ?? launchWindow.flatMap { waitsForPane($0) ? $0 : nil }
        // A key for the owner waits with the kept ones, for their order. A key
        // for a panel goes on.
        if let opening,
           event.window === opening || key === opening || (!events.isEmpty && (key == nil || key === owner))
           || key.map { waitsForPane($0) || isCyclePending($0) } ?? false
        {
            if !isCycleRepeat(event) { events.append(event) }
            return .handled
        }
        if giving != nil {
            // Command-Q ends the app also when no pane comes.
            if Self.isQuit(event), let target, waitsForPane(target) {
                giving?.cancel()
                giving = nil
                givingKeys = []
                givesLaunchKeys = false
                return .passThrough
            }
            if !isCycleRepeat(event) { givingKeys.append(event) }
            return .handled
        }
        // A quick second chord, as without this class: AppKit queues them.
        if !isLaunching, let key, isCyclePending(key), isWindowCycle(event) {
            noteCycle(event, from: key)
            return .passThrough
        }
        let isEarlyCycle = cycleWait > .zero && isWindowCycle(event) && key.map { canCycle($0, event) } ?? false
        guard let key,
              isEarlyCycle || isCyclePending(key) || (opened.map { event.window === $0 && key !== $0 } ?? false)
              || (!isChord(event) && waitsForPane(key))
        else {
            if isWindowCycle(event) { noteCycle(event, from: key) }
            if let key, isLost(event, in: key) {
                isSending = true
                _ = router?.dispatch(event)
                isSending = false
                return .handled
            }
            return .passThrough
        }
        // A held chord must not go on after the user let go.
        if isCycleRepeat(event) { return .handled }
        target = key
        givingKeys.append(event)
        giveKeys()
        return .handled
    }

    private static func copy(of event: NSEvent, naming window: NSWindow?) -> NSEvent {
        guard let window, event.window !== window else { return event }
        return NSEvent.keyEvent(
            with: event.type, location: event.locationInWindow, modifierFlags: event.modifierFlags,
            timestamp: event.timestamp, windowNumber: window.windowNumber, context: nil,
            characters: event.characters ?? "", charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
            isARepeat: event.isARepeat, keyCode: event.keyCode
        ) ?? event
    }

    private static func isQuit(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command
            && (HotkeyRegistry.commandKeyCharacter(for: event) ?? event.charactersIgnoringModifiers) == "q"
    }

    /// Command-backtick, or the chord that the user chose for it.
    private func isWindowCycle(_ event: NSEvent) -> Bool {
        guard !event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return false }
        return cycleShortcut()?.matches(event) ?? false
    }

    /// The chords wait for each other, so the repeats of a held one would keep
    /// the text for seconds.
    private func isCycleRepeat(_ event: NSEvent) -> Bool {
        isWindowCycle(event) && event.isARepeat
    }
}
