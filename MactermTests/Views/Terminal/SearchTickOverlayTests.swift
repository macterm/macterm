import AppKit
@testable import Macterm
import Testing

/// The marks of the search matches on the scroll bar (issue 1185).
@MainActor
struct SearchTickOverlayTests {
    private let height: CGFloat = 800

    /// The most marks that a track can have: a gap is between two marks.
    private var maximumMarks: Int {
        Int(height / (SearchTickOverlay.tickHeight + 1)) + 1
    }

    private func makeOverlay() -> SearchTickOverlay {
        SearchTickOverlay(frame: NSRect(x: 0, y: 0, width: 16, height: height))
    }

    @Test(arguments: [1000, 10000, 30000, 1_000_000])
    func the_number_of_marks_has_a_limit(matches: Int) {
        // A match on each row, on each third row, and in groups with gaps.
        for spread in [1, 3, 1000] {
            let rows = (0 ..< matches).map { spread == 1000 ? $0 / 100 * 1000 : $0 * spread }
            let marks = SearchTickOverlay.marks(matchRows: rows, totalRows: rows[matches - 1] + 1, height: height)
            #expect(!marks.isEmpty)
            #expect(marks.count <= maximumMarks)
        }
    }

    @Test
    func a_match_on_each_row_is_one_mark_over_the_whole_track() {
        let marks = SearchTickOverlay.marks(matchRows: Array(0 ..< 30000), totalRows: 30000, height: height)
        #expect(marks == [0 ... 796])
    }

    @Test
    func each_match_is_in_a_mark_and_each_mark_starts_and_ends_at_a_match() {
        let rows = (0 ..< 500).map { $0 * $0 }
        let total = 250_000
        let marks = SearchTickOverlay.marks(matchRows: rows, totalRows: total, height: height)
        let steps = Set(rows.map { SearchTickOverlay.step(row: $0, totalRows: total, height: height) })
        #expect(steps.allSatisfy { step in marks.contains { $0.contains(step) } })
        #expect(marks.allSatisfy { steps.contains($0.lowerBound) && steps.contains($0.upperBound) })
        #expect(zip(marks, marks.dropFirst()).allSatisfy { $1.lowerBound - $0.upperBound > Int(SearchTickOverlay.tickHeight) })
    }

    @Test
    func matches_on_one_row_share_a_mark() {
        let marks = SearchTickOverlay.marks(matchRows: [0, 0, 0, 999], totalRows: 1000, height: height)
        #expect(marks == [0 ... 0, 796 ... 796])
    }

    @Test
    func nothing_to_mark_gives_no_marks() {
        #expect(SearchTickOverlay.marks(matchRows: [], totalRows: 10, height: height).isEmpty)
        #expect(SearchTickOverlay.marks(matchRows: [1], totalRows: 0, height: height).isEmpty)
        #expect(SearchTickOverlay.marks(matchRows: [1], totalRows: 10, height: 0).isEmpty)
    }

    /// A row that is not in the scrollback.
    @Test
    func rows_past_the_end_stay_on_the_track() {
        let marks = SearchTickOverlay.marks(matchRows: [5, 50, 5000], totalRows: 10, height: height)
        #expect(marks.last?.upperBound == 796)
    }

    @Test
    func the_last_tick_is_inside_a_track_with_a_fractional_height() {
        #expect(SearchTickOverlay.step(row: 999_999, totalRows: 1_000_000, height: 799.5) == 795)
    }

    @Test
    func an_update_makes_the_marks_at_the_next_layout() {
        let overlay = makeOverlay()
        overlay.update(SearchTicks(rows: [0, 999], selectedRow: 999, totalRows: 1000))
        #expect(overlay.marks.isEmpty)
        overlay.layoutSubtreeIfNeeded()
        #expect(overlay.marks == [0 ... 0, 796 ... 796])
        #expect(overlay.selectedStep == 796)
        overlay.update(SearchTicks(rows: [], selectedRow: nil, totalRows: 1000))
        overlay.layoutSubtreeIfNeeded()
        #expect(overlay.marks.isEmpty)
        #expect(overlay.selectedStep == nil)
    }

    @Test
    func the_view_draws_again_only_when_the_marks_change() {
        let overlay = makeOverlay()
        // A view with no window never needs display. This window is not shown.
        let window = NSWindow(contentRect: overlay.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = overlay
        defer { window.close() }
        overlay.needsDisplay = false
        overlay.update(SearchTicks(rows: Array(0 ..< 30000), selectedRow: nil, totalRows: 30000))
        overlay.layoutSubtreeIfNeeded()
        #expect(overlay.needsDisplay)
        overlay.display()
        overlay.update(SearchTicks(rows: Array(0 ..< 30100), selectedRow: nil, totalRows: 30100))
        overlay.layoutSubtreeIfNeeded()
        #expect(!overlay.needsDisplay)
        overlay.update(SearchTicks(rows: Array(0 ..< 30100), selectedRow: 15000, totalRows: 30100))
        overlay.layoutSubtreeIfNeeded()
        #expect(overlay.needsDisplay)
    }
}
