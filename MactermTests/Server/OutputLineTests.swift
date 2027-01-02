import Foundation
@testable import Macterm
import Testing

struct OutputLineTests {
    @Test(arguments: [
        ("", false),
        ("Last login: Sat Jan  2\r\n", false),
        ("Update? [y/n] ", true),
        ("$ ", true),
        ("한글", true),
        ("50%\r", false),
        // Sequences that draw nothing.
        ("\r\n\u{1B}]2;title\u{07}", false),
        ("\r\n\u{1B}]7;file:///tmp\u{1B}\\", false),
        ("\r\n\u{1B}[?2004h\u{1B}[0m\u{1B}(B", false),
        ("\u{1B}[1mUpdate?\u{1B}[0m", true),
        // A snapshot ends with the place of the cursor.
        ("Last login\u{1B}[2;1H", false),
        ("Last login\u{1B}[2H", false),
        ("\r\n\u{1B}[3;4H", true),
        ("text\u{1B}[G", false),
    ])
    func the_line_has_text_only_when_the_cursor_is_after_it(output: String, hasText: Bool) {
        var whole = OutputLine()
        whole.add(Data(output.utf8))
        #expect(whole.hasText == hasText)
        // The output can be cut at any byte.
        var cut = OutputLine()
        for byte in Data(output.utf8) {
            cut.add(Data([byte]))
        }
        #expect(cut.hasText == hasText)
    }
}
