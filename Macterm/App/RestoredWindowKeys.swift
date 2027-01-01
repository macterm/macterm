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
    /// The key window that got Command-backtick, until AppKit changes it. The
    /// text after the chord is not for this window.
    private weak var cycledFrom: NSWindow?
    private var cycledAt: ContinuousClock.Instant?
    /// When the last window that opened gave the keys back.
    private var finishedAt: ContinuousClock.Instant?
    /// When a window last got the keys, while the launch opens windows or
    /// keys wait.
    private var keyedAt: ContinuousClock.Instant?
    /// AppKit ignores Command-backtick for about 0.1 s after a window got the
    /// keys, also the real key press. The chord waits for this time, also
    /// after an earlier Command-backtick.
    static let cycleDelay: Duration = .milliseconds(150)
    /// The longest delay that we measured is 1 s. After this time, the chord
    /// moved nothing, and the text goes to the key window.
    private static let cycleLimit: Duration = .milliseconds(1500)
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
    private let canCycle: (NSWindow) -> Bool
    /// Calls back when the pane of a window gave its shell all the text that
    /// it got. A pane holds text until it is attached to its session.
    private let inputSent: (NSWindow, @escaping @MainActor () -> Void) -> Void
    private let cycleDelay: Duration
    private let paneLimit: Duration
    private let inputPause: Duration
    /// The last text of the hold, until a chord waited for it.
    private var textAt: ContinuousClock.Instant?
    private weak var textWindow: NSWindow?

    init(
        keyWindow: @escaping () -> NSWindow? = { NSApp.keyWindow },
        sendChord: @escaping (NSEvent) -> Void = { NSApp.sendEvent($0) },
        focusedView: @escaping (NSWindow) -> NSResponder? = { $0.firstResponder === $0 ? nil : $0.firstResponder },
        isForText: @escaping (NSResponder) -> Bool = { RestoredWindowKeys.takesText($0) },
        isDocument: @escaping (NSResponder) -> Bool = { RestoredWindowKeys.isDocument($0) },
        showsPane: @escaping (NSWindow) -> Bool? = { _ in true },
        canCycle: @escaping (NSWindow) -> Bool = { RestoredWindowKeys.hasOtherWindow(than: $0) },
        inputSent: @escaping (NSWindow, @escaping @MainActor () -> Void) -> Void = { RestoredWindowKeys.inputSent(in: $0, $1) },
        cycleDelay: Duration = RestoredWindowKeys.cycleDelay,
        paneLimit: Duration = RestoredWindowKeys.paneLimit,
        inputPause: Duration = .milliseconds(100)
    ) {
        self.keyWindow = keyWindow
        self.sendChord = sendChord
        self.focusedView = focusedView
        self.isForText = isForText
        self.isDocument = isDocument
        self.showsPane = showsPane
        self.canCycle = canCycle
        self.inputSent = inputSent
        self.cycleDelay = cycleDelay
        self.paneLimit = paneLimit
        self.inputPause = inputPause
    }

    /// A window that still opens is transparent.
    private static func hasOtherWindow(than window: NSWindow) -> Bool {
        NSApp.windows.contains {
            $0 !== window && $0.isVisible && $0.alphaValue > 0 && $0.canBecomeKey && $0.isOnActiveSpace
                && AppDelegate.isTerminalWindowCandidate($0)
        }
    }

    private static func inputSent(in window: NSWindow, _ done: @escaping @MainActor () -> Void) {
        guard let link = (window.firstResponder as? GhosttyTerminalNSView)?.owningPane?.sessionLink else { return done() }
        Task {
            // A key gets to the session through libghostty's own thread.
            try? await Task.sleep(for: .milliseconds(50))
            await link.heldInputSent()
            done()
        }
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
        guard withoutPane.object(forKey: window) != nil, !Self.isChord(event),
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
        if opening != nil || giving != nil || justOpened { keyedAt = .now }
        guard let opening else {
            if giving == nil, window !== cycledFrom { cycledFrom = nil }
            return
        }
        guard window !== opening, window !== owner else { return }
        owner = window
        if cycledFrom == nil || cycleTimeLeft <= .zero { events = [] }
        cycledFrom = nil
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
            givingKeys = events
            target = owner
        }
        return false
    }

    /// Sends the kept keys to the owner. It is after `finish`, because
    /// Command-backtick reads the order of the windows on the screen.
    func giveKeys() {
        // Also with no key left: the next ones wait too.
        if waitsForCycle() { return }
        while let event = givingKeys.first {
            if Self.isWindowCycle(event), cycleWait > .zero {
                return giveKeys(after: { $0.cycleWait <= .zero }, limit: cycleWait, then: { _ in })
            }
            if Self.isChord(event) {
                if waitsForInput(before: event) { return }
                givingKeys.removeFirst()
                let before = keyWindow()
                let view = (before ?? target).flatMap(focusedView)
                if Self.isWindowCycle(event) { noteCycle(from: before) }
                isSending = true
                // AppKit cycles the windows only for the event of the real key
                // press, not for a copy of it.
                sendChord(Self.isWindowCycle(event) ? event : Self.copy(of: event, naming: before ?? target))
                isSending = false
                guard Self.isWindowCycle(event) else {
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
                if waitsForCycle() { return }
                continue
            }
            guard let target else {
                dropText()
                continue
            }
            guard takesKeys(target) else {
                // A click on another window ends the wait. The app has no key
                // window for a moment at its launch.
                let isLoading = showsPane(target) == nil
                let start = ContinuousClock.now
                return giveKeys(
                    after: {
                        if $0.takesKeys(target) { return true }
                        // A chord goes with the text on a slow server.
                        if start.duration(to: .now) > $0.paneLimit, $0.givingKeys.contains(where: Self.isChord) { return true }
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
            if router?.dispatch(event) != true, !isLost(event, in: target) {
                target.sendEvent(event)
                noteText(in: target)
            }
            isSending = false
        }
    }

    private func noteText(in window: NSWindow) {
        textAt = .now
        textWindow = window
    }

    /// Whether `chord` is for a window that got text in its hold. Command-W
    /// closed the tab before the shell had that text. Command-Q and
    /// Command-backtick end no shell.
    private func followsText(_ chord: NSEvent, in window: NSWindow?) -> Bool {
        guard let textAt, let window, window === textWindow, Self.isChord(chord),
              !Self.isQuit(chord), !Self.isWindowCycle(chord)
        else { return false }
        return textAt.duration(to: .now) < Self.launchLimit
    }

    /// True when `giveKeys` goes on later, when the shell has the text. The
    /// shell then gets `inputPause` to read it.
    private func waitsForInput(before chord: NSEvent) -> Bool {
        guard followsText(chord, in: keyWindow() ?? target), let window = textWindow else { return false }
        var sentAt: ContinuousClock.Instant?
        inputSent(window) { sentAt = .now }
        if sentAt != nil, inputPause <= .zero {
            textAt = nil
            return false
        }
        giveKeys(
            after: { [inputPause] _ in sentAt.map { $0.duration(to: .now) >= inputPause } ?? false },
            limit: paneLimit + PaneSession.shellStartWait + inputPause,
            then: {
                $0.textAt = nil
                if sentAt == nil { $0.dropKeys() }
            }
        )
        return true
    }

    private func noteCycle(from window: NSWindow?) {
        cycledFrom = window.flatMap { canCycle($0) ? $0 : nil }
        cycledAt = .now
    }

    /// True when `giveKeys` goes on later, in the window that
    /// Command-backtick chose.
    private func waitsForCycle() -> Bool {
        guard let from = cycledFrom else { return false }
        let key = keyWindow()
        guard key == nil || key === from, cycleTimeLeft > .zero else {
            cycledFrom = nil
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

    private var cycleTimeLeft: Duration {
        cycledAt.map { Self.cycleLimit - $0.duration(to: .now) } ?? .zero
    }

    /// The launch gave Command-backtick to AppKit, and `key` still has the
    /// keys. The text after the chord is for the next window.
    private func isCyclePending(_ key: NSWindow) -> Bool {
        key === cycledFrom && cycleTimeLeft > .zero && (opening != nil || justOpened)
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
            if owner === window { events.removeFirst(events.firstIndex(where: Self.isChord) ?? events.count) }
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
        givingKeys.removeFirst(givingKeys.firstIndex(where: Self.isChord) ?? givingKeys.count)
        dropsText = false
    }

    /// The pane did not come, so the commands go with the text before them: a
    /// command that closes a tab or pastes must not act alone. Command-Q is
    /// for the app, and the keys from Command-backtick on for the next window.
    private func dropKeys() {
        let next = givingKeys.firstIndex(where: Self.isWindowCycle) ?? givingKeys.count
        givingKeys = givingKeys[..<next].filter(Self.isQuit) + givingKeys[next...]
        dropsText = false
    }

    private func focusMoved(from view: NSResponder?, in window: NSWindow?) -> Bool {
        guard let key = keyWindow(), let now = focusedView(key) else { return false }
        return key !== window || now !== view
    }

    private static func isChord(_ event: NSEvent) -> Bool {
        event.modifierFlags.contains(.command)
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
        // The launch window does not have the keys for a moment.
        let key = keyWindow() ?? launchWindow.flatMap { waitsForPane($0) ? $0 : nil }
        // A key for the owner waits with the kept ones, for their order. A key
        // for a panel goes on.
        if let opening,
           event.window === opening || key === opening || (!events.isEmpty && (key == nil || key === owner))
           || key.map { waitsForPane($0) || isCyclePending($0) } ?? false
        {
            if !Self.isCycleRepeat(event) { events.append(event) }
            return .handled
        }
        if giving != nil {
            // Command-Q ends the app also when no pane comes.
            if Self.isQuit(event), let target, waitsForPane(target) {
                giving?.cancel()
                giving = nil
                givingKeys = []
                return .passThrough
            }
            if !Self.isCycleRepeat(event) { givingKeys.append(event) }
            return .handled
        }
        let isEarlyCycle = Self.isWindowCycle(event) && cycleWait > .zero
        guard let key,
              isEarlyCycle || isCyclePending(key) || (opened.map { event.window === $0 && key !== $0 } ?? false)
              || (!Self.isChord(event) && waitsForPane(key)) || followsText(event, in: key)
        else {
            if Self.isWindowCycle(event) { noteCycle(from: key) }
            if let key, isLost(event, in: key) {
                isSending = true
                _ = router?.dispatch(event)
                isSending = false
                return .handled
            }
            if let key, !Self.isChord(event), withoutPane.object(forKey: key) != nil, takesText(key) { noteText(in: key) }
            return .passThrough
        }
        target = key
        givingKeys.append(event)
        giveKeys()
        return .handled
    }

    private static func copy(of event: NSEvent, naming window: NSWindow?) -> NSEvent {
        guard let window else { return event }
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

    /// Command-backtick, or with Shift for the other direction. The key types
    /// another character in some layouts (₩ in a Korean one).
    private static func isWindowCycle(_ event: NSEvent) -> Bool {
        isChord(event)
            && ["`", "~"].contains(HotkeyRegistry.commandKeyCharacter(for: event) ?? event.charactersIgnoringModifiers)
    }

    /// The chords wait for each other, so the repeats of a held one would keep
    /// the text for seconds.
    private static func isCycleRepeat(_ event: NSEvent) -> Bool {
        isWindowCycle(event) && event.isARepeat
    }
}
