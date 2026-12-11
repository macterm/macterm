#if DEBUG
import AppKit
import GhosttyKit
@testable import Macterm
import Testing

/// A surface that leads keeps its prompt lines at a resize (issue 0860). The
/// test reads a manual surface (`makeManualSurfaceForTesting`), with no pty
/// and no session, and feeds the prompt itself.
@MainActor
struct SurfaceChannelHostTests {
    /// A view with a manual surface, in a window that is never on screen.
    private func makeLiveView() throws -> (GhosttyTerminalNSView, NSWindow) {
        let view = GhosttyTerminalNSView(paneID: UUID(), workingDirectory: "/tmp", sessionName: "prompt-test")
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        view.holdSurfaceCreation()
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 600, height: 400),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = view
        try #require(view.makeManualSurfaceForTesting())
        return (view, window)
    }

    private func feed(_ surface: ghostty_surface_t, _ text: String) {
        let bytes = Array(text.utf8)
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            ghostty_surface_feed(surface, base, UInt(buffer.count))
        }
    }

    private func screen(_ view: GhosttyTerminalNSView) -> String {
        view.readText(area: GHOSTTY_POINT_ACTIVE) ?? ""
    }

    /// Poll `done` for at most 2 s.
    private func poll(_ done: () -> Bool) async throws -> Bool {
        for _ in 0 ..< 200 {
            if done() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    /// A pane with only a fresh prompt is the case of the issue: a clear of
    /// the prompt lines left the whole pane empty until the shell drew the
    /// prompt again, and nushell does that only after the resizes of a split
    /// animation stop. The last step shows that the same resize clears the
    /// prompt when the surface asks for the redraw, so the check can fail.
    @Test
    func a_leading_surface_keeps_its_prompt_at_a_resize() async throws {
        let (view, window) = try makeLiveView()
        defer {
            view.destroySurface()
            window.close()
        }
        let surface = try #require(view.surface)
        feed(surface, "\u{1B}]133;A\u{07}app main\r\n> \u{1B}]133;B\u{07}")
        #expect(try await poll { screen(view).contains("app main") })

        let host = SurfaceChannelHost(view: nil)
        host.setSurface(surface)
        host.paneLead(true)

        let columns = Int(ghostty_surface_size(surface).columns)
        #expect(view.debugResizeSurface(cols: columns - 10, rows: 10))
        // The window padding takes cells too, so the grid is a little narrower.
        #expect(try await poll { Int(ghostty_surface_size(surface).columns) < columns })
        for _ in 0 ..< 30 {
            #expect(screen(view).contains("app main"))
            try await Task.sleep(for: .milliseconds(10))
        }

        ghostty_surface_set_prompt_redraw(surface, true)
        #expect(view.debugResizeSurface(cols: columns - 20, rows: 10))
        #expect(try await poll { !screen(view).contains("app main") })
        host.invalidate()
    }
}
#endif
