import AppKit
@testable import Macterm
import Testing

@MainActor
struct UntrustedURLAlertTests {
    /// The text box of an alert opens at its first line, and the keys scroll
    /// it (issue 1310). AppKit gives the first key view of a shown alert the
    /// keys, and scrolls to the center of that view. The test shows the
    /// alert's window, with no alpha and off the screen, and reads where
    /// AppKit leaves the box.
    @Test
    func the_text_box_opens_at_the_top_and_scrolls_with_the_keys() throws {
        let text = (1 ... 200).map { "line \($0)" }.joined(separator: "\n")
        let alert = ClipboardDialog.alert(for: .init(kind: .paste, text: text))
        let box = try #require(alert.accessoryView as? NSScrollView)
        let textView = try #require(box.documentView as? NSTextView)
        #expect(textView.frame.height > box.contentSize.height * 4)

        alert.layout()
        let window = alert.window
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        // The scroll is an animation of AppKit after the window shows.
        RunLoop.main.run(until: Date().addingTimeInterval(1))

        #expect(window.firstResponder === textView)
        #expect(box.contentView.bounds.minY == 0)

        // The keys scroll the text.
        let pageDownKey = try String(#require(UnicodeScalar(NSPageDownFunctionKey)))
        let pageDown = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: pageDownKey,
            charactersIgnoringModifiers: pageDownKey,
            isARepeat: false,
            keyCode: 121
        ))
        window.sendEvent(pageDown)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        #expect(box.contentView.bounds.minY > 0)
    }
}
