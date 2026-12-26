#if DEBUG
@testable import Macterm
import Testing

/// The rows of the matches from libghostty's search, on a manual surface.
@MainActor
struct SearchTicksTests {
    private typealias Harness = SurfaceScrollViewSearchTests.Harness

    @Test
    func no_search_gives_nil() throws {
        let h = try Harness(lines: SurfaceScrollViewSearchTests.lines)
        defer { h.close() }
        #expect(try SearchTicks.read(from: #require(h.view.surface), steps: 100) == nil)
    }

    @Test
    func the_rows_start_at_the_oldest_row() async throws {
        let h = try Harness(lines: SurfaceScrollViewSearchTests.lines)
        defer { h.close() }
        h.view.sendSearchQuery("beta")
        let ticks = try await h.waitForTicks(steps: 1000) { $0.rows.count == 3 }
        #expect(ticks == SearchTicks(rows: [200, 500, 700], selectedRow: nil, totalRows: 1000))
        #expect(try SearchTicks.read(from: #require(h.view.surface), steps: 0) == nil)
    }

    @Test
    func a_step_with_many_matches_gives_one_row() async throws {
        let h = try Harness(lines: SurfaceScrollViewSearchTests.lines)
        defer { h.close() }
        h.view.sendSearchQuery("line")
        #expect(try await h.waitForTicks(steps: 1000) { $0.rows.count == 995 } != nil)
        let ticks = try await h.waitForTicks(steps: 10) { $0.rows.count == 10 }
        #expect(ticks?.rows.last == 999)
    }

    @Test
    func the_selected_row_is_the_row_of_the_match() async throws {
        let h = try Harness(lines: SurfaceScrollViewSearchTests.lines)
        defer { h.close() }
        h.view.sendSearchQuery("beta")
        #expect(try await h.waitForTicks(steps: 1000) { $0.rows.count == 3 } != nil)
        for row in [700, 500, 200] {
            h.view.navigateSearch(direction: .next)
            #expect(try await h.waitForTicks(steps: 1000) { $0.selectedRow == row } != nil, "row \(row)")
        }
    }
}
#endif
