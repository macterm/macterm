import AppKit

/// The keys of an alert with a text box, while it shows (issue 1310).
///
/// - **The safe button has the first focus.** With keyboard navigation on,
///   AppKit gave the first focus to Allow, and one Space allowed a program.
/// - **Tab and Shift-Tab move the focus through the buttons, in their
///   order, and never into the text box.** AppKit's Tab went into the box,
///   with no focus ring, and stayed there (UI review 1348). So Allow, Copy
///   Link and the other buttons were out of reach with Tab. A click still
///   gives the box the keys, and the next Tab goes to the safe button.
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
    /// Gives a button the focus. A test records it.
    var focus: (NSButton) -> Void = { $0.window?.makeFirstResponder($0) }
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

    /// Runs the alert as a modal, with these keys. Make them before the
    /// alert shows.
    func runModal() -> NSApplication.ModalResponse {
        start()
        defer { stop() }
        return alert.runModal()
    }

    /// Shows the alert as a sheet on `window`, with these keys.
    func beginSheet(for window: NSWindow, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        start()
        alert.beginSheetModal(for: window) { response in
            self.stop()
            completion(response)
        }
    }

    func start() {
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
            let modified = !event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
            if !event.isARepeat, !modified { press(defaultButton) }
            return nil
        case .escape:
            press(escapeButton)
            return nil
        case let .tab(backward):
            // With keyboard navigation off, no button takes the focus.
            guard buttonsTakeFocus(), let next = button(after: alert.window.firstResponder, backward: backward) else {
                return event
            }
            focus(next)
            return nil
        case .other:
            return event
        }
    }

    /// The button that Tab (or Shift-Tab, `backward`) moves the focus to
    /// from `responder`, in the order of `NSAlert.buttons`, round to the
    /// start. From the text box, Tab goes to the safe button, and Shift-Tab
    /// to the button before it.
    func button(after responder: NSResponder?, backward: Bool) -> NSButton? {
        let buttons = alert.buttons
        guard let safeIndex = buttons.firstIndex(where: { $0 === safe }) else { return nil }
        guard let index = buttons.firstIndex(where: { $0 === responder }) else {
            return backward ? buttons[(safeIndex + buttons.count - 1) % buttons.count] : safe
        }
        return buttons[(index + (backward ? buttons.count - 1 : 1)) % buttons.count]
    }

    enum Key: Equatable {
        case `return`
        case escape
        /// Tab, or Shift-Tab (`backward`). Tab with Command, Option or
        /// Control stays AppKit's.
        case tab(backward: Bool)
        case other

        init(_ event: NSEvent) {
            switch event.keyCode {
            case 36,
                 76: self = .return
            case 53: self = .escape
            case 48 where event.modifierFlags.isDisjoint(with: [.command, .option, .control]):
                self = .tab(backward: event.modifierFlags.contains(.shift))
            default: self = .other
            }
        }
    }
}
