import Foundation
@testable import Macterm
import Testing

/// A pane's link against the bundled server, in a runtime directory of its
/// own (see `LocalServerTests`), with two views as two windows give.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct PaneLinkTests {
    @Test
    func two_views_give_the_pane_each_message_and_the_end_once() async throws {
        try await withServer { server in
            let link = PaneLink(name: "pl-\(UInt32.random(in: 0 ... .max))", transport: .local(TestServerEndpoint(server)))
            var titles = 0
            var notifications: [String] = []
            var bells = 0
            var ends = 0
            link.onEvent = { event in
                switch event {
                case .title: titles += 1
                case let .notification(_, body): notifications.append(body)
                case .bell: bells += 1
                case .ended: ends += 1
                default: break
                }
            }
            // The title, then an OSC 9 notification and a bell after the
            // input, when both channels attached.
            let launch = PaneSession.Launch(
                cwd: TestRunFolder.path,
                argv: [
                    "/bin/sh",
                    "-c",
                    "printf '\\033]2;pl-title\\007'; read l; printf '\\033]9;pl-done\\007\\007'; read l; exit 3",
                ],
                env: []
            )
            let first = SurfaceChannelHost(view: nil)
            let second = SurfaceChannelHost(view: nil)
            let route = link.attach(first, launch: launch)
            // A second window's surface resolves a launch too: the link made
            // the session already, so it is not run.
            _ = link.attach(second, launch: launch)
            link.viewReady(first)
            link.viewReady(second)

            try await waitFor { titles > 0 }
            // The session says that it sends `notification`: libghostty's
            // OSC 9 does not post for the pane too.
            try await waitFor { first.sessionSendsNotifications && second.sessionSendsNotifications }
            // Both channels got the title; the pane hears it once.
            try await Task.sleep(for: .milliseconds(300))
            #expect(titles == 1)

            route.sendInput(Data("go\n".utf8))
            try await waitFor { !notifications.isEmpty && bells > 0 }
            // Both channels got them; the pane hears each once.
            try await Task.sleep(for: .milliseconds(300))
            #expect(notifications == ["pl-done"])
            #expect(bells == 1)

            route.sendInput(Data("bye\n".utf8))
            try await waitFor { ends > 0 }
            try await Task.sleep(for: .milliseconds(300))
            #expect(ends == 1)
            #expect(link.hasEnded)
        }
    }

    @Test
    func a_view_that_goes_leaves_the_session_running_for_the_other() async throws {
        try await withServer { server in
            let link = PaneLink(name: "pl-\(UInt32.random(in: 0 ... .max))", transport: .local(TestServerEndpoint(server)))
            var titles: [String] = []
            var ends = 0
            link.onEvent = { event in
                switch event {
                case let .title(title): titles.append(title)
                case .ended: ends += 1
                default: break
                }
            }
            let launch = PaneSession.Launch(
                cwd: TestRunFolder.path,
                argv: ["/bin/sh", "-c", "while read l; do printf '\\033]2;%s\\007' \"$l\"; done"],
                env: []
            )
            let first = SurfaceChannelHost(view: nil)
            let second = SurfaceChannelHost(view: nil)
            let firstRoute = link.attach(first, launch: launch)
            let secondRoute = link.attach(second, launch: launch)
            link.viewReady(first)
            link.viewReady(second)
            firstRoute.sendInput(Data("one\n".utf8))
            try await waitFor { titles.contains("one") }

            // The first window closes: the link now reads the second view's
            // channel.
            link.detach(first)
            secondRoute.sendInput(Data("two\n".utf8))
            try await waitFor { titles.contains("two") }
            #expect(ends == 0)
            #expect(!link.hasEnded)
            link.detach(second)
        }
    }

    /// The link tells its views that it made the shell, so the keys wait for
    /// it. The script reads what came before its prompt mark into the first
    /// title.
    @Test(arguments: [false, true])
    func the_keys_of_a_shell_that_the_link_made_wait_for_its_prompt(program: Bool) async throws {
        try await withServer { server in
            let link = PaneLink(name: "pl-\(UInt32.random(in: 0 ... .max))", transport: .local(TestServerEndpoint(server)))
            var titles: [String] = []
            var attached = false
            link.onEvent = { event in
                switch event {
                case let .title(title): titles.append(title)
                case .state: attached = true
                default: break
                }
            }
            let script = "sleep 1; stty -icanon min 0 time 0; e=$(dd bs=16 count=1 2>/dev/null); stty icanon; "
                + "printf '\\033]2;early-%s.\\007' \"$e\"; sleep 0.5; printf '\\033]133;B\\007'; "
                + "read l; printf '\\033]2;got-%s.\\007' \"$l\"; sleep 30"
            var launch = PaneSession.Launch(cwd: TestRunFolder.path, argv: ["/bin/sh", "-c", script], env: [])
            launch.runsProgramFirst = program
            let host = SurfaceChannelHost(view: nil)
            let route = link.attach(host, launch: launch)
            link.viewReady(host)
            try await waitFor { attached }
            route.sendInput(Data("hi\n".utf8))
            try await waitFor { titles.contains { $0.hasPrefix("early-") } }
            #expect(titles.contains("early-hi.") == program)
            if !program { try await waitFor { titles.contains("got-hi.") } }
            link.detach(host)
        }
    }

    /// The link reads the session's messages from one channel: the first
    /// view that is ready. It changes only when a view comes or goes.
    @Test
    func the_link_reads_the_first_ready_view_until_it_goes() {
        // An endpoint with no server: the rule needs no session.
        let link = PaneLink(name: "pl-count", transport: .local(FakeEndpoint([])))
        let launch = PaneSession.Launch(cwd: nil, argv: nil, env: [])
        let first = SurfaceChannelHost(view: nil)
        let second = SurfaceChannelHost(view: nil)
        _ = link.attach(first, launch: launch)
        _ = link.attach(second, launch: launch)
        #expect(!link.readsMessages(from: first) && !link.readsMessages(from: second), "no view is ready")

        link.viewReady(second)
        #expect(link.readsMessages(from: second))
        link.viewReady(first)
        #expect(link.readsMessages(from: first), "the first ready view in the order the views came")
        #expect(!link.readsMessages(from: second))

        link.detach(first)
        #expect(link.readsMessages(from: second))
        link.detach(second)
        #expect(!link.readsMessages(from: second))
    }

    /// A session of an older build has no `notification` cap. Its pane then
    /// takes notifications from libghostty (`postsOwnNotifications`).
    @Test
    func the_host_reads_the_notification_cap_of_the_session() async throws {
        let host = SurfaceChannelHost(view: nil)
        host.paneChannelOpened(caps: ["tty-read"])
        try await Task.sleep(for: .milliseconds(50))
        #expect(!host.sessionSendsNotifications)
        host.paneChannelOpened(caps: ["tty-read", "notification"])
        try await waitFor { host.sessionSendsNotifications }
    }

    // MARK: - Support

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("timed out")
    }

    private func withServer(_ body: (LocalServer) async throws -> Void) async throws {
        let bundled = try #require(LocalServer.bundled, "bin/macterm missing from the built bundle. Run `mise run setup`.")
        let root = TestRunFolder.newShortPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        var server = bundled
        server.directory = root.appending(path: "run", directoryHint: .isDirectory)
        do {
            try await body(server)
        } catch {
            await Self.cleanUp(server)
            throw error
        }
        await Self.cleanUp(server)
    }

    private static func cleanUp(_ server: LocalServer) async {
        await server.endSessionsAndServer()
    }
}
