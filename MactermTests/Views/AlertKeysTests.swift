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
        /// The keys of the alert, as the app makes them.
        var make: @MainActor () -> AlertKeys
        /// The titles of the buttons that Return and Escape press, of the
        /// safe button, and of the buttons that no key presses.
        var onReturn: String
        var onEscape: String
        var safe: String
        var guarded: [String]
        var testDescription: String { name }
    }

    nonisolated static let cases: [Case] = [
        Case(
            name: "clipboard read",
            make: { clipboard(.read) },
            onReturn: "Deny", onEscape: "Deny", safe: "Deny", guarded: ["Allow"]
        ),
        Case(
            name: "clipboard write",
            make: { clipboard(.write) },
            onReturn: "Deny", onEscape: "Deny", safe: "Deny", guarded: ["Allow"]
        ),
        Case(
            name: "paste",
            make: { clipboard(.paste) },
            onReturn: "Paste", onEscape: "Cancel", safe: "Cancel", guarded: []
        ),
        Case(
            name: "link confirmation",
            make: { link(UntrustedURLAlert.confirmation(handler: nil, displayString: "myapp://open"), opens: true) },
            onReturn: "Cancel", onEscape: "Cancel", safe: "Cancel", guarded: ["Open Link"]
        ),
        Case(
            name: "blocked link",
            make: { link(UntrustedURLAlert.block(reason: .malformedURL, displayString: "javascript:alert(1)"), opens: false) },
            onReturn: "OK", onEscape: "OK", safe: "OK", guarded: []
        ),
    ]

    static func link(_ alert: NSAlert, opens: Bool) -> AlertKeys {
        UntrustedURLAlert.keys(of: alert, opens: opens)
    }

    static func clipboard(_ kind: ClipboardQuestion.Kind) -> AlertKeys {
        let question = ClipboardQuestion(kind: kind, text: "echo hello")
        return ClipboardDialog.keys(of: ClipboardDialog.alert(for: question), for: question)
    }

    /// The keys of a case, as the app makes them, with a recorder for the
    /// presses.
    static func keys(_ testCase: Case) -> (AlertKeys, Presses) {
        let keys = testCase.make()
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

    static func key(
        _ keyCode: UInt16,
        _ characters: String,
        in window: NSWindow?,
        flags: NSEvent.ModifierFlags = [],
        isARepeat: Bool = false
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window?.windowNumber ?? 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: isARepeat,
            keyCode: keyCode
        ))
    }

    /// The first Return presses the default button, also while the text box
    /// has the keys. The handler of the event monitor uses the key, so the
    /// text box does not get it.
    @Test(arguments: cases)
    func return_presses_the_default_button(_ testCase: Case) throws {
        let (keys, presses) = Self.keys(testCase)
        let alert = keys.alert
        Self.show(alert)
        defer { alert.window.orderOut(nil) }

        #expect(try keys.filter(Self.key(36, "\r", in: alert.window)) == nil)
        #expect(try keys.filter(Self.key(76, "\u{3}", in: alert.window)) == nil)
        #expect(presses.titles == [testCase.onReturn, testCase.onReturn])
    }

    /// A held Return, or a Return with a modifier, presses nothing, and the
    /// text box does not get it.
    @Test(arguments: cases)
    func a_repeated_or_modified_return_presses_nothing(_ testCase: Case) throws {
        let (keys, presses) = Self.keys(testCase)
        let alert = keys.alert
        Self.show(alert)
        defer { alert.window.orderOut(nil) }

        #expect(try keys.filter(Self.key(36, "\r", in: alert.window, isARepeat: true)) == nil)
        for flag: NSEvent.ModifierFlags in [.command, .option, .control, .shift] {
            #expect(try keys.filter(Self.key(36, "\r", in: alert.window, flags: flag)) == nil)
        }
        #expect(presses.titles.isEmpty)
    }

    /// Escape denies a program and cancels a paste or a link.
    @Test(arguments: cases)
    func escape_presses_the_safe_button(_ testCase: Case) throws {
        let (keys, presses) = Self.keys(testCase)
        let alert = keys.alert
        Self.show(alert)
        defer { alert.window.orderOut(nil) }

        #expect(try keys.filter(Self.key(53, "\u{1b}", in: alert.window)) == nil)
        #expect(presses.titles == [testCase.onEscape])
    }

    /// The app gives each alert its safe button. With keyboard navigation
    /// on, the safe button is the first focus, and Allow and Open Link refuse
    /// the focus, so no key presses them. A paste guards nothing.
    @Test(arguments: cases)
    func no_key_reaches_a_guarded_button(_ testCase: Case) {
        let (keys, _) = Self.keys(testCase)
        let alert = keys.alert
        keys.buttonsTakeFocus = { true }
        keys.start()
        defer { keys.stop() }
        #expect(keys.safe.title == testCase.safe)
        #expect(alert.window.initialFirstResponder === keys.safe)
        #expect(alert.buttons.filter(\.refusesFirstResponder).map(\.title) == testCase.guarded)
    }

    /// With keyboard navigation off, no button takes the first focus, and
    /// the text box keeps the keys.
    @Test
    func with_navigation_off_the_text_box_keeps_the_keys() throws {
        let testCase = Self.cases[0]
        let (keys, _) = Self.keys(testCase)
        let alert = keys.alert
        keys.buttonsTakeFocus = { false }
        keys.start()
        defer { keys.stop() }
        Self.show(alert)
        defer { alert.window.orderOut(nil) }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        let box = try #require(alert.accessoryView as? NSScrollView)
        #expect(alert.window.initialFirstResponder !== keys.safe)
        #expect(alert.window.firstResponder === box.documentView)
    }

    /// The keys of another window are not the alert's.
    @Test
    func the_keys_of_another_window_pass() throws {
        let testCase = Self.cases[0]
        let (keys, presses) = Self.keys(testCase)
        let alert = keys.alert
        let event = try Self.key(53, "\u{1b}", in: nil)
        #expect(keys.filter(event) === event)
        #expect(presses.titles.isEmpty)
    }
}
