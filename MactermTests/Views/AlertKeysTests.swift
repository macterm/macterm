import AppKit
@testable import Macterm
import Testing

/// The keys of the alerts with a text box (issue 1310). The test host has
/// keyboard navigation off, so the focus rule is checked with
/// `buttonsTakeFocus` set. Only the VM shows what AppKit does with real keys.
@MainActor
struct AlertKeysTests {
    struct Case: CustomTestStringConvertible {
        var name: String
        var make: @MainActor () -> NSAlert
        /// The titles of the buttons that Return and Escape press, and of
        /// the safe button.
        var onReturn: String
        var onEscape: String
        var safe: String
        var testDescription: String { name }
    }

    nonisolated static let cases: [Case] = [
        Case(
            name: "clipboard read",
            make: { ClipboardDialog.alert(for: .init(kind: .read, text: "token")) },
            onReturn: "Deny", onEscape: "Deny", safe: "Deny"
        ),
        Case(
            name: "clipboard write",
            make: { ClipboardDialog.alert(for: .init(kind: .write, text: "new")) },
            onReturn: "Deny", onEscape: "Deny", safe: "Deny"
        ),
        Case(
            name: "paste",
            make: { ClipboardDialog.alert(for: .init(kind: .paste, text: "echo hello")) },
            onReturn: "Paste", onEscape: "Cancel", safe: "Cancel"
        ),
        Case(
            name: "link confirmation",
            make: { UntrustedURLAlert.confirmation(handler: nil, displayString: "myapp://open") },
            onReturn: "Cancel", onEscape: "Cancel", safe: "Cancel"
        ),
        Case(
            name: "blocked link",
            make: { UntrustedURLAlert.block(reason: .malformedURL, displayString: "javascript:alert(1)") },
            onReturn: "OK", onEscape: "OK", safe: "OK"
        ),
    ]

    /// The keys of `alert`, with its safe button as the app gives it, and
    /// the titles of the buttons that it presses.
    static func keys(_ alert: NSAlert, _ testCase: Case) throws -> (AlertKeys, Presses) {
        let safe = try #require(alert.buttons.first { $0.title == testCase.safe })
        let keys = AlertKeys(alert, safe: safe)
        let presses = Presses()
        keys.press = { presses.titles.append($0.title) }
        return (keys, presses)
    }

    final class Presses {
        var titles: [String] = []
    }

    /// Shows the window of `alert` with no alpha and off the screen, so an
    /// event can name it.
    static func show(_ alert: NSAlert) {
        alert.layout()
        let window = alert.window
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFront(nil)
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    }

    static func key(_ keyCode: UInt16, _ characters: String, in window: NSWindow?) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window?.windowNumber ?? 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ))
    }

    /// The first Return presses the default button, also while the text box
    /// has the keys, and the text box does not get it.
    @Test(arguments: cases)
    func return_presses_the_default_button(_ testCase: Case) throws {
        let alert = testCase.make()
        let (keys, presses) = try Self.keys(alert, testCase)
        Self.show(alert)
        defer { alert.window.orderOut(nil) }

        #expect(try keys.handle(Self.key(36, "\r", in: alert.window)) == nil)
        #expect(try keys.handle(Self.key(76, "\u{3}", in: alert.window)) == nil)
        #expect(presses.titles == [testCase.onReturn, testCase.onReturn])
    }

    /// Escape denies a program and cancels a paste or a link.
    @Test(arguments: cases)
    func escape_presses_the_safe_button(_ testCase: Case) throws {
        let alert = testCase.make()
        let (keys, presses) = try Self.keys(alert, testCase)
        Self.show(alert)
        defer { alert.window.orderOut(nil) }

        #expect(try keys.handle(Self.key(53, "\u{1b}", in: alert.window)) == nil)
        #expect(presses.titles == [testCase.onEscape])
    }

    /// With keyboard navigation on, the safe button has the first focus,
    /// and a key that comes while another button has the focus that AppKit
    /// gave it goes to the safe button. After a Tab, the user chose.
    @Test(arguments: cases)
    func the_first_focus_is_on_the_safe_button(_ testCase: Case) throws {
        let alert = testCase.make()
        let (keys, presses) = try Self.keys(alert, testCase)
        keys.buttonsTakeFocus = { true }
        keys.start()
        defer { keys.stop() }
        #expect(alert.window.initialFirstResponder === keys.safe)

        let other = try #require(alert.buttons.first { $0 !== keys.safe })
        #expect(keys.focusTarget(firstResponder: other) === keys.safe)
        #expect(keys.focusTarget(firstResponder: keys.safe) == nil)

        Self.show(alert)
        defer { alert.window.orderOut(nil) }
        let space = try Self.key(49, " ", in: alert.window)
        #expect(keys.handle(space) === space)
        #expect(try keys.handle(Self.key(48, "\t", in: alert.window)) != nil)
        #expect(keys.focusTarget(firstResponder: other) == nil)
        #expect(presses.titles.isEmpty)
    }

    /// With keyboard navigation off, no button takes the focus, and the
    /// text box keeps the keys.
    @Test
    func with_navigation_off_the_text_box_keeps_the_keys() throws {
        let testCase = Self.cases[0]
        let alert = testCase.make()
        let (keys, _) = try Self.keys(alert, testCase)
        keys.buttonsTakeFocus = { false }
        keys.start()
        defer { keys.stop() }
        let box = try #require(alert.accessoryView as? NSScrollView)
        #expect(alert.window.initialFirstResponder !== keys.safe)
        #expect(alert.window.firstResponder === box.documentView)
        #expect(keys.focusTarget(firstResponder: alert.buttons[1]) == nil)
    }

    /// A click is a choice of the user, as a Tab is.
    @Test
    func a_click_ends_the_focus_rule() throws {
        let testCase = Self.cases[0]
        let alert = testCase.make()
        let (keys, _) = try Self.keys(alert, testCase)
        keys.buttonsTakeFocus = { true }
        Self.show(alert)
        defer { alert.window.orderOut(nil) }
        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: alert.window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ))
        #expect(keys.handle(click) === click)
        #expect(keys.focusTarget(firstResponder: alert.buttons[1]) == nil)
    }

    /// The keys of another window are not the alert's.
    @Test
    func the_keys_of_another_window_pass() throws {
        let testCase = Self.cases[0]
        let alert = testCase.make()
        let (keys, presses) = try Self.keys(alert, testCase)
        let event = try Self.key(53, "\u{1b}", in: nil)
        #expect(keys.handle(event) === event)
        #expect(presses.titles.isEmpty)
    }

    /// The app gives the clipboard alerts the button that refuses as the
    /// safe button.
    @Test(arguments: [ClipboardQuestion.Kind.paste, .read, .write])
    func the_clipboard_alerts_refuse_with_their_safe_button(_ kind: ClipboardQuestion.Kind) {
        let question = ClipboardQuestion(kind: kind, text: "x")
        let alert = ClipboardDialog.alert(for: question)
        #expect(ClipboardDialog.denyButton(of: alert, for: question).title == question.denyTitle)
    }
}
