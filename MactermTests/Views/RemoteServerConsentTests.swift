@testable import Macterm
import Testing

@MainActor
struct RemoteServerConsentTests {
    /// Issue 1477: a line of the sheet broke after a slash of the path.
    @Test
    func the_path_of_the_server_has_no_place_for_a_line_break() {
        let text = RemoteServerConsent.text
        let path = "~/.local/share/macterm".map(String.init).joined(separator: "\u{2060}")
        #expect(text.hasSuffix("installs its server in \(path)."))
    }
}
