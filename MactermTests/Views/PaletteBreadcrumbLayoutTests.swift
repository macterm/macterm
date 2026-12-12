@testable import Macterm
import Testing

/// The breadcrumb's widths: the whole row at its ideal widths when it fits,
/// else ancestors with an icon collapse to it and the current pill takes
/// what is left.
@MainActor
struct PaletteBreadcrumbLayoutTests {
    typealias Item = PaletteBreadcrumbLayout.Item

    /// GitHub › #1150 Read a remote pane…: an ancestor with an icon, a
    /// chevron and the current pill.
    let github = Item(role: .collapsing, ideal: 120, smallest: 32)
    let chevron = Item(role: .fixed, ideal: 6, smallest: 6)
    let pull = Item(role: .current, ideal: 400, smallest: 40)

    @Test
    func a_row_that_fits_keeps_every_ideal_width() {
        let widths = PaletteBreadcrumbLayout.widths(of: [github, chevron, pull], in: 600, spacing: 6)
        #expect(widths == [120, 6, 400])
    }

    @Test
    func a_row_too_wide_collapses_the_ancestor_to_its_icon_and_the_current_pill_takes_the_rest() {
        // 120 + 6 + 400 + 12 is wider than 500: the ancestor is its icon
        // alone (32), and the current pill gets its ideal width.
        let widths = PaletteBreadcrumbLayout.widths(of: [github, chevron, pull], in: 500, spacing: 6)
        #expect(widths == [32, 6, 400])
    }

    @Test
    func a_current_pill_still_too_long_gets_what_is_left_and_truncates() {
        let widths = PaletteBreadcrumbLayout.widths(of: [github, chevron, pull], in: 300, spacing: 6)
        #expect(widths == [32, 6, 300 - 12 - 32 - 6])
    }

    @Test
    func every_ancestor_with_an_icon_collapses_not_only_the_first() {
        let k8s = Item(role: .collapsing, ideal: 100, smallest: 32)
        let pods = Item(role: .collapsing, ideal: 70, smallest: 32)
        let pod = Item(role: .current, ideal: 300, smallest: 40)
        let widths = PaletteBreadcrumbLayout.widths(of: [k8s, chevron, pods, chevron, pod], in: 450, spacing: 6)
        #expect(widths == [32, 6, 32, 6, 300])
    }

    @Test
    func an_ancestor_with_no_icon_keeps_its_title_before_the_current_pill_grows() {
        // Its smallest form is an empty capsule, so it gets its title (100)
        // first; the current pill gets the rest: 320 - 24 - 32 - 6 - 6 - 100.
        let rename = Item(role: .shrinking, ideal: 100, smallest: 20)
        let current = Item(role: .current, ideal: 400, smallest: 40)
        let widths = PaletteBreadcrumbLayout.widths(of: [github, chevron, rename, chevron, current], in: 320, spacing: 6)
        #expect(widths == [32, 6, 100, 6, 152])
    }

    @Test
    func an_ancestor_with_no_icon_truncates_only_when_the_row_has_no_room() {
        // 160 - 24 - 32 - 6 - 6 - 40 (the current pill's smallest) = 52.
        let rename = Item(role: .shrinking, ideal: 100, smallest: 20)
        let current = Item(role: .current, ideal: 400, smallest: 40)
        let widths = PaletteBreadcrumbLayout.widths(of: [github, chevron, rename, chevron, current], in: 160, spacing: 6)
        #expect(widths == [32, 6, 52, 6, 40])
    }
}
