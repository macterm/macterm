import AppKit
import Carbon

/// From Command-D, Command-T or Command-N, every key is for the new pane,
/// also before its view has the keys (issue 1541). The view comes some frames
/// after the request, and a split animates. Until then the old view or the
/// window had the keys, so a command lost its first letters.
///
/// It keeps the events, in their order, and sends each one again when the new
/// view has the keys: a chord does its normal thing there, and an input method
/// composes. It sends no key to a pane that the window no longer shows.
/// After a click, a field that has the keys keeps them, and the text typed
/// before the click still goes to the pane that it was typed for, up to the
/// first shortcut.
///
/// `RestoredWindowKeys` is before this responder, and it wins at a launch: a
/// key that it holds comes here only when it sends it again. It drops the
/// text right after a chord, so a split during a launch loses that text and
/// gives it to no other pane. Command-backtick wins over both.
@MainActor
final class NewPaneKeys: KeyResponder {
    private enum Destination {
        case pane(UUID)
        /// A window that the user asked for. `known` are those before it.
        case newWindow(known: NSHashTable<NSWindow>)
    }

    /// What the responder asks the app. A test gives its own.
    struct App {
        var keyWindow: @MainActor () -> NSWindow?
        /// The window opens at the launch: it has the keys only for a moment.
        var isOpening: @MainActor (NSWindow) -> Bool = { _ in false }
        /// The palette or the find bar of the window is open.
        var opensField: @MainActor (NSWindow) -> Bool = { _ in false }
        /// The window has its content. A new one has none at first.
        var isReady: @MainActor (NSWindow) -> Bool
        /// The pane that the keys of the window are for. nil when they are for
        /// no pane: the palette, a rename, a sheet, a project screen.
        var pane: @MainActor (NSWindow) -> UUID?
        /// The view of the pane has the keys of the window.
        var hasKeys: @MainActor (NSWindow, UUID) -> Bool
        /// A terminal view or nothing has the keys of the window, not a field.
        var keysAreLoose: @MainActor (NSWindow) -> Bool
        /// The key is a shortcut of the app, also one with no Command.
        var isShortcut: @MainActor (NSEvent) -> Bool
        /// The key opens the recent tabs, which end when the user lets go.
        var isRecentTab: @MainActor (NSEvent) -> Bool
        var send: @MainActor (NSEvent) -> Void
        /// Gives a key to the view of a pane that does not have the keys.
        /// false while the pane has no view yet.
        var give: @MainActor (NSEvent, UUID) -> Bool = { _, _ in true }
        /// An input method composes the text, so the characters of a key are
        /// not the text that it types.
        var composesText: @MainActor () -> Bool = { false }
        /// The key is the chord that goes to the next window, which the user
        /// can change (`RestoredWindowKeys`).
        var isWindowCycle: @MainActor (NSEvent) -> Bool = { _ in false }
    }

    private static let checkInterval: Duration = .milliseconds(5)
    /// The limit counts checks while keys wait, not the clock: a new window
    /// can stop the main thread for a second. Each new destination has its own.
    private static let checkLimit = 600
    /// A destination with no key kept for it ends after this time.
    private static let armedLimit: Duration = .seconds(3)
    /// A split can move the view after it got the keys, and AppKit then takes
    /// them. The destination stays for this time.
    private static let settleLimit: Duration = .seconds(1)
    /// A chord can open the palette or a field a moment later.
    var chordPause: Duration = .milliseconds(150)

    var app: App?
    private var destination: Destination?
    /// The destination is the quick terminal's panel, which opened.
    private var isForPanel = false
    private var armedAt = ContinuousClock.now
    private var hadKeys = false
    private var events: [NSEvent] = []
    private var check: Task<Void, Never>?
    private var checks = 0
    private var clicks: Any?
    private var isSending = false
    /// A chord went: it can move the keys itself, so the keys after it go
    /// where the app puts them.
    private var followsChord = false
    /// The number of keys that waited at the last click. nil with no click.
    private var keysAtClick: Int?
    /// Text that a click took the keys from, with the pane that it is for.
    private var left: [(event: NSEvent, pane: UUID)] = []
    private var notBefore: ContinuousClock.Instant?

    /// The app made `pane` and gave it the focus. While keys wait, only a
    /// kept chord moves them: a pane or a window that the CLI makes then
    /// takes none.
    func expect(pane: UUID) {
        guard events.isEmpty || isSending else { return }
        arm(.pane(pane))
    }

    /// The app asked for a new window. `windows` are those that it has now.
    func expectWindow(besides windows: [NSWindow]) {
        guard events.isEmpty || isSending else { return }
        let known = NSHashTable<NSWindow>.weakObjects()
        windows.forEach { known.add($0) }
        arm(.newWindow(known: known))
    }

    /// The quick terminal's panel opens, a new window for the keys. Text that
    /// waits for another pane stays for that pane (issue 1563).
    func expectPanel(besides windows: [NSWindow]) {
        if case let .pane(pane) = destination { sendTextBeforeClose(of: pane) }
        expectWindow(besides: windows)
        if case .newWindow = destination { isForPanel = true }
    }

    /// The panel closed before the keys ended. Its text goes to its pane, and
    /// the next keys are not for it.
    func panelClosed() {
        guard isForPanel else { return }
        if case let .pane(pane) = destination { sendTextBeforeClose(of: pane) }
        clear()
    }

    private func arm(_ new: Destination) {
        isForPanel = false
        destination = new
        armedAt = .now
        hadKeys = false
        followsChord = false
        keysAtClick = nil
        checks = 0
    }

    /// Tells the responder about each click in the app.
    func watchClicks() {
        guard clicks == nil else { return }
        clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            self?.clicked()
            return event
        }
    }

    /// A click can give the keys to another pane or to a field (the find bar,
    /// the sidebar). The focus moves a moment after the click, so the keys
    /// wait on until it shows where it went. A click that moves no focus
    /// changes nothing while a terminal view or nothing has the keys, also
    /// while a split moves. A click before a new window shows chose an old
    /// one.
    func clicked() {
        if case .newWindow = destination {
            clear()
        } else {
            hadKeys = true
            keysAtClick = events.count
        }
    }

    func handle(_ event: NSEvent) -> KeyDisposition {
        guard !isSending, let app else { return .passThrough }
        if events.isEmpty {
            guard destination != nil, armedAt.duration(to: .now) < Self.armedLimit else {
                destination = nil
                return .passThrough
            }
        }
        // These are for the app, not for a pane, and a copy of
        // Command-backtick moves no window.
        if Self.leaves(event) || app.isWindowCycle(event) {
            clear()
            return .passThrough
        }
        // A copy of the recent tabs chord would leave the switcher open.
        if app.isRecentTab(event) {
            if !events.isEmpty { clear() }
            return .passThrough
        }
        if events.isEmpty, !holds(event, app) { return .passThrough }
        // A held chord must not go on after the user let go.
        if event.isARepeat, isChord(event, app) { return .handled }
        events.append(event)
        startChecks()
        return .handled
    }

    /// Whether the first key waits.
    private func holds(_ event: NSEvent, _ app: App) -> Bool {
        guard let window = app.keyWindow() else { return false }
        switch destination {
        case nil: return false
        case let .newWindow(known):
            // Also from a sidebar or a project screen: the keys are not for
            // the old window.
            if known.contains(window) { return event.window === window }
            guard app.isReady(window) else { return true }
            guard let pane = app.pane(window) else {
                destination = nil
                return false
            }
            destination = .pane(pane)
            return holds(event, app)
        case let .pane(pane):
            guard event.window === window else { return false }
            // A chord just went: its palette or field has no focus yet.
            if followsChord, let notBefore, ContinuousClock.now < notBefore { return true }
            if awaitsField(window, app) { return true }
            guard let front = app.pane(window) else { return false }
            guard front == pane else {
                destination = nil
                return false
            }
            if app.hasKeys(window, pane) {
                hadKeys = true
                if armedAt.duration(to: .now) > Self.settleLimit {
                    destination = nil
                } else if isChord(event, app) {
                    // It can move the keys: the next ones wait for that.
                    chordWent()
                }
                return false
            }
            // After the view had the keys, a field that has them now is the
            // user's choice.
            if hadKeys, !app.keysAreLoose(window) {
                destination = nil
                return false
            }
            return true
        }
    }

    /// A chord opened a field that does not have the keys yet. What comes
    /// next is for that field. It waits, or is dropped at the limit: it never
    /// runs in a shell.
    private func awaitsField(_ window: NSWindow, _ app: App) -> Bool {
        followsChord && keysAtClick == nil && app.opensField(window) && app.keysAreLoose(window)
    }

    private func startChecks() {
        guard check == nil else { return }
        checks = 0
        check = Task { [weak self] in
            while let limit = self?.checks, limit < Self.checkLimit {
                try? await Task.sleep(for: Self.checkInterval)
                guard !Task.isCancelled, let self else { return }
                checks += 1
                giveKeys()
                if events.isEmpty, left.isEmpty { break }
            }
            // The view never took the keys: they were for no other place.
            guard !Task.isCancelled else { return }
            self?.left = []
            self?.clear()
        }
    }

    private func clear() {
        destination = nil
        events = []
        notBefore = nil
        // Text that a click left for its pane still goes there.
        guard left.isEmpty else { return }
        check?.cancel()
        check = nil
    }

    /// A close of `pane` must not overtake the text that waits for it
    /// (`AppState.judgeClose`). The text goes to the pane's view, as after a
    /// click, and what follows a shortcut is dropped.
    func sendTextBeforeClose(of pane: UUID) {
        guard let app, case .pane(pane) = destination, !followsChord, !events.isEmpty else { return }
        leave(events[...], for: pane, app)
        clear()
        startChecks()
    }

    /// Whether text for `pane` still waits for its view.
    func holdsText(for pane: UUID) -> Bool {
        left.contains { $0.pane == pane }
    }

    /// Sends the kept keys, as far as the place that they are for is ready.
    func giveKeys() {
        guard let app else { return }
        giveLeft(app)
        while !events.isEmpty {
            if let notBefore, ContinuousClock.now < notBefore { return }
            notBefore = nil
            guard let window = app.keyWindow(), !app.isOpening(window), !awaitsField(window, app) else { return }
            switch destination {
            case nil: break
            case let .newWindow(known):
                guard !known.contains(window), app.isReady(window) else { return }
                // A project screen has no pane: the keys go to the window.
                destination = app.pane(window).map { .pane($0) }
                continue
            case let .pane(pane):
                let front = app.pane(window)
                if followsChord {
                    if let front, front != pane {
                        // The chord or a click showed another pane. What was
                        // typed before the click was not for it.
                        events.removeFirst(min(keysAtClick ?? 0, events.count))
                        arm(.pane(front))
                        continue
                    }
                    // A split can move the view, which then has no keys for
                    // a moment.
                    if front == pane, !app.hasKeys(window, pane), app.keysAreLoose(window) { return }
                } else if front == pane, app.hasKeys(window, pane) {
                    hadKeys = true
                } else if let before = keysAtClick, front != pane || !app.keysAreLoose(window) {
                    // The click chose another place. What was typed before
                    // it was not for that place: its text goes to its own
                    // pane. A shortcut acts where the keys are, and the text
                    // after it was for where it led, so both are dropped.
                    let typed = events.prefix(before)
                    leave(typed, for: pane, app)
                    events.removeFirst(typed.count)
                    keysAtClick = 0
                    if let front, front != pane {
                        arm(.pane(front))
                        continue
                    }
                    if events.isEmpty { continue }
                } else {
                    guard front == pane else { return clear() }
                    return
                }
            }
            keysAtClick = keysAtClick.map { max($0 - 1, 0) }
            send(events.removeFirst(), to: window, app)
        }
        guard left.isEmpty else { return }
        check?.cancel()
        check = nil
    }

    /// Keeps the text of `typed`, up to a shortcut, for the view of `pane`,
    /// which does not have the keys. With an input method the keys have no
    /// text of their own, and are dropped. So is a text with a dead key, which
    /// has no characters: the rest of it would run without that key.
    private func leave(_ typed: ArraySlice<NSEvent>, for pane: UUID, _ app: App) {
        guard !app.composesText() else { return }
        let text = typed.prefix { !isChord($0, app) }
        guard text.allSatisfy({ $0.characters?.isEmpty == false }) else { return }
        left += text.map { ($0, pane) }
    }

    private func giveLeft(_ app: App) {
        while let next = left.first, app.give(next.event, next.pane) {
            left.removeFirst()
        }
    }

    private func send(_ event: NSEvent, to window: NSWindow, _ app: App) {
        if isChord(event, app) { chordWent() }
        isSending = true
        app.send(Self.retargeted(event, to: window))
        isSending = false
    }

    private func chordWent() {
        followsChord = true
        keysAtClick = nil
        notBefore = .now + chordPause
    }

    private static func retargeted(_ event: NSEvent, to window: NSWindow) -> NSEvent {
        guard event.window !== window else { return event }
        return NSEvent.keyEvent(
            with: event.type, location: event.locationInWindow, modifierFlags: event.modifierFlags,
            timestamp: event.timestamp, windowNumber: window.windowNumber, context: nil,
            characters: event.characters ?? "", charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
            isARepeat: event.isARepeat, keyCode: event.keyCode
        ) ?? event
    }

    private func isChord(_ event: NSEvent, _ app: App) -> Bool {
        event.modifierFlags.contains(.command) || app.isShortcut(event)
    }

    /// Command-Q, Command-H and Command-backtick (₩ in a Korean layout). With
    /// Control they are the app's own (Command-Control-H moves the focus).
    private static func leaves(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command), !event.modifierFlags.contains(.control) else { return false }
        let key = HotkeyRegistry.commandKeyCharacter(for: event) ?? event.charactersIgnoringModifiers
        return ["q", "h", "`", "~"].contains(key)
    }
}

extension NewPaneKeys.App {
    /// The app's answers.
    @MainActor
    static func live(_ appState: AppState) -> Self {
        Self(
            keyWindow: { NSApp.keyWindow },
            isOpening: { [weak appState] in appState?.restoredWindowKeys.isOpening($0) ?? false },
            opensField: { [weak appState] in appState?.opensField(in: $0) ?? false },
            isReady: { [weak appState] window in
                window === QuickTerminalService.shared.panelRef || appState?.windowRegistry.state(for: window) != nil
            },
            pane: { [weak appState] in appState?.paneForKeys(in: $0) },
            hasKeys: { window, pane in
                guard let view = window.firstResponder as? GhosttyTerminalNSView else { return false }
                return view.owningPane?.id == pane && view.surface != nil
            },
            keysAreLoose: { $0.firstResponder === $0 || $0.firstResponder is GhosttyTerminalNSView },
            isShortcut: { event in
                HotkeyAction.allCases.contains { HotkeyRegistry.matches(event, action: $0) }
                    || PaletteHotkeys.shared.matchingPaletteID(for: event) != nil
            },
            isRecentTab: { HotkeyRegistry.matches($0, action: .recentTab) },
            send: { NSApp.sendEvent($0) },
            give: { [weak appState] event, id in
                // A pane that closed takes nothing.
                guard let appState, let pane = appState.model.pane(id) else { return true }
                guard let view = SurfaceRegistry.shared.view(of: pane), view.surface != nil else {
                    // No window may draw the pane again.
                    if SurfaceRegistry.shared.contentView(of: pane) == nil { appState.warmStaggered([pane]) }
                    return false
                }
                // Not `sendEvent`, which is for the view that has the keys.
                view.takeHeldKey(event)
                return true
            },
            composesText: {
                guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
                      let value = TISGetInputSourceProperty(source, kTISPropertyInputSourceType)
                else { return true }
                return !CFEqual(Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue(), kTISTypeKeyboardLayout)
            },
            isWindowCycle: { event in
                !event.modifierFlags.isDisjoint(with: [.command, .control, .option])
                    && WindowCycleShortcut.current?.matches(event) == true
            }
        )
    }
}

extension AppState {
    /// The pane that the keys of `nsWindow` are for, by what the window shows.
    /// nil when they are for no terminal pane.
    func paneForKeys(in nsWindow: NSWindow) -> UUID? {
        if nsWindow === QuickTerminalService.shared.panelRef { return QuickTerminalService.shared.splitState.focusedPaneID }
        guard nsWindow.attachedSheet == nil, !FocusRestoration.isEditingInlineName, !renameKeys.isHolding,
              let window = windowRegistry.state(for: nsWindow), !window.isCommandPaletteVisible,
              let project = window.activeProjectID,
              let pane = selectedTab(for: project, in: window)?.focusedPane, pane.sessionName != nil,
              !FocusRestoration.sidebarKeepsKeys(over: pane.id, in: nsWindow)
        else { return nil }
        return pane.id
    }

    /// The palette or the find bar of `nsWindow` is open.
    func opensField(in nsWindow: NSWindow) -> Bool {
        guard let window = windowRegistry.state(for: nsWindow) else { return false }
        if window.isCommandPaletteVisible { return true }
        guard let project = window.activeProjectID,
              let pane = selectedTab(for: project, in: window)?.focusedPane
        else { return false }
        return SurfaceRegistry.shared.surfaces(of: pane)
            .first { $0.contentView?.window === nsWindow }?.terminal?.searchState.isVisible ?? false
    }
}
