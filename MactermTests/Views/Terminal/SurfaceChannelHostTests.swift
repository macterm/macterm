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
    private func makeLiveView(callbacks: Bool = false) throws -> (GhosttyTerminalNSView, NSWindow) {
        let view = GhosttyTerminalNSView(paneID: UUID(), workingDirectory: "/tmp", sessionName: "prompt-test")
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        view.holdSurfaceCreation()
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 600, height: 400),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = view
        try #require(view.makeManualSurfaceForTesting(callbacks: callbacks))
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

    /// A pane with only a prompt: a clear of the prompt lines leaves it
    /// empty. The last step turns the redraw on and shows that the same
    /// resize then clears the prompt, so a clear is visible to this test.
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

    // MARK: - A feed that waits for the app (issue 1591)

    /// 200 titles: more than libghostty's queue to the app holds (64), so a
    /// feed of them waits for a tick. These tests hold the main thread, so no
    /// tick comes until they call it.
    private static let manyTitles = Data((0 ..< 200).map { "\u{1B}]2;title \($0)\u{07}" }.joined().utf8)

    /// A feed of `manyTitles` on another thread. It waits when this returns.
    private func startWaitingFeed(_ host: some PaneSessionHost & Sendable) -> DispatchSemaphore {
        let started = DispatchSemaphore(value: 0)
        let fed = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            started.signal()
            host.paneFeed(Self.manyTitles)
            fed.signal()
        }
        started.wait()
        #expect(waits(fed), "the feed must wait for a tick")
        return fed
    }

    private func waits(_ fed: DispatchSemaphore) -> Bool {
        fed.wait(timeout: .now() + 0.5) == .timedOut
    }

    private func tick(until fed: DispatchSemaphore) {
        while fed.wait(timeout: .now() + 0.01) == .timedOut {
            GhosttyApp.shared.tick()
        }
    }

    /// Whether `body` ends in 5 s on another thread, while this one waits.
    private func ends(_ body: @escaping @Sendable () -> Void) -> Bool {
        let ended = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            body()
            ended.signal()
        }
        return ended.wait(timeout: .now() + 5) == .success
    }

    @Test
    func a_close_does_not_wait_for_a_feed() throws {
        let hangGuard = HangGuard()
        defer { withExtendedLifetime(hangGuard) {} }
        let (view, window) = try makeLiveView()
        let host = SurfaceChannelHost(view: nil)
        try host.setSurface(#require(view.surface))
        let fed = startWaitingFeed(host)
        #expect(ends { host.invalidate() })
        tick(until: fed)
        view.destroySurface()
        window.close()
    }

    /// The close of a pane, on the main thread. The surface and its view stay
    /// until the feed ends, and go then. The feed still waits after the close:
    /// a free of the surface would end it. An action of the closed surface does
    /// nothing.
    @Test
    func a_closed_view_keeps_its_surface_until_the_feed_ends() async throws {
        let hangGuard = HangGuard()
        defer { withExtendedLifetime(hangGuard) {} }
        weak var weakView: GhosttyTerminalNSView?
        var searches: [String] = []
        let fed: DispatchSemaphore
        do {
            let (view, window) = try makeLiveView(callbacks: true)
            let surface = try #require(view.surface)
            weakView = view
            view.onSearchStart = { searches.append($0 ?? "") }
            let host = SurfaceChannelHost(view: view)
            host.setSurface(surface)
            let route = PaneRoute(input: NoInput(), start: {}, stop: {})
            view.channelRuntime = GhosttyTerminalNSView.ChannelRuntime(route: route, host: host)
            fed = startWaitingFeed(host)
            view.destroySurface()
            #expect(view.surface == nil)
            #expect(waits(fed), "the surface went during the feed")
            "late".withCString { needle in
                let target = ghostty_target_s(tag: GHOSTTY_TARGET_SURFACE, target: ghostty_target_u(surface: surface))
                let search = ghostty_action_u(start_search: ghostty_action_start_search_s(needle: needle))
                let action = ghostty_action_s(tag: GHOSTTY_ACTION_START_SEARCH, action: search)
                _ = GhosttyApp.sharedCallbacks.action(target: target, action: action)
            }
            window.contentView = nil
            window.close()
        }
        #expect(weakView != nil, "the feed uses the surface, and its callbacks use the view")
        tick(until: fed)
        #expect(try await poll { weakView == nil })
        #expect(searches.isEmpty)
    }

    @Test
    func a_feed_of_the_main_thread_does_not_wait_and_keeps_its_order() throws {
        let hangGuard = HangGuard()
        defer { withExtendedLifetime(hangGuard) {} }
        let (view, window) = try makeLiveView()
        let host = SurfaceChannelHost(view: nil)
        try host.setSurface(#require(view.surface))
        host.paneFeed(Self.manyTitles)
        host.paneFeed(Data("first ".utf8))
        let fed = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            host.paneFeed(Data("second".utf8))
            fed.signal()
        }
        tick(until: fed)
        #expect(screen(view).contains("first second"))
        host.invalidate()
        view.destroySurface()
        window.close()
    }

    @Test
    func a_plain_shell_changes_its_view_while_a_feed_waits() throws {
        let hangGuard = HangGuard()
        defer { withExtendedLifetime(hangGuard) {} }
        let (view, window) = try makeLiveView()
        let host = SurfaceChannelHost(view: nil)
        try host.setSurface(#require(view.surface))
        let output = RemotePaneDriver.PlainOutput()
        output.set(owner: host)
        let fed = startWaitingFeed(output)
        #expect(ends { _ = output.paneGrid() })
        #expect(ends { output.set(owner: nil) })
        tick(until: fed)
        host.invalidate()
        view.destroySurface()
        window.close()
    }

    private final class NoInput: PaneInputRoute {
        func sendInput(_: Data) {}
        func claim(grid _: PaneGrid?) {}
        func sendSize(_: PaneGrid?) {}
        func seen() {}
        func setVisible(_: Bool) {}
    }
}
#endif
