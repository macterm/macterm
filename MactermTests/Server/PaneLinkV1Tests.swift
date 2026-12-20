import Foundation
@testable import Macterm
import Testing

/// A pane's link against a real v1 daemon, from the bundled client, in a
/// socket folder of its own.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct PaneLinkV1Tests {
    // MARK: - The link choice

    @Test
    func only_a_local_pane_that_is_kept_gets_the_v1_link() {
        let client = V1Client(executable: "/x", directory: "/tmp")
        let local = Pane(projectPath: "/", projectID: UUID(), sessionName: "macterm-v1-kept")
        let remote = Pane(projectPath: "box:/srv", projectID: UUID(), sessionName: "macterm-v1-kept")
        #expect(PaneLink.make(for: local, keptV1: ["macterm-v1-kept"], v1Client: client)?.runsV1Session == true)
        #expect(PaneLink.make(for: local, keptV1: ["macterm-other"], v1Client: client)?.runsV1Session == false)
        #expect(PaneLink.make(for: local, keptV1: ["macterm-v1-kept"], v1Client: nil)?.runsV1Session == false)
        #expect(remote.isRemote)
        #expect(PaneLink.make(for: remote, keptV1: ["macterm-v1-kept"], v1Client: client)?.runsV1Session == false)
    }

    // MARK: - List before attach

    /// An `attach` of a name that is gone makes a v1 session, so the link must
    /// not run it. The pane gets a v2 session.
    @Test
    func a_session_that_is_gone_gets_a_v2_session_and_no_attach() async throws {
        try await withClient { client in
            let endpoint = FakeEndpoint([FakeServerLink()])
            let link = PaneLink(name: "v1-gone", transport: .v1(client, endpoint))
            let host = SurfaceChannelHost(view: nil)
            _ = link.attach(host, launch: PaneSession.Launch(cwd: nil, argv: nil, env: []))
            #expect(link.runsV1Session)
            link.viewReady(host)
            try await waitFor { !link.runsV1Session && !endpoint.connected.isEmpty }
            #expect(await client.presence(of: "v1-gone") == .gone)
            link.detach(host)
        }
    }

    /// The command of `attach` runs only in a session that it makes. It ends
    /// at once, so a race leaves no v1 shell.
    @Test
    func an_attach_of_a_session_that_is_gone_leaves_no_session() async throws {
        try await withClient { client in
            let host = RecordingPaneHost()
            let exited = LockedBox(false)
            let shell = PlainShell(
                arguments: client.attachArguments("v1-race"), environment: client.environment, grid: host.paneGrid(), host: host
            ) { _ in exited.mutate { $0 = true } }
            _ = try #require(shell)
            try await waitFor { exited.value }
            var presence = await client.presence(of: "v1-race")
            for _ in 0 ..< 100 where presence != .gone {
                try await Task.sleep(for: .milliseconds(50))
                presence = await client.presence(of: "v1-race")
            }
            #expect(presence == .gone)
        }
    }

    @Test
    func a_list_that_fails_gives_the_pane_a_v2_session() async throws {
        let endpoint = FakeEndpoint([FakeServerLink()])
        let client = V1Client(executable: "/nonexistent/macterm-v1", directory: "/tmp")
        let link = PaneLink(name: "v1-unknown", transport: .v1(client, endpoint))
        let host = SurfaceChannelHost(view: nil)
        _ = link.attach(host, launch: PaneSession.Launch(cwd: nil, argv: nil, env: []))
        link.viewReady(host)
        try await waitFor { !link.runsV1Session && !endpoint.connected.isEmpty }
        link.detach(host)
    }

    // MARK: - A live session

    @Test
    func a_live_session_takes_input_and_sizes_and_ends_the_pane_once() async throws {
        try await withClient { client in
            let out = URL(fileURLWithPath: client.directory).appending(path: "out").path
            try await startSession("v1-live", "while read l; do stty size > \(out); done", client)
            let endpoint = FakeEndpoint([FakeServerLink()])
            let link = PaneLink(name: "v1-live", transport: .v1(client, endpoint))
            var states: [MactermProtocol.State] = []
            var foregrounds: [SessionForeground] = []
            var ends = 0
            link.onEvent = { event in
                switch event {
                case let .state(state): states.append(state)
                case let .foreground(report): foregrounds.append(report)
                case .ended: ends += 1
                default: break
                }
            }
            let first = SurfaceChannelHost(view: nil)
            let second = SurfaceChannelHost(view: nil)
            first.setGrid(PaneGrid(cols: 91, rows: 31))
            second.setGrid(PaneGrid(cols: 91, rows: 31))
            let route = link.attach(first, launch: nil)
            let other = link.attach(second, launch: nil)
            link.viewReady(first)
            link.viewReady(second)

            // The shell and the tty of the session, not of the client.
            try await waitFor { !foregrounds.isEmpty }
            let presence = await client.presence(of: "v1-live")
            let state = try #require(states.first)
            #expect(presence == .live(shellPID: pid_t(state.shellPid)))
            #expect(String(decoding: state.pty.bytes, as: UTF8.self).hasPrefix("/dev/ttys"))
            #expect(foregrounds.first?.comm.hasSuffix("sh") == true)
            #expect(foregrounds.first?.isIdle == true)

            // One surface of the pane hears libghostty's callbacks.
            #expect(!link.sendsFacts(to: first))
            #expect(link.sendsFacts(to: second))
            #expect(!link.sendsFolder(to: first) && !link.sendsFolder(to: second))

            try await type(route, until: "31 91", in: out)
            route.sendSize(PaneGrid(cols: 77, rows: 22))
            route.claim(grid: PaneGrid(cols: 77, rows: 22))
            try await type(route, until: "22 77", in: out)

            // A claim alone gives the session the size of the other surface.
            other.claim(grid: PaneGrid(cols: 66, rows: 21))
            try await waitFor { Self.ttySize(state) == "21 66" }

            // A surface that goes is a detach.
            link.detach(second)
            #expect(await client.presence(of: "v1-live") == presence)
            #expect(ends == 0)

            // The daemon drops a Ctrl-D of a client that does not lead.
            route.claim(grid: first.paneGrid())
            route.sendInput(Data([0x04]))
            try await waitFor { ends > 0 }
            #expect(ends == 1)
            #expect(link.hasEnded)
            #expect(endpoint.connected.isEmpty, "no v2 session for the pane")
        }
    }

    /// The client's detach key ends the client and not the session: the link
    /// attaches again.
    @Test
    func a_client_that_detaches_comes_back() async throws {
        try await withClient { client in
            let out = URL(fileURLWithPath: client.directory).appending(path: "out").path
            try await startSession("v1-detach", "while read l; do stty size > \(out); done", client)
            let link = PaneLink(name: "v1-detach", transport: .v1(client, FakeEndpoint([])))
            let host = SurfaceChannelHost(view: nil)
            host.setGrid(PaneGrid(cols: 90, rows: 30))
            let route = link.attach(host, launch: nil)
            link.viewReady(host)
            try await type(route, until: "30 90", in: out)
            // Many times in a row: the pane must not end while the session
            // lives.
            for cols in UInt16(70) ... 74 {
                host.setGrid(PaneGrid(cols: cols, rows: 20))
                route.sendInput(Data([0x1C]))
                try await type(route, until: "20 \(cols)", in: out)
            }
            #expect(!link.hasEnded)
            link.detach(host)
        }
    }

    // MARK: - The launch triage

    /// The scan of the launch against real daemons: a session with a program
    /// or with a loop of the shell itself stays, and the one at its prompt
    /// ends.
    @Test
    func the_launch_keeps_the_busy_sessions_and_ends_the_idle_one() async throws {
        try await withClient { bundled in
            // The daemon of v1.33.2 has the name `zmx`.
            var client = bundled
            client.executable = bundled.directory + "/zmx"
            try FileManager.default.copyItem(atPath: bundled.executable, toPath: client.executable)
            let id = UUID().uuidString.prefix(8)
            let idle = "v1-idle-\(id)", busy = "v1-busy-\(id)", loop = "v1-busy-loop-\(id)"
            let names: Set<String> = [idle, busy, loop]
            // The path of the shell only: a shell with a script is busy.
            for (name, command) in [(idle, ""), (busy, "; sleep 300"), (loop, "; while :; do :; done")] {
                let host = RecordingPaneHost()
                let shell = try #require(PlainShell(
                    arguments: [client.executable, "attach", name, "/bin/sh"],
                    environment: client.environment, grid: host.paneGrid(), host: host
                ) { _ in })
                try await host.waitFor { !$0.screen.isEmpty }
                // The output shows that the shell took the line.
                shell.sendInput(Data("echo at-$((40 + 2))\(command)\n".utf8))
                try await host.waitFor { $0.screen.contains("at-42") }
                shell.terminate()
            }
            try await waitFor { V1Sessions.sessionsToKeep(names: names, socketDir: client.directory) == [busy, loop] }
            #expect(V1Sessions.sessionsToKeep(names: [busy], socketDir: "/nonexistent").isEmpty, "no client can attach to it")

            #expect(await V1Sessions.end(names: [idle], socketDir: client.directory))
            #expect(await client.presence(of: idle) == .gone)
            for name in [busy, loop] {
                guard case .live = await client.presence(of: name) else {
                    Issue.record("\(name) ended")
                    continue
                }
            }
            #expect(await V1Sessions.end(names: [busy, loop], socketDir: client.directory))
        }
    }

    /// The rule of the launch sweep against real daemons: a daemon keeps the
    /// path of its zmx in its argv, and only a daemon of the bundle's zmx
    /// with a Macterm name is one of this app's sessions.
    @Test
    func the_sweep_finds_only_the_daemon_of_the_bundle_with_a_macterm_name() async throws {
        try await withClient { bundled in
            let app = bundled.directory + "/Sweep.app"
            var client = bundled
            client.executable = app + "/Contents/Resources/zmx/zmx"
            try FileManager.default.createDirectory(
                atPath: (client.executable as NSString).deletingLastPathComponent, withIntermediateDirectories: true
            )
            try FileManager.default.copyItem(atPath: bundled.executable, toPath: client.executable)
            let hex = String(UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(12))
            let ours = "macterm-v1sweep-\(hex)", foreign = "v1-sweep-\(hex)"
            for name in [ours, foreign] {
                try await startSession(name, "sleep 300", client)
            }
            // A Macterm name from a zmx at another path.
            var other = bundled
            other.executable = bundled.directory + "/zmx"
            try FileManager.default.copyItem(atPath: bundled.executable, toPath: other.executable)
            let elsewhere = "macterm-v1sweepb-\(hex)"
            try await startSession(elsewhere, "sleep 300", other)
            let processes = try #require(V1Sessions.snapshot())
            #expect(V1Sessions.mactermSessions(in: processes, bundlePath: app) == [ours])
            #expect(await V1Sessions.end(names: [ours, foreign, elsewhere], socketDir: client.directory))
        }
    }

    /// The bytes that libghostty reads a title, a folder and the marks from.
    @Test
    func the_client_draws_the_screen_and_passes_the_osc_codes() async throws {
        try await withClient { client in
            let codes = "\\033]2;v1-title\\007\\033]7;file://mac/tmp\\007\\033]133;D;3\\007"
            try await startSession("v1-osc", "read l; printf '\(codes)'; read l", client)
            let host = RecordingPaneHost()
            let shell = try #require(PlainShell(
                arguments: client.attachArguments("v1-osc"), environment: client.environment, grid: host.paneGrid(), host: host
            ) { _ in })
            try await host.waitFor { $0.screen.contains("v1-ready") }
            shell.sendInput(Data("go\n".utf8))
            try await host.waitFor {
                $0.screen.contains("]2;v1-title") && $0.screen.contains("]7;file://mac/tmp") && $0.screen.contains("]133;D;3")
            }
            shell.terminate()
        }
    }

    // MARK: - Support

    /// Types lines until the session's program wrote `text` to `path`.
    private func type(_ route: any PaneInputRoute, until text: String, in path: String) async throws {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            route.sendInput(Data("x\n".utf8))
            try await Task.sleep(for: .milliseconds(100))
            let read = try? String(contentsOfFile: path, encoding: .utf8)
            if read?.contains(text) == true { return }
        }
        Issue.record("timed out on \(text): \((try? String(contentsOfFile: path, encoding: .utf8)) ?? "no file")")
    }

    /// The size of the session's tty, read with no input to its program.
    private static func ttySize(_ state: MactermProtocol.State) -> String {
        let fd = open(String(decoding: state.pty.bytes, as: UTF8.self), O_RDONLY | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { return "" }
        defer { close(fd) }
        var size = winsize()
        _ = ioctl(fd, TIOCGWINSZ, &size)
        return "\(size.ws_row) \(size.ws_col)"
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("timed out")
    }

    /// Makes a v1 session that runs `script`, and detaches from it.
    private func startSession(_ name: String, _ script: String, _ client: V1Client) async throws {
        let host = RecordingPaneHost()
        let shell = try #require(PlainShell(
            arguments: [client.executable, "attach", name, "/bin/sh", "-c", "read l; echo v1-ready; \(script)"],
            environment: client.environment, grid: host.paneGrid(), host: host
        ) { _ in })
        // The daemon keeps no output for a first client that comes after it,
        // so the program prints only after a key of that client.
        try await host.waitFor { !$0.screen.isEmpty }
        shell.sendInput(Data("go\n".utf8))
        try await host.waitFor { $0.screen.contains("v1-ready") }
        shell.terminate()
    }

    private func withClient(_ body: (V1Client) async throws -> Void) async throws {
        var client = try #require(V1Client.bundled, "v1/macterm-v1 missing from the built bundle. Run `mise run setup`.")
        let root = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appending(path: "mt-\(UInt32.random(in: 0 ... .max))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        client.directory = root.path
        do {
            try await body(client)
        } catch {
            await Self.cleanUp(client)
            throw error
        }
        await Self.cleanUp(client)
    }

    private static func cleanUp(_ client: V1Client) async {
        // The daemons of the triage and sweep tests, when one failed before
        // it ended them.
        let files = (try? FileManager.default.contentsOfDirectory(atPath: client.directory)) ?? []
        _ = await V1Sessions.end(
            names: Set(files
                .filter { ["v1-idle-", "v1-busy-", "v1-sweep-", "macterm-v1sweep-", "macterm-v1sweepb-"].contains(where: $0.hasPrefix) }),
            socketDir: client.directory
        )
        for name in ["v1-gone", "v1-race", "v1-live", "v1-detach", "v1-osc"] {
            guard case .live = await client.presence(of: name) else { continue }
            _ = await ProcessRunner.run(client.executable, ["kill", name], environment: client.environment, timeout: .seconds(5))
        }
    }
}
