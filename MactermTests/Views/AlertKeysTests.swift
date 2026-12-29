import AppKit
@testable import Macterm
import Testing

/// The keys of the alerts with a text box (issue 1310). The test host has
/// keyboard navigation off, so the focus rules are checked with
/// `buttonsTakeFocus` set, and `focus` and `focused` stand in for the
/// first responder. Only the VM shows what AppKit does with real keys.
@MainActor
struct AlertKeysTests {
    struct Case: CustomTestStringConvertible {
        var name: String
        /// The keys of the alert, as the app makes them.
        var make: @MainActor () -> AlertKeys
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
            make: { clipboard(.read) },
            onReturn: "Deny", onEscape: "Deny", safe: "Deny"
        ),
        Case(
            name: "clipboard write",
            make: { clipboard(.write) },
            onReturn: "Deny", onEscape: "Deny", safe: "Deny"
        ),
        Case(
            name: "paste",
            make: { clipboard(.paste) },
            onReturn: "Paste", onEscape: "Cancel", safe: "Cancel"
        ),
        Case(
            name: "link confirmation",
            make: { link(UntrustedURLAlert.confirmation(handler: nil, displayString: "myapp://open")) },
            onReturn: "Cancel", onEscape: "Cancel", safe: "Cancel"
        ),
        Case(
            name: "blocked link",
            make: { link(UntrustedURLAlert.block(reason: .malformedURL, displayString: "javascript:alert(1)")) },
            onReturn: "OK", onEscape: "OK", safe: "OK"
        ),
    ]

    static func link(_ alert: NSAlert) -> AlertKeys {
        UntrustedURLAlert.keys(of: alert)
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
    /// on, the safe button is the first focus, and every button can still
    /// take the focus.
    @Test(arguments: cases)
    func the_safe_button_has_the_first_focus(_ testCase: Case) {
        let (keys, _) = Self.keys(testCase)
        let alert = keys.alert
        keys.buttonsTakeFocus = { true }
        keys.start()
        defer { keys.stop() }
        #expect(keys.safe.title == testCase.safe)
        #expect(alert.window.initialFirstResponder === keys.safe)
        #expect(alert.buttons.allSatisfy { !$0.refusesFirstResponder })
    }

    /// With keyboard navigation on, Tab and Shift-Tab move the focus from
    /// one button to the other, round, and never into the text box. AppKit
    /// does not get the key.
    @Test(arguments: cases)
    func tab_moves_the_focus_through_the_buttons_only(_ testCase: Case) throws {
        let (keys, _) = Self.keys(testCase)
        let alert = keys.alert
        let titles = alert.buttons.map(\.title)
        #expect(titles.count == 2)
        let other = try #require(titles.first { $0 != testCase.safe })
        keys.buttonsTakeFocus = { true }
        var focused: [String] = []
        keys.focus = { button in
            focused.append(button.title)
            keys.focused = { button }
        }
        Self.show(alert)
        defer { alert.window.orderOut(nil) }

        // The text box has the keys before the alert shows. Tab goes to the
        // safe button, then round the buttons.
        let box = try #require(alert.accessoryView as? NSScrollView)
        #expect(alert.window.firstResponder === box.documentView)
        for _ in 0 ..< 3 {
            #expect(try keys.filter(Self.key(48, "\t", in: alert.window)) == nil)
        }
        #expect(try keys.filter(Self.key(48, "\u{19}", in: alert.window, flags: .shift)) == nil)
        #expect(focused == [testCase.safe, other, testCase.safe, other])

        // From the box, Shift-Tab goes to the other button.
        keys.focused = { box.documentView }
        #expect(try keys.filter(Self.key(48, "\u{19}", in: alert.window, flags: .shift)) == nil)
        #expect(focused.last == other)
    }

    /// While a button has the focus, Page Down and End scroll a long text,
    /// and Home goes back to its start. While the box has the keys, they
    /// are the box's.
    @Test
    func the_page_keys_scroll_the_box_from_a_button() throws {
        let text = (1 ... 200).map { "line \($0)" }.joined(separator: "\n")
        let question = ClipboardQuestion(kind: .paste, text: text)
        let keys = ClipboardDialog.keys(of: ClipboardDialog.alert(for: question), for: question)
        let alert = keys.alert
        Self.show(alert)
        defer { alert.window.orderOut(nil) }
        let box = try #require(alert.accessoryView as? NSScrollView)
        let top = box.contentView.bounds.minY

        let pageDown = try Self.key(121, "\u{F72D}", in: alert.window)
        #expect(keys.filter(pageDown) === pageDown)
        #expect(box.contentView.bounds.minY == top)

        keys.focused = { keys.safe }
        #expect(keys.filter(pageDown) == nil)
        #expect(box.contentView.bounds.minY > top)
        #expect(try keys.filter(Self.key(119, "\u{F72B}", in: alert.window)) == nil)
        let end = box.contentView.bounds.minY
        #expect(end > top)
        #expect(try keys.filter(Self.key(115, "\u{F729}", in: alert.window)) == nil)
        #expect(box.contentView.bounds.minY == top)
    }

    /// Tab with Control, Option or Command stays AppKit's.
    @Test
    func tab_with_a_modifier_passes() throws {
        let (keys, _) = Self.keys(Self.cases[0])
        let alert = keys.alert
        var focused: [String] = []
        keys.focus = { focused.append($0.title) }
        keys.buttonsTakeFocus = { true }
        Self.show(alert)
        defer { alert.window.orderOut(nil) }

        for flag: NSEvent.ModifierFlags in [.control, .option, .command] {
            let event = try Self.key(48, "\t", in: alert.window, flags: flag)
            #expect(keys.filter(event) === event)
        }
        #expect(focused.isEmpty)
    }

    /// With keyboard navigation off, Tab and Shift-Tab do nothing, and the
    /// text box keeps the keys, so Command-A still selects the whole text
    /// (issue 1353). So does Tab with Control or Option. A key that the
    /// handler passes goes to the window, as AppKit sends it: AppKit's Tab
    /// gave the window the focus.
    @Test(arguments: cases)
    func with_navigation_off_tab_keeps_the_keys_in_the_box(_ testCase: Case) throws {
        let (keys, _) = Self.keys(testCase)
        let alert = keys.alert
        keys.buttonsTakeFocus = { false }
        Self.show(alert)
        defer { alert.window.orderOut(nil) }
        let box = try #require((alert.accessoryView as? NSScrollView)?.documentView as? NSTextView)

        for _ in 0 ..< 2 {
            let tabs: [(String, NSEvent.ModifierFlags)] = [
                ("\t", []), ("\u{19}", .shift), ("\t", .control), ("\u{19}", [.control, .shift]), ("\t", .option),
            ]
            for (characters, flags) in tabs {
                let event = try Self.key(48, characters, in: alert.window, flags: flags)
                if let passed = keys.filter(event) { alert.window.sendEvent(passed) }
            }
        }
        #expect(alert.window.firstResponder === box)
        #expect(alert.window.firstResponder?.tryToPerform(#selector(NSText.selectAll(_:)), with: nil) == true)
        #expect(box.selectedRange() == NSRange(location: 0, length: (box.string as NSString).length))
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
