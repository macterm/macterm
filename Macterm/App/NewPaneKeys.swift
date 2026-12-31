import AppKit

/// From Command-D, Command-T or Command-N, every key is for the new pane,
/// also before its view has the keys (issue 1541). The view comes some frames
/// after the request, and a split animates. Until then the old view or the
/// window had the keys, so a command lost its first letters.
///
/// It keeps the events, in their order, and sends each one again when the new
/// view has the keys: a chord does its normal thing there, and an input method
/// composes. It keeps no key for a pane that the window no longer shows.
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
        /// The window has its content. A new one has none at first.
        var isReady: @MainActor (NSWindow) -> Bool
        /// The pane that the keys of the window are for. nil when they are for
        /// no pane: the palette, a rename, a sheet, a project screen.
        var pane: @MainActor (NSWindow) -> UUID?
        /// The view of the pane has the keys of the window.
        var hasKeys: @MainActor (NSWindow, UUID) -> Bool
        /// A terminal view or nothing has the keys of the window, not a field.
        var keysAreLoose: @MainActor (NSWindow) -> Bool
        var send: @MainActor (NSEvent) -> Void
    }

    private static let checkInterval: Duration = .milliseconds(5)
    /// The limit counts checks while keys wait, not the clock: a new window
    /// can stop the main thread for a second.
    private static let checkLimit = 600
    /// A destination with no key kept for it ends after this time.
    private static let armedLimit: Duration = .seconds(3)
    /// A split can move the view after it got the keys, and AppKit then takes
    /// them. The destination stays for this time.
    private static let settleLimit: Duration = .seconds(1)
    /// A chord can open the palette or a field a moment later.
    private static let chordPause: Duration = .milliseconds(150)

    var app: App?
    private var destination: Destination?
    private var armedAt = ContinuousClock.now
    private var hadKeys = false
    private var events: [NSEvent] = []
    private var check: Task<Void, Never>?
    private var isSending = false
    /// A chord went: it can move the keys itself, so the keys after it go
    /// where the app puts them.
    private var followsChord = false
    private var notBefore: ContinuousClock.Instant?

    /// The app made `pane` and gave it the focus.
    func expect(pane: UUID) {
        arm(.pane(pane))
    }

    /// The app asked for a new window. `windows` are those that it has now.
    func expectWindow(besides windows: [NSWindow]) {
        let known = NSHashTable<NSWindow>.weakObjects()
        windows.forEach { known.add($0) }
        arm(.newWindow(known: known))
    }

    private func arm(_ new: Destination) {
        destination = new
        armedAt = .now
        hadKeys = false
        followsChord = false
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
        if Self.leaves(event) {
            clear()
            return .passThrough
        }
        if events.isEmpty, !holds(event, app) { return .passThrough }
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
            if known.contains(window) { return event.window === window && app.pane(window) != nil }
            guard app.isReady(window) else { return true }
            guard let pane = app.pane(window) else {
                destination = nil
                return false
            }
            destination = .pane(pane)
            return holds(event, app)
        case let .pane(pane):
            guard event.window === window else { return false }
            guard let front = app.pane(window) else { return false }
            guard front == pane else {
                destination = nil
                return false
            }
            if app.hasKeys(window, pane) {
                hadKeys = true
                // The user's chord can move the keys: it is theirs now.
                if Self.isChord(event) || armedAt.duration(to: .now) > Self.settleLimit { destination = nil }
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

    private func startChecks() {
        guard check == nil else { return }
        check = Task { [weak self] in
            for _ in 0 ..< Self.checkLimit {
                try? await Task.sleep(for: Self.checkInterval)
                guard !Task.isCancelled, let self else { return }
                giveKeys()
                if events.isEmpty { break }
            }
            // The view never took the keys: they were for no other place.
            if !Task.isCancelled { self?.clear() }
        }
    }

    private func clear() {
        destination = nil
        events = []
        notBefore = nil
        check?.cancel()
        check = nil
    }

    /// Sends the kept keys, as far as the place that they are for is ready.
    func giveKeys() {
        guard let app else { return }
        while !events.isEmpty {
            if let notBefore, ContinuousClock.now < notBefore { return }
            notBefore = nil
            guard let window = app.keyWindow() else { return }
            switch destination {
            case nil: break
            case let .newWindow(known):
                guard !known.contains(window), app.isReady(window) else { return }
                // A project screen has no pane: the keys go to the window.
                destination = app.pane(window).map { .pane($0) }
                continue
            case let .pane(pane):
                let front = app.pane(window)
                if !followsChord {
                    // The user clicked another place.
                    guard front == pane else { return clear() }
                    guard app.hasKeys(window, pane) else { return }
                    hadKeys = true
                } else if let front, front != pane {
                    // The chord showed another pane.
                    arm(.pane(front))
                    continue
                }
            }
            send(events.removeFirst(), to: window, app)
        }
        check?.cancel()
        check = nil
    }

    private func send(_ event: NSEvent, to window: NSWindow, _ app: App) {
        if Self.isChord(event) {
            followsChord = true
            notBefore = .now + Self.chordPause
        }
        isSending = true
        app.send(Self.retargeted(event, to: window))
        isSending = false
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

    private static func isChord(_ event: NSEvent) -> Bool {
        event.modifierFlags.contains(.command)
    }

    /// Command-Q, Command-H and Command-backtick (₩ in a Korean layout).
    private static func leaves(_ event: NSEvent) -> Bool {
        guard isChord(event) else { return false }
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
            isReady: { [weak appState] window in
                window === QuickTerminalService.shared.panelRef || appState?.windowRegistry.state(for: window) != nil
            },
            pane: { [weak appState] in appState?.paneForKeys(in: $0) },
            hasKeys: { window, pane in
                guard let view = window.firstResponder as? GhosttyTerminalNSView else { return false }
                return view.owningPane?.id == pane && view.surface != nil
            },
            keysAreLoose: { $0.firstResponder === $0 || $0.firstResponder is GhosttyTerminalNSView },
            send: { NSApp.sendEvent($0) }
        )
    }
}

extension AppState {
    /// The pane that the keys of `nsWindow` are for, by what the window shows.
    /// nil when they are for no pane.
    func paneForKeys(in nsWindow: NSWindow) -> UUID? {
        if nsWindow === QuickTerminalService.shared.panelRef { return QuickTerminalService.shared.splitState.focusedPaneID }
        guard nsWindow.attachedSheet == nil, !FocusRestoration.isEditingInlineName,
              let window = windowRegistry.state(for: nsWindow), !window.isCommandPaletteVisible,
              let project = window.activeProjectID,
              let pane = selectedTab(for: project, in: window)?.focusedPaneID,
              !FocusRestoration.sidebarKeepsKeys(over: pane, in: nsWindow)
        else { return nil }
        return pane
    }
}
