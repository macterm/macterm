import Foundation
@testable import Macterm
import Testing

struct TerminalReportTests {
    @Test(arguments: [
        "\u{1B}[I", "\u{1B}[O", "\u{1B}[<0;1;1M", "\u{1B}[?62;22c", "\u{1B}[?0u", "\u{1B}[>1;10;0c", "\u{1B}[12;4R",
        "\u{1B}[0n", "\u{1B}[8;24;80t", "\u{1B}]11;rgb:0000/0000/0000\u{1B}\\", "\u{1B}P>|ghostty\u{1B}\\", "\u{1B}[20;1$y",
    ])
    func a_reply_of_the_terminal_is_a_report(input: String) {
        #expect(TerminalReport.answers(Data(input.utf8)))
    }

    @Test(arguments: ["a", "\r", "\u{3}", "\u{1B}", "\u{1B}[A", "\u{1B}b", "\u{1B}]", "\u{1B}[200~ls\u{1B}[201~", "\u{1B}[97;1:3u"])
    func typed_input_and_a_key_release_are_not_reports(input: String) {
        #expect(!TerminalReport.answers(Data(input.utf8)))
    }

    @Test(arguments: ["\u{1B}[M !!", "\u{1B}[<0;1;1M", "\u{1B}[32;1;1M"])
    func a_mouse_report_is_the_users_input(input: String) {
        #expect(TerminalReport.isMouse(Data(input.utf8)))
    }

    @Test(arguments: ["\u{1B}[12;4R", "\u{1B}[I", "\u{1B}[?62;22c", "a"])
    func a_reply_is_not_a_mouse_report(input: String) {
        #expect(!TerminalReport.isMouse(Data(input.utf8)))
    }
}
