import AppKit
@testable import Macterm
import Testing

/// The view of `appKitHelp` carries the tooltip and takes no clicks.
@MainActor
struct AppKitHelpTests {
    @Test
    func the_text_is_the_tooltip() {
        let view = AppKitHelpView()
        view.help = "/Users/admin"
        #expect(view.toolTip == "/Users/admin")
    }

    @Test
    func an_empty_text_shows_no_tooltip() {
        let view = AppKitHelpView()
        view.help = "/Users/admin"
        view.help = ""
        #expect(view.toolTip == nil)
    }

    /// A click on the text goes to the view under it: a text selection or a
    /// button keeps working.
    @Test
    func a_click_goes_to_the_view_under_it() {
        let view = AppKitHelpView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        #expect(view.hitTest(NSPoint(x: 10, y: 10)) == nil)
    }

    @Test
    func voiceover_does_not_read_the_view() {
        #expect(!AppKitHelpView().isAccessibilityElement())
    }
}
