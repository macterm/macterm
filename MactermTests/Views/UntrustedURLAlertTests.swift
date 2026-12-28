import AppKit
@testable import Macterm
import Testing

@MainActor
struct UntrustedURLAlertTests {
    /// The text box of an alert opens at its first line (issue 1310). AppKit
    /// gives the first key view of a shown alert the keys, and scrolls to the
    /// center of that view. The test shows the alert's window, with no alpha
    /// and off the screen, and reads where AppKit leaves the box.
    @Test
    func the_text_box_opens_at_the_top() throws {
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

        #expect(window.firstResponder !== textView)
        #expect(box.contentView.bounds.minY == 0)
    }

    /// A click still gives the text the keys, so a user can select and copy
    /// it.
    @Test
    func the_text_box_takes_the_keys_at_a_click() throws {
        let alert = ClipboardDialog.alert(for: .init(kind: .paste, text: "echo hello"))
        let box = try #require(alert.accessoryView as? NSScrollView)
        let textView = try #require(box.documentView as? NSTextView)
        #expect(!textView.canBecomeKeyView)
        #expect(textView.acceptsFirstResponder)
        #expect(textView.isSelectable)
    }
}
