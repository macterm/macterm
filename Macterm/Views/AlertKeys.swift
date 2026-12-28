import AppKit

/// The keys of an alert with a text box, while it shows (issue 1310).
///
/// - **No key presses a button that allows or opens.** With keyboard
///   navigation on, AppKit gave the first focus to Allow, and one Space
///   allowed a program. Each button other than the safe button and the
///   default button now refuses the focus. The safe button has the first
///   focus. Tab then Space cannot press Allow or Open Link. A click can.
/// - **Return presses the default button.** The text box had the keys and
///   took the first Return. A shown alert also clears the Return key of its
///   default button. A repeated Return, or a Return with a modifier,
///   presses nothing, so a held key does not paste.
/// - **Escape presses the button with the Escape key, else the safe
///   button.** NSAlert gives Escape only to a button with the title Cancel,
///   so Escape did not close the read and write alerts.
///
/// The safe button wins over the keys of the text box: with keyboard
/// navigation on, Page Down scrolls the box only after the user gives it
/// the focus.
@MainActor
final class AlertKeys {
    let alert: NSAlert
    /// The button that does nothing harmful: Deny, Cancel or OK.
    let safe: NSButton
    /// Presses a button. A test records the press.
    var press: (NSButton) -> Void = { $0.performClick(nil) }
    /// Whether a button can have the focus: keyboard navigation is on.
    var buttonsTakeFocus: () -> Bool = { NSApp.isFullKeyboardAccessEnabled }
    private var monitor: Any?

    /// The button that Return presses, and the button that Escape presses.
    /// They are read before the alert shows: a shown alert clears the
    /// Return key of its default button.
    let defaultButton: NSButton
    let escapeButton: NSButton

    init(_ alert: NSAlert, safe: NSButton) {
        self.alert = alert
        self.safe = safe
        defaultButton = alert.buttons.first { $0.keyEquivalent == "\r" } ?? safe
        escapeButton = alert.buttons.first { $0.keyEquivalent == "\u{1b}" } ?? safe
    }

    /// Runs `alert` as a modal, with these keys. Make them before the alert
    /// shows.
    static func runModal(_ alert: NSAlert, safe: NSButton) -> NSApplication.ModalResponse {
        let keys = AlertKeys(alert, safe: safe)
        keys.start()
        defer { keys.stop() }
        return alert.runModal()
    }

    /// Shows `alert` as a sheet on `window`, with these keys.
    static func beginSheet(
        _ alert: NSAlert,
        for window: NSWindow,
        safe: NSButton,
        completion: @escaping (NSApplication.ModalResponse) -> Void
    ) {
        let keys = AlertKeys(alert, safe: safe)
        keys.start()
        alert.beginSheetModal(for: window) { response in
            keys.stop()
            completion(response)
        }
    }

    func start() {
        for button in alert.buttons where button !== safe && button !== defaultButton {
            button.refusesFirstResponder = true
        }
        // With keyboard navigation off, no button takes the focus, and the
        // text box keeps the keys (`AlertTextView`).
        if buttonsTakeFocus() { alert.window.initialFirstResponder = safe }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: filter)
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// The handler of the event monitor: nil for an event that it used, so
    /// that AppKit does not get it.
    lazy var filter: (NSEvent) -> NSEvent? = { [weak self] event in
        guard let self else { return event }
        return handle(event)
    }

    /// Acts on a key of the alert's window. It returns nil for a key that
    /// it used.
    func handle(_ event: NSEvent) -> NSEvent? {
        guard event.type == .keyDown, event.window === alert.window else { return event }
        switch Key(event) {
        case .return:
            let modified = !event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
            if !event.isARepeat, !modified { press(defaultButton) }
            return nil
        case .escape:
            press(escapeButton)
            return nil
        case .other:
            return event
        }
    }

    enum Key {
        case `return`
        case escape
        case other

        init(_ event: NSEvent) {
            switch event.keyCode {
            case 36,
                 76: self = .return
            case 53: self = .escape
            default: self = .other
            }
        }
    }
}
