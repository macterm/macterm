import AppKit

/// Keeps what the user types between a rename request and its field, and
/// gives it to the field (UI review 1489). The field comes some frames after
/// the request, and the first letters of a name must not get lost.
///
/// It keeps the events, not their characters: the field gets each one as a
/// new key press, so an input method composes, and Return and Escape end the
/// rename. A chord with Command is not kept.
@MainActor
final class RenameKeyHold: KeyResponder {
    private struct Hold {
        weak var window: NSWindow?
        weak var sidebar: SidebarPresentationState?
        let target: SidebarRenameTarget
        /// The field that had the keys at the request (another rename, a find
        /// bar). It does not get what the user types for this one.
        weak var otherField: AnyObject?
        var events: [NSEvent] = []

        /// The request waits for its row, or its row is open.
        @MainActor var isWaiting: Bool {
            sidebar?.renameRequest == target || sidebar?.isRenaming(target) == true
        }

        @MainActor var fieldHasKeys: Bool {
            guard sidebar?.isRenaming(target) == true, let field = RenameKeyHold.field(in: window) else { return false }
            return field !== otherField
        }
    }

    /// The menu of a row while it shows. A key that comes right after the
    /// click on Rename Tab reaches the app before the menu takes the click.
    private struct Menu {
        let opened: TimeInterval
        var events: [NSEvent] = []
    }

    private static let checkInterval: Duration = .milliseconds(10)

    /// The router that has this responder.
    weak var router: KeyRouter?
    /// When the left mouse button went down last, on the clock of
    /// `ProcessInfo.systemUptime`. A menu takes its clicks before the app
    /// sees them, so this asks the system.
    var lastClick: () -> TimeInterval = {
        ProcessInfo.processInfo.systemUptime
            - CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown)
    }

    private var hold: Hold?
    private var menu: Menu?
    private var check: Task<Void, Never>?

    /// Keeps the keys of `window` from now until the field of `target` has
    /// them. It drops them when no field takes them in `wait` seconds.
    /// Call it before the request, in the same turn or the turn before. A
    /// second call for the same row keeps the keys of the first.
    func begin(
        _ target: SidebarRenameTarget,
        of sidebar: SidebarPresentationState,
        in window: NSWindow,
        wait: TimeInterval = SidebarPresentationState.renameWait
    ) {
        check?.cancel()
        let otherField = sidebar.isRenaming(target) ? nil : Self.field(in: window)
        var events = hold?.window === window && hold?.target == target ? hold?.events ?? [] : []
        events += menu?.events ?? []
        menu = nil
        hold = Hold(window: window, sidebar: sidebar, target: target, otherField: otherField, events: events)
        let deadline = ContinuousClock.now + .seconds(wait)
        check = Task { [weak self] in
            while ContinuousClock.now < deadline {
                try? await Task.sleep(for: Self.checkInterval)
                guard !Task.isCancelled, let self, let hold = self.hold, hold.isWaiting else { break }
                if hold.fieldHasKeys { return giveKeys() }
            }
            if !Task.isCancelled { self?.hold = nil }
        }
    }

    /// The menu of a sidebar row opens. An open menu takes the keys itself,
    /// so the app sees only those around the click that picks an item.
    func menuOpened() {
        menu = Menu(opened: ProcessInfo.processInfo.systemUptime)
    }

    /// The menu closed. Its item acts after this call, so the keys wait one
    /// turn for a rename. With no rename, they go to their own window.
    func menuClosed() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let menu else { return }
            self.menu = nil
            for event in menu.events where router?.dispatch(event) != true {
                event.window?.sendEvent(event)
            }
        }
    }

    func handle(_ event: NSEvent) -> KeyDisposition {
        if let menu, !event.modifierFlags.contains(.command), lastClick() > menu.opened {
            self.menu?.events.append(event)
            return .handled
        }
        // The window became key at the request, so an event can still name
        // the window that was key before.
        guard let window = hold?.window, event.window === window || NSApp.keyWindow === window,
              !event.modifierFlags.contains(.command)
        else { return .passThrough }
        hold?.events.append(event)
        return .handled
    }

    /// Sends the kept events again, in their order, to the other responders
    /// and then to the window. Return and Escape end the
    /// rename, and what the user typed after them goes: a pane must not get it.
    private func giveKeys() {
        guard let hold, let window = hold.window else { return }
        self.hold = nil
        for event in hold.events {
            guard hold.fieldHasKeys else { return }
            if router?.dispatch(event) != true { window.sendEvent(event) }
        }
    }

    /// The text field that has the keys of `window`.
    private static func field(in window: NSWindow?) -> AnyObject? {
        guard let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor else { return nil }
        return editor.delegate
    }
}
