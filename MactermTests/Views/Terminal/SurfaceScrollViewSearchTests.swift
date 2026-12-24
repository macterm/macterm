#if DEBUG
import AppKit
import GhosttyKit
@testable import Macterm
import Testing

/// The scan for the search marks (`SurfaceScrollView.refreshSearchTicks`), on
/// a manual surface with no pty and no session. The test feeds the text and
/// plays the part of the search core.
@MainActor
struct SurfaceScrollViewSearchTests {
    @MainActor
    private struct Harness {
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
            let surface = try #require(view.surface)
            let bytes = Array(lines.joined(separator: "\r\n").utf8)
            bytes.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                ghostty_surface_feed(surface, base, UInt(buffer.count))
            }
            view.onScrollbarUpdate?(UInt64(lines.count), 0, 10)
        }

        var marks: [ClosedRange<Int>] {
            scrollView.layoutSubtreeIfNeeded()
            overlay.layoutSubtreeIfNeeded()
            return overlay.marks
        }

        /// Poll for at most 4 s.
        func waitForMarks(_ count: Int) async throws -> Bool {
            for _ in 0 ..< 400 {
                if marks.count == count { return true }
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
    private var lines: [String] {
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
    func many_updates_give_the_marks_of_the_needle() async throws {
        let h = try Harness(lines: lines)
        defer { h.close() }
        h.scrollView.noteSearchNeedle("alpha")
        for _ in 0 ..< 50 {
            h.scrollView.refreshSearchTicks()
        }
        #expect(try await h.waitForMarks(2))
    }

    @Test
    func a_new_needle_drops_the_marks_of_the_old_one_at_once() async throws {
        let h = try Harness(lines: lines)
        defer { h.close() }
        h.scrollView.noteSearchNeedle("alpha")
        h.scrollView.refreshSearchTicks()
        #expect(try await h.waitForMarks(2))
        h.scrollView.noteSearchNeedle("beta")
        h.scrollView.setSearchSelected(0)
        #expect(h.marks.isEmpty)
        #expect(h.overlay.selectedStep == nil)
        h.scrollView.refreshSearchTicks()
        #expect(try await h.waitForMarks(3))
        #expect(h.overlay.selectedStep == h.marks.last?.lowerBound)
    }

    @Test
    func a_search_that_ends_during_a_scan_gets_no_marks() async throws {
        let h = try Harness(lines: lines)
        defer { h.close() }
        h.scrollView.noteSearchNeedle("alpha")
        h.scrollView.refreshSearchTicks()
        h.scrollView.clearSearchTicks()
        try await Task.sleep(for: .milliseconds(400))
        #expect(h.marks.isEmpty)
        // The next search scans again.
        h.scrollView.refreshSearchTicks()
        #expect(try await h.waitForMarks(2))
    }
}
#endif
