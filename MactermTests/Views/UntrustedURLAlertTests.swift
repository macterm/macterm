import AppKit
@testable import Macterm
import Testing

@MainActor
struct UntrustedURLAlertTests {
    /// The text box of an alert opens at its first line (issue 1310). A
    /// shown window gives the text view the keys, and AppKit scrolls to its
    /// cursor, so the test shows the alert's window off the screen.
    @Test
    func the_text_box_opens_at_the_top() throws {
        let text = (1 ... 200).map { "line \($0)" }.joined(separator: "\n")
        let alert = ClipboardDialog.alert(for: .init(kind: .paste, text: text))
        let box = try #require(alert.accessoryView as? NSScrollView)
        let textView = try #require(box.documentView as? NSTextView)
        #expect(textView.frame.height > box.contentSize.height * 4)

        alert.layout()
        alert.window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        alert.window.orderFront(nil)
        defer { alert.window.orderOut(nil) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        textView.scrollRangeToVisible(textView.selectedRange())

        #expect(textView.selectedRange() == NSRange(location: 0, length: 0))
        #expect(box.contentView.bounds.minY == 0)
    }
}
