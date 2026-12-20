import Foundation
@testable import Macterm
import Testing

/// The rules of use of a scratch tab, with a fake clock.
struct ScratchTabUseTests {
    private typealias Tab = ScratchTabUse.Tab

    private let start = Date(timeIntervalSince1970: 1_000_000)
    private let a = UUID()
    private let b = UUID()
    private let c = UUID()
    private let hour: TimeInterval = 3600

    private func tab(
        _ id: UUID,
        shown: Bool = false,
        activity: ScratchTabUse.Activity = .idle,
        title: String? = nil,
        panes: [UUID] = [],
        ratios: [Double] = []
    ) -> Tab {
        Tab(id: id, isShown: shown, activity: activity, content: .init(title: title, panes: panes, ratios: ratios))
    }

    @Test
    func a_tab_with_no_record_starts_its_time_at_the_first_look() {
        var use = ScratchTabUse()
        use.observe([tab(a)], now: start)
        #expect(use.unusedSince == [a: start])
        #expect(use.expired(after: 3 * hour, now: start + 3 * hour - 1).isEmpty)
        #expect(use.expired(after: 3 * hour, now: start + 3 * hour) == [a])
    }

    @Test
    func a_look_with_no_change_keeps_the_time() {
        var use = ScratchTabUse()
        use.observe([tab(a)], now: start)
        use.observe([tab(a)], now: start + hour)
        #expect(use.unusedSince == [a: start])
    }

    @Test
    func a_shown_tab_is_in_use_and_starts_its_time_when_it_hides() {
        var use = ScratchTabUse(unusedSince: [a: start - 100 * hour])
        use.observe([tab(a, shown: true)], now: start)
        #expect(use.unusedSince.isEmpty)
        use.observe([tab(a)], now: start + hour)
        #expect(use.unusedSince == [a: start + hour])
    }

    @Test
    func a_running_program_holds_the_tab_and_its_end_starts_the_time() {
        var use = ScratchTabUse(unusedSince: [a: start - 100 * hour])
        use.observe([tab(a, activity: .running)], now: start)
        #expect(use.expired(after: 3 * hour, now: start).isEmpty)
        #expect(use.unusedSince.isEmpty)
        use.observe([tab(a)], now: start + hour)
        #expect(use.unusedSince == [a: start + hour])
    }

    @Test
    func a_tab_that_does_not_report_keeps_its_time() {
        var use = ScratchTabUse(unusedSince: [a: start - hour])
        use.observe([tab(a, activity: .unknown)], now: start)
        #expect(use.unusedSince == [a: start - hour])
    }

    @Test
    func a_new_title_a_split_and_a_resize_start_the_time_again() {
        let pane = UUID()
        var use = ScratchTabUse()
        use.observe([tab(a, panes: [pane])], now: start)
        use.observe([tab(a, title: "logs", panes: [pane])], now: start + 1)
        #expect(use.unusedSince[a] == start + 1)
        use.observe([tab(a, title: "logs", panes: [pane, UUID()], ratios: [0.5])], now: start + 2)
        #expect(use.unusedSince[a] == start + 2)
        use.observe([tab(a, title: "logs", panes: [pane], ratios: [0.7])], now: start + 3)
        #expect(use.unusedSince[a] == start + 3)
    }

    @Test
    func a_drag_in_the_list_is_a_use_of_the_dragged_tab_only() {
        var use = ScratchTabUse()
        use.observe([tab(a), tab(b), tab(c)], now: start)
        use.observe([tab(b), tab(c), tab(a)], now: start + hour)
        #expect(use.unusedSince == [a: start + hour, b: start, c: start])
    }

    @Test
    func a_tab_that_leaves_loses_its_record_and_starts_again_when_it_comes_back() {
        var use = ScratchTabUse()
        use.observe([tab(a), tab(b)], now: start)
        use.observe([tab(b)], now: start + hour)
        #expect(use.unusedSince == [b: start])
        use.observe([tab(a), tab(b)], now: start + 2 * hour)
        #expect(use.unusedSince == [a: start + 2 * hour, b: start])
    }

    @Test
    func an_action_starts_the_time_again_only_for_an_unused_tab() {
        var use = ScratchTabUse()
        use.observe([tab(a), tab(b, shown: true)], now: start)
        use.restart(a, now: start + hour)
        use.restart(b, now: start + hour)
        #expect(use.unusedSince == [a: start + hour])
    }

    @Test
    func a_clock_that_went_back_does_not_make_the_time_longer() {
        var use = ScratchTabUse(unusedSince: [a: start + 50 * hour])
        use.observe([tab(a)], now: start)
        #expect(use.unusedSince == [a: start])
    }

    @Test
    func the_next_expiry_is_the_first_one_that_did_not_pass() {
        let use = ScratchTabUse(unusedSince: [a: start - 4 * hour, b: start - hour, c: start])
        #expect(use.nextExpiry(after: 3 * hour, now: start) == start + 2 * hour)
        #expect(use.nextExpiry(after: hour / 2, now: start) == start + hour / 2)
        #expect(ScratchTabUse().nextExpiry(after: hour, now: start) == nil)
    }

    @Test
    func moved_names_the_tab_that_a_reorder_moved() {
        #expect(ScratchTabUse.moved(from: [a, b, c], to: [a, b, c]).isEmpty)
        #expect(ScratchTabUse.moved(from: [a, b, c], to: [c, a, b]) == [c])
        #expect(ScratchTabUse.moved(from: [a, b], to: [b, a]) == [a, b])
        // A tab that came or went moved no other tab.
        #expect(ScratchTabUse.moved(from: [a, b, c], to: [a, c]).isEmpty)
        #expect(ScratchTabUse.moved(from: [a, c], to: [b, a, c]).isEmpty)
        let d = UUID()
        #expect(ScratchTabUse.moved(from: [a, b, c, d], to: [d, c, b, a]) == [a, b, c, d])
    }
}
