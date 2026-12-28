import AppKit

/// The keys of an alert with a text box, while it shows (issue 1310).
///
/// - **The first focus is on the safe button.** With keyboard navigation on,
///   AppKit gives the focus to the first button that is not the default
///   button. In the clipboard read and write alerts that is Allow, and one
///   Space allowed a program. Until the user moves the focus (Tab or a
///   click), each key first puts the focus back on the safe button, so a
///   key that the user types as the alert comes up never presses another
///   button.
/// - **Return presses the default button.** The text box has the keys, and
///   it took the first Return, so the first Return did nothing.
/// - **Escape presses the button with the Escape key, else the safe
///   button.** NSAlert gives Escape only to a button that has the title
///   Cancel and is not the default button, so Escape did not close the read
///   and write alerts.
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
    /// The user moved the focus with Tab or a click.
    private var focusMoved = false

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
        if buttonsTakeFocus() { alert.window.initialFirstResponder = safe }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            self?.handle(event) ?? event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Acts on an event of the alert's window. It returns nil for an event
    /// that it used.
    func handle(_ event: NSEvent) -> NSEvent? {
        guard event.window === alert.window else { return event }
        guard event.type == .keyDown else {
            focusMoved = true
            return event
        }
        switch Key(event) {
        case .return:
            press(defaultButton)
            return nil
        case .escape:
            press(escapeButton)
            return nil
        case .tab:
            focusMoved = true
            return event
        case .other:
            if let button = focusTarget(firstResponder: alert.window.firstResponder) {
                alert.window.makeFirstResponder(button)
            }
            return event
        }
    }

    /// The button that must get the focus before a key acts: the safe
    /// button, while another button has the focus that AppKit gave it.
    func focusTarget(firstResponder: NSResponder?) -> NSButton? {
        guard !focusMoved, buttonsTakeFocus() else { return nil }
        guard let button = firstResponder as? NSButton, button !== safe else { return nil }
        return safe
    }

    enum Key {
        case `return`
        case escape
        case tab
        case other

        init(_ event: NSEvent) {
            switch event.keyCode {
            case 36,
                 76: self = .return
            case 53: self = .escape
            case 48: self = .tab
            default: self = .other
            }
        }
    }
}
