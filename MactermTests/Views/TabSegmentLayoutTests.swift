import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The widths of the title segments of a split tab's sidebar row (issue 1323).
@MainActor
struct TabSegmentLayoutTests {
    @Test
    func titles_that_fit_an_equal_share_get_equal_columns() {
        #expect(TabSegmentLayout.widths(ideals: [21, 40], available: 112) == [56, 56])
        #expect(TabSegmentLayout.widths(ideals: [30, 30, 30], available: 120) == [40, 40, 40])
    }

    /// The case of the UI reviews: "notes.md" was 0.7 pt wider than half
    /// of the row, and "zsh" needed 21 pt of its half.
    @Test
    func a_short_title_gives_its_room_to_a_long_one() {
        let widths = TabSegmentLayout.widths(ideals: [21.2, 56.7], available: 112)
        #expect(widths == [21.2, 112 - 21.2])
        #expect(widths[1] >= 56.7)
    }

    @Test
    func titles_that_do_not_fit_share_the_rest_equally() {
        // 20 for the short one, the two long ones share 80.
        #expect(TabSegmentLayout.widths(ideals: [90, 20, 70], available: 100) == [40, 20, 40])
        // No title fits: equal shares.
        #expect(TabSegmentLayout.widths(ideals: [80, 90], available: 100) == [50, 50])
    }

    @Test
    func the_widths_always_fill_the_row() {
        for ideals: [CGFloat] in [[10, 200], [5, 6, 300], [60, 60], [1, 1, 1]] {
            for available: CGFloat in [0, 50, 100, 180, 400] {
                let widths = TabSegmentLayout.widths(ideals: ideals, available: available)
                #expect(abs(widths.reduce(0, +) - available) < 0.001, "\(ideals) in \(available)")
                #expect(widths.allSatisfy { $0 >= 0 })
            }
        }
        #expect(TabSegmentLayout.widths(ideals: [], available: 100).isEmpty)
        #expect(TabSegmentLayout.widths(ideals: [10, 20], available: -5) == [0, 0])
    }

    /// The real layout with the row's text: in the width of the row of the
    /// UI reviews, "notes.md" beside "zsh" gets at least its own width, so
    /// `FadingText` does not fade it. An equal half was too narrow.
    @Test
    func notes_md_beside_zsh_shows_whole_in_the_row_of_the_reviews() async throws {
        let rowWidth: CGFloat = 133
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let needed = ("notes.md" as NSString).size(withAttributes: [.font: font]).width
        let half = (rowWidth - 2 * 10 - 1) / 2
        try #require(needed > half, "the case of the reviews: the name does not fit a half")

        let widths = SlotWidths()
        let row = TabSegmentLayout {
            FadingText("zsh")
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widths.values["zsh"] = $0 }
            Divider().tabSegmentDivider()
            FadingText("notes.md")
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widths.values["notes"] = $0 }
        }
        .font(.body)
        .frame(width: rowWidth)
        let host = NSHostingView(rootView: row)
        host.frame = NSRect(x: 0, y: 0, width: rowWidth, height: 20)
        host.layoutSubtreeIfNeeded()

        let clock = ContinuousClock()
        let end = clock.now + .seconds(2)
        while widths.values["notes"] == nil, clock.now < end {
            try await Task.sleep(for: .milliseconds(20))
            host.layoutSubtreeIfNeeded()
        }
        let notes = try #require(widths.values["notes"])
        #expect(notes >= needed - 0.5, "notes.md has \(notes) pt and needs \(needed) pt")
        #expect(try #require(widths.values["zsh"]) < half)
    }
}

@MainActor
private final class SlotWidths {
    var values: [String: CGFloat] = [:]
}
