#if DEBUG
import AppKit
import GhosttyKit
@testable import Macterm
import Testing

/// The search marks (`SurfaceScrollView.refreshSearchTicks`) on a manual
/// surface with no pty and no session. libghostty runs the real search. Its
/// actions do not reach the view, because the surface has no userdata, so the
/// test calls what they call.
@MainActor
struct SurfaceScrollViewSearchTests {
    @MainActor
    struct Harness {
        let view: GhosttyTerminalNSView
        let scrollView: SurfaceScrollView
        let window: NSWindow
        let overlay: SearchTickOverlay

        init(lines: [String]) throws {
            let frame = NSRect(x: 0, y: 0, width: 600, height: 400)
            view = GhosttyTerminalNSView(paneID: UUID(), workingDirectory: "/tmp", sessionName: "search-test")
            view.frame = frame
            view.holdSurfaceCreation()
            scrollView = SurfaceScrollView(surfaceView: view)
            scrollView.frame = frame
            window = NSWindow(
                contentRect: NSRect(x: -10000, y: -10000, width: 600, height: 400),
                styleMask: .borderless, backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = scrollView
            overlay = try #require(scrollView.subviews.compactMap { $0 as? SearchTickOverlay }.first)
            try #require(view.makeManualSurfaceForTesting())
            try feed(lines.joined(separator: "\r\n"))
        }

        func feed(_ text: String) throws {
            let surface = try #require(view.surface)
            let bytes = Array(text.utf8)
            bytes.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                ghostty_surface_feed(surface, base, UInt(buffer.count))
            }
        }

        /// Poll the rows of the search for at most 4 s.
        func waitForTicks(steps: Int, _ isDone: (SearchTicks) -> Bool) async throws -> SearchTicks? {
            let surface = try #require(view.surface)
            for _ in 0 ..< 400 {
                if let ticks = SearchTicks.read(from: surface, steps: steps), isDone(ticks) { return ticks }
                try await Task.sleep(for: .milliseconds(10))
            }
            return nil
        }

        var marks: [ClosedRange<Int>] {
            scrollView.layoutSubtreeIfNeeded()
            overlay.layoutSubtreeIfNeeded()
            return overlay.marks
        }

        /// Poll for at most 4 s, with an update of the search each time.
        func waitForMarks(_ isDone: ([ClosedRange<Int>]) -> Bool) async throws -> Bool {
            for _ in 0 ..< 400 {
                scrollView.refreshSearchTicks()
                if isDone(marks) { return true }
                try await Task.sleep(for: .milliseconds(10))
            }
            return false
        }

        func close() {
            view.destroySurface()
            window.close()
        }
    }

    /// 1,000 rows. "alpha" is on 2 of them, "beta" on 3.
    static var lines: [String] {
        (0 ..< 1000).map { row in
            switch row {
            case 100,
                 900: "alpha"
            case 200,
                 500,
                 700: "beta"
            default: "line"
            }
        }
    }

    @Test
    func a_new_needle_gets_its_own_marks() async throws {
        let h = try Harness(lines: Self.lines)
        defer { h.close() }
        h.view.sendSearchQuery("alpha")
        #expect(try await h.waitForMarks { $0.count == 2 })
        #expect(h.overlay.selectedStep == nil)
        h.view.sendSearchQuery("beta")
        #expect(try await h.waitForMarks { $0.count == 3 })
    }

    @Test
    func the_selected_match_has_its_mark() async throws {
        let h = try Harness(lines: Self.lines)
        defer { h.close() }
        h.view.sendSearchQuery("alpha")
        #expect(try await h.waitForMarks { $0.count == 2 })
        h.view.navigateSearch(direction: .next)
        #expect(try await h.waitForMarks { $0.last?.lowerBound == h.overlay.selectedStep })
        h.view.navigateSearch(direction: .next)
        #expect(try await h.waitForMarks { $0.first?.lowerBound == h.overlay.selectedStep })
    }

    /// New output with no match keeps the count, so only the scroll bar tells
    /// that the matches are at another place.
    @Test
    func a_scroll_bar_update_moves_the_marks() async throws {
        let h = try Harness(lines: Self.lines)
        defer { h.close() }
        h.view.sendSearchQuery("alpha")
        #expect(try await h.waitForMarks { $0.count == 2 })
        let last = try #require(h.marks.last?.lowerBound)
        try h.feed(String(repeating: "\r\nline", count: 1000))
        var moved = false
        for _ in 0 ..< 400 where !moved {
            h.view.onScrollbarUpdate?(2000, 1990, 10)
            try await Task.sleep(for: .milliseconds(10))
            moved = (h.marks.last?.lowerBound ?? last) < last * 2 / 3
        }
        #expect(moved)
    }

    /// Macterm gave no marks above 24,000,000 cells when it read the text.
    @Test
    func a_very_long_scrollback_has_marks() async throws {
        let h = try Harness(lines: ["alpha"])
        defer { h.close() }
        let cols = try Int(#require(h.view.surfaceSize).columns)
        let rows = 24_000_000 / cols + 1000
        try h.feed(String(repeating: "\r\n", count: rows) + "alpha")
        h.view.sendSearchQuery("alpha")
        #expect(try await h.waitForMarks { $0.count == 2 })
    }

    @Test
    func a_search_that_ends_has_no_marks() async throws {
        let h = try Harness(lines: Self.lines)
        defer { h.close() }
        h.view.sendSearchQuery("alpha")
        #expect(try await h.waitForMarks { $0.count == 2 })
        h.scrollView.refreshSearchTicks()
        h.scrollView.clearSearchTicks()
        #expect(h.marks.isEmpty)
        // The search core still has its matches here, so a late read or a
        // scroll bar update would show them again.
        h.view.onScrollbarUpdate?(1000, 0, 10)
        try await Task.sleep(for: SearchTicks.readInterval * 3)
        #expect(h.marks.isEmpty)
        #expect(try await h.waitForMarks { $0.count == 2 })
    }

    /// Counts the reads and answers them.
    @MainActor
    private final class Reader {
        var steps: [Int] = []
        var answer: (Int) -> SearchTicks? = { _ in nil }

        init(_ scrollView: SurfaceScrollView) {
            scrollView.readSearchTicks = { [weak self] steps in
                guard let self else { return nil }
                self.steps.append(steps)
                return answer(self.steps.count)
            }
        }
    }

    /// Long enough for the last read after an update, on a slow runner too.
    private static let settle: Duration = .seconds(1)

    @Test
    func a_stream_of_updates_has_a_limited_number_of_reads() async throws {
        let h = try Harness(lines: [])
        defer { h.close() }
        let reader = Reader(h.scrollView)
        let start = ContinuousClock.now
        while ContinuousClock.now - start < SearchTicks.readInterval * 5 {
            h.scrollView.refreshSearchTicks()
            try await Task.sleep(for: .milliseconds(2))
        }
        let passed = ContinuousClock.now - start
        #expect(reader.steps.count >= 2)
        #expect(Double(reader.steps.count) <= passed / SearchTicks.readInterval + 1)
    }

    /// After a reflow, the first read finds no rows, and no update follows.
    @Test
    func one_update_has_a_second_read_later() async throws {
        let h = try Harness(lines: [])
        defer { h.close() }
        let reader = Reader(h.scrollView)
        reader.answer = { $0 == 1 ? SearchTicks() : SearchTicks(rows: [5], totalRows: 10) }
        h.scrollView.refreshSearchTicks()
        try await Task.sleep(for: Self.settle)
        #expect(h.marks.count == 1)
        #expect(reader.steps.count == 2)
    }

    @Test
    func a_new_height_of_the_scroll_bar_reads_again() async throws {
        let h = try Harness(lines: [])
        defer { h.close() }
        let reader = Reader(h.scrollView)
        h.scrollView.refreshSearchTicks()
        try await Task.sleep(for: Self.settle)
        h.window.setContentSize(NSSize(width: 600, height: 300))
        h.scrollView.layoutSubtreeIfNeeded()
        try await Task.sleep(for: Self.settle)
        #expect(reader.steps.first == 400)
        #expect(reader.steps.last == 300)
    }

    /// The core clears the selection of a live search, and at its end first
    /// the count and then the selection.
    @Test
    func a_cleared_selection_reads_again_only_during_a_search() async throws {
        let pane = Pane(projectPath: "/tmp", projectID: UUID())
        let surface = SurfaceRegistry.shared.surface(for: pane, in: .window(UUID()))
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        let terminal = try #require(surface.terminal)
        let view = terminal.ensureNSView()
        view.holdSurfaceCreation()
        let reader = Reader(terminal.ensureScrollView())
        view.onSearchTotal?(3)
        try await Task.sleep(for: Self.settle)
        let reads = reader.steps.count
        view.onSearchSelected?(nil)
        try await Task.sleep(for: Self.settle)
        #expect(reader.steps.count == reads + 2)
        view.onSearchTotal?(nil)
        view.onSearchSelected?(nil)
        try await Task.sleep(for: Self.settle)
        #expect(reader.steps.count == reads + 2)
    }
}
#endif
