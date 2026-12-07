import Foundation
@testable import Macterm
import Testing

/// The accessory is hard while rows are under the footer and soft while none
/// are (ui-review 0809). This is the test of "rows under the footer".
@MainActor
struct SidebarFooterAccessoryTests {
    /// The rows are 500 pt high and the footer's inset is 72 pt.
    @available(macOS 26.0, *)
    private func under(_ visibleBottom: CGFloat) -> Bool {
        SidebarFooterAccessory.hasRowsUnder(documentHeight: 500, visibleBottom: visibleBottom, bottomInset: 72)
    }

    @Test
    @available(macOS 26.0, *)
    func rows_that_go_on_under_the_footer_are_under_it() {
        #expect(under(400))
        #expect(under(571))
    }

    @Test
    @available(macOS 26.0, *)
    func rows_scrolled_to_the_end_are_not_under_the_footer() {
        #expect(!under(572))
        // A fractional scroll position at the end.
        #expect(!under(571.6))
    }

    @Test
    @available(macOS 26.0, *)
    func rows_that_fit_above_the_footer_are_not_under_it() {
        #expect(!under(900))
    }
}
