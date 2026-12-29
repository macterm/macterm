import Foundation
@testable import Macterm
import Testing

struct RemotePaneDriverTests {
    @Test
    func a_line_of_macterm_starts_on_a_line_of_its_own_and_ends_with_cr_lf() {
        #expect(RemotePaneDriver.paneText("box refuses.\nPress a key.") == "\r\nbox refuses.\r\nPress a key.\r\n")
    }

    @Test(arguments: [
        "a", "\r", "\u{3}", "\u{1B}", "\u{1B}[A", "\u{1B}OP", "\u{1B}[1;5C", "\u{1B}[3~", "\u{1B}[97;5u", "\u{1B}[200~ls\u{1B}[201~",
        // Option with one key.
        "\u{1B}[", "\u{1B}]", "\u{1B}P", "\u{1B}_", "é",
    ])
    func a_key_or_a_paste_is_typed(input: String) {
        #expect(RemotePaneDriver.isTyped(Data(input.utf8)))
    }

    @Test(arguments: [
        "", "\u{1B}[I", "\u{1B}[O", "\u{1B}[<35;10;5M", "\u{1B}[M !!", "\u{1B}[35;10;5M",
        "\u{1B}[?62;22c", "\u{1B}[>1;10;0c", "\u{1B}[?2026;2$y", "\u{1B}[12;40R", "\u{1B}[0n", "\u{1B}[8;24;80t",
        "\u{1B}[27;1:3u", "\u{1B}[1;1:3A", "\u{1B}]11;rgb:00/00/00\u{1B}\\", "\u{1B}P>|ghostty\u{1B}\\",
    ])
    func a_report_of_the_terminal_is_not_typed(input: String) {
        #expect(!RemotePaneDriver.isTyped(Data(input.utf8)))
    }
}
