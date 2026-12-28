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
        let alert = testCase.make()
        let (keys, presses) = try Self.keys(alert, testCase)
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
        let alert = testCase.make()
        let (keys, presses) = try Self.keys(alert, testCase)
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
        let alert = testCase.make()
        let (keys, presses) = try Self.keys(alert, testCase)
        Self.show(alert)
        defer { alert.window.orderOut(nil) }

        #expect(try keys.filter(Self.key(53, "\u{1b}", in: alert.window)) == nil)
        #expect(presses.titles == [testCase.onEscape])
    }

    /// With keyboard navigation on, the safe button has the first focus,
    /// and no key can give the focus to a button that allows or opens.
    @Test(arguments: cases)
    func no_key_reaches_a_button_that_allows(_ testCase: Case) throws {
        let alert = testCase.make()
        let (keys, presses) = try Self.keys(alert, testCase)
        keys.buttonsTakeFocus = { true }
        keys.start()
        defer { keys.stop() }
        #expect(alert.window.initialFirstResponder === keys.safe)
        #expect(!keys.safe.refusesFirstResponder)
        for button in alert.buttons where button !== keys.safe && button !== keys.defaultButton {
            #expect(button.refusesFirstResponder, "\(button.title)")
        }

        Self.show(alert)
        defer { alert.window.orderOut(nil) }
        let space = try Self.key(49, " ", in: alert.window)
        let tab = try Self.key(48, "\t", in: alert.window)
        #expect(keys.filter(space) === space)
        #expect(keys.filter(tab) === tab)
        #expect(presses.titles.isEmpty)
    }

    /// With keyboard navigation off, no button takes the first focus, and
    /// the text box keeps the keys.
    @Test
    func with_navigation_off_the_text_box_keeps_the_keys() throws {
        let testCase = Self.cases[0]
        let alert = testCase.make()
        let (keys, _) = try Self.keys(alert, testCase)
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
        let alert = testCase.make()
        let (keys, presses) = try Self.keys(alert, testCase)
        let event = try Self.key(53, "\u{1b}", in: nil)
        #expect(keys.filter(event) === event)
        #expect(presses.titles.isEmpty)
    }

    /// The link alerts give `AlertKeys` the button that opens nothing.
    @Test
    func the_link_alerts_have_a_safe_button() {
        let confirmation = UntrustedURLAlert.confirmation(handler: nil, displayString: "myapp://open")
        #expect(UntrustedURLAlert.safeButton(of: confirmation).title == "Cancel")
        let block = UntrustedURLAlert.block(reason: .malformedURL, displayString: "javascript:alert(1)")
        #expect(UntrustedURLAlert.safeButton(of: block).title == "OK")
    }
}
