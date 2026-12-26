import Foundation
import GhosttyKit

/// The rows of the search matches, for the marks on the scroll bar
/// (`SearchTickOverlay`). They come from the results of libghostty's own search
/// (`ghostty_surface_search_rows`), so Macterm reads no scrollback for them.
struct SearchTicks: Equatable {
    /// The shortest time between two reads. While a program writes, the
    /// matches change at each frame.
    static let readInterval: Duration = .milliseconds(100)

    /// One row for each step of the scroll bar that has a match, in ascending
    /// order. Row 0 is the oldest row.
    var rows: [Int] = []
    /// The row of the selected match. The index of `SEARCH_SELECTED` does not
    /// give it: the results are not always in the order of the rows.
    var selectedRow: Int?
    /// The rows of the scrollback at the time of the read.
    var totalRows = 0

    /// Read the rows for a scroll bar of `steps` steps. Nil with no search of
    /// the screen that shows: also for a moment after a change of the needle.
    /// The time does not grow with the number of matches. It waits for the
    /// current step of the search thread.
    static func read(from surface: ghostty_surface_t, steps: Int) -> SearchTicks? {
        guard steps > 0 else { return nil }
        var result = ghostty_search_rows_s()
        var hasSearch = false
        let rows = [UInt64](unsafeUninitializedCapacity: steps) { buffer, count in
            guard let base = buffer.baseAddress else { return }
            hasSearch = ghostty_surface_search_rows(surface, base, UInt(steps), &result)
            count = hasSearch ? Int(result.len) : 0
        }
        guard hasSearch else { return nil }
        return SearchTicks(
            rows: rows.map { Int(clamping: $0) },
            selectedRow: result.selected >= 0 ? Int(clamping: result.selected) : nil,
            totalRows: Int(clamping: result.total)
        )
    }
}
