@testable import Macterm
import Testing

@MainActor
struct RemoteServerConsentTests {
    /// Issue 1477: a line of the sheet broke after a slash of the path.
    @Test
    func the_path_of_the_server_has_no_place_for_a_line_break() {
        let text = RemoteServerConsent.text
        #expect(text.contains("~\u{2060}/\u{2060}.\u{2060}l"))
        #expect(!text.contains("~/"))
        #expect(text.replacingOccurrences(of: "\u{2060}", with: "").hasSuffix("installs its server in ~/.local/share/macterm."))
    }
}
