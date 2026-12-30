import Foundation
@testable import Macterm
import Testing

/// `RemoteHost` with a fake connect: the "host" is the bundled server in a
/// runtime directory of its own on this Mac, reached with no ssh. The fake
/// decides when a connect ends, and whether it fails.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct RemoteHostTests {
    // MARK: - The state and the waits

    @Test
    func every_pane_waits_for_one_connect_and_the_state_shows_its_steps() async throws {
        try await withFakeHost { fake in
            fake.holdsConnect = true
            let panes = [fake.pane(), fake.pane()]
            let asks = panes.map { pane in
                Task { try await fake.attachment(pane) }
            }
            try await until { fake.connects == [true] }
            #expect(fake.host.state.isTrying)
            fake.step(.awaitingConsent)
            guard case .awaitingConsent = fake.host.state else {
                Issue.record("state: \(fake.host.state)")
                return
            }
            fake.releaseConnect()
            for ask in asks {
                guard case let .channel(_, create) = try await ask.value else {
                    Issue.record("no channel")
                    return
                }
                #expect(create == fake.directory)
            }
            // One connect served both panes.
            #expect(fake.connects == [true])
            #expect(fake.host.link != nil)
        }
    }

    @Test
    func a_failed_connect_makes_the_host_unreachable_and_its_panes_lost_with_one_backoff() async throws {
        try await withFakeHost { fake in
            fake.fails = true
            let left = fake.pane()
            let right = fake.pane()
            for pane in [left, right] {
                await #expect(throws: RemoteHost.Failure.self) { try await fake.attachment(pane) }
                #expect(pane.isRemoteLinkLost)
                #expect(pane.remoteLinkBadge == .lost)
            }
            guard case .unreachable = fake.host.state else {
                Issue.record("state: \(fake.host.state)")
                return
            }
            let retryAt = try #require(fake.host.nextTryAt)
            #expect(fake.lost == ["fake", "fake"])

            // Both panes wait. The host's backoff holds the sweep's try: the
            // two lost panes are one streak, not two.
            let waits = [left, right].map { pane in Task { try await fake.host.nextTry(for: pane.session) } }
            try await until { fake.waiters(left) == 1 && fake.waiters(right) == 1 }
            fake.host.reconnect(answered: false, now: retryAt - 1)
            #expect(!left.isRemoteReconnecting && !right.isRemoteReconnecting)
            fake.host.reconnect(answered: false, now: retryAt)
            #expect(left.remoteLinkBadge == .reconnecting && right.remoteLinkBadge == .reconnecting)
            for wait in waits {
                #expect(try await wait.value == false)
            }
            // The next step of the one streak: 20 s, not 5 s for each pane.
            #expect(fake.host.nextTryAt == retryAt + 20)
            // While the try runs, a later sweep starts no second try.
            fake.host.reconnect(answered: false, now: retryAt + 100)
            #expect(fake.host.nextTryAt == retryAt + 20)
        }
    }

    @Test
    func a_host_that_answers_again_lets_its_lost_panes_try_at_once() async throws {
        try await withFakeHost { fake in
            fake.fails = true
            let pane = fake.pane()
            await #expect(throws: RemoteHost.Failure.self) { try await fake.attachment(pane) }
            let wait = Task { try await fake.host.nextTry(for: pane.session) }
            try await until { fake.waiters(pane) == 1 }
            fake.host.reconnect(answered: false, now: Date())
            #expect(!pane.isRemoteReconnecting)
            fake.host.reconnect(answered: true, now: Date())
            #expect(pane.isRemoteReconnecting)
            #expect(try await wait.value == false)
        }
    }

    /// A key in one lost pane connects. The host is reachable again, so the
    /// sweep that the connect starts lets its other lost panes try at once,
    /// past the backoff of the failed tries.
    @Test
    func a_connect_that_works_clears_the_backoff_for_the_other_lost_panes() async throws {
        try await withFakeHost { fake in
            fake.fails = true
            let keyed = fake.pane()
            let other = fake.pane()
            for pane in [keyed, other] {
                await #expect(throws: RemoteHost.Failure.self) { try await fake.attachment(pane) }
            }
            let wait = Task { try await fake.host.nextTry(for: other.session) }
            try await until { fake.waiters(other) == 1 }
            #expect(fake.host.nextTryAt != nil)
            fake.host.reconnect(answered: false, now: Date())
            #expect(!other.isRemoteReconnecting)

            fake.fails = false
            guard case .channel = try await fake.attachment(keyed) else {
                Issue.record("no channel")
                return
            }
            #expect(fake.host.nextTryAt == nil)
            #expect(!keyed.isRemoteLinkLost)
            fake.host.reconnect(answered: false, now: Date())
            #expect(other.isRemoteReconnecting)
            #expect(try await wait.value == false)
        }
    }

    @Test
    func a_key_wakes_every_view_of_the_pane_and_may_ask() async throws {
        try await withFakeHost { fake in
            fake.fails = true
            let pane = fake.pane()
            await #expect(throws: RemoteHost.Failure.self) { try await fake.attachment(pane) }
            let views = (0 ..< 2).map { _ in Task { try await fake.host.nextTry(for: pane.session) } }
            try await until { fake.waiters(pane) == 2 }
            fake.host.retry(pane.session)
            #expect(pane.remoteLinkBadge == .reconnecting)
            for view in views {
                #expect(try await view.value == true)
            }
        }
    }

    @Test
    func a_cancelled_task_ends_its_wait() async throws {
        try await withFakeHost { fake in
            fake.holdsConnect = true
            let pane = fake.pane()
            let ask = Task { try await fake.attachment(pane) }
            try await until { fake.connects.count == 1 }
            ask.cancel()
            await #expect(throws: CancellationError.self) { try await ask.value }

            let wait = Task { try await fake.host.nextTry(for: pane.session) }
            try await until { fake.waiters(pane) == 1 }
            wait.cancel()
            await #expect(throws: CancellationError.self) { try await wait.value }
            try await until { fake.waiters(pane) == 0 }
            fake.releaseConnect()
        }
    }

    @Test
    func a_key_during_a_quiet_connect_connects_again_and_may_ask() async throws {
        try await withFakeHost { fake in
            fake.holdsConnect = true
            let pane = fake.pane()
            let quiet = Task { try await fake.attachment(pane, prompts: false) }
            try await until { fake.connects == [false] }
            fake.host.retry(pane.session)
            try await until { fake.connects == [false, true] }
            fake.releaseConnect()
            guard case .channel = try await quiet.value else {
                Issue.record("no channel")
                return
            }
        }
    }

    // MARK: - A pane's driver on the fake link

    /// The link stops: its pane is lost at once, with no key, and comes back
    /// on the sweep's try, with no question, to the same session.
    @Test
    func a_closed_link_makes_the_pane_lost_and_the_sweep_brings_it_back() async throws {
        try await withFakeHost { fake in
            let pane = fake.pane()
            let view = RecordingPaneHost()
            let driver = fake.driver(pane, view)
            defer { driver.stop() }
            driver.start()
            try await view.waitFor { $0.resets > 0 }
            driver.sendInput(Data("printf 'before-%s\\n' close\n".utf8))
            try await view.waitFor { $0.screen.contains("before-close") }
            try await until { pane.hostSessionDirectory != nil }

            try #require(fake.host.link).close()
            try await until { pane.isRemoteLinkLost && fake.waiters(pane) == 1 }
            #expect(pane.remoteLinkBadge == .lost)
            #expect(fake.host.link == nil)

            fake.host.reconnect(answered: false, now: Date())
            try await until { !pane.isRemoteLinkLost && !pane.isRemoteReconnecting }
            #expect(fake.connects == [true, false])
            // The pane resumed: the screen and the scrollback stay, and no
            // byte comes twice.
            driver.sendInput(Data("printf 'after-%s\\n' close\n".utf8))
            try await view.waitFor { $0.screen.contains("after-close") }
            let state = view.snapshot()
            #expect(state.resets == 1)
            #expect(state.screen.components(separatedBy: "before-close").count == 2)
        }
    }

    /// The host stops answering, with no read that ends: only the ping shows
    /// it. The pane is lost in seconds (the ping every 3 s, 3 s to answer),
    /// not after ssh's keepalive (about 45 s).
    @Test
    func a_host_that_stops_answering_makes_the_pane_lost_in_seconds() async throws {
        try await withFakeHost { fake in
            fake.watches = true
            let pane = fake.pane()
            let view = RecordingPaneHost()
            let driver = fake.driver(pane, view)
            defer { driver.stop() }
            driver.start()
            try await view.waitFor { $0.resets > 0 }
            let server = try #require(fake.host.link?.connection.serverPID)
            #expect(kill(server, SIGSTOP) == 0)
            defer { kill(server, SIGCONT) }
            let stopped = Date()
            try await until(seconds: 15) { pane.isRemoteLinkLost }
            #expect(pane.isRemoteLinkLost)
            #expect(Date().timeIntervalSince(stopped) < 10)
        }
    }

    /// A key in a lost pane connects at once, past the backoff, and its
    /// bytes are dropped: they were typed at a stale screen.
    @Test
    func a_key_in_a_lost_pane_connects_at_once_and_is_dropped() async throws {
        try await withFakeHost { fake in
            let pane = fake.pane()
            let view = RecordingPaneHost()
            let driver = fake.driver(pane, view)
            defer { driver.stop() }
            driver.start()
            try await view.waitFor { $0.resets > 0 }
            try await until { pane.hostSessionDirectory != nil }
            try #require(fake.host.link).close()
            try await until { pane.isRemoteLinkLost && fake.waiters(pane) == 1 }

            driver.sendInput(Data("printf 'dropped-%s\\n' key\n".utf8))
            try await until { !pane.isRemoteLinkLost }
            #expect(fake.connects == [true, true])
            driver.sendInput(Data("printf 'after-%s\\n' key\n".utf8))
            try await view.waitFor { $0.screen.contains("after-key") }
            #expect(!view.snapshot().screen.contains("dropped-key"))
            #expect(view.snapshot().resets == 1, "the pane resumed")
        }
    }

    /// The bar of the project screen, after a Cancel on the login question.
    @Test
    func connect_of_the_bar_asks_again_at_once_as_a_key_does() async throws {
        try await withFakeHost { fake in
            fake.fails = true
            let panes = [fake.pane(), fake.pane()]
            let drivers = panes.map { fake.driver($0, RecordingPaneHost()) }
            defer { drivers.forEach { $0.stop() } }
            drivers.forEach { $0.start() }
            try await until { panes.allSatisfy { $0.isRemoteLinkLost && fake.waiters($0) == 1 } }
            let before = fake.connects.count
            let bar = try #require(LostHost.hosts(of: panes).first)
            #expect(bar.badge == .lost)

            // The backoff holds the sweep, not the button. The two panes
            // share one connect, which may ask.
            fake.host.reconnect(answered: false, now: Date())
            #expect(bar.badge == .lost)
            fake.fails = false
            fake.holdsConnect = true
            bar.connect()
            #expect(bar.badge == .reconnecting)
            try await until { fake.connects.count > before }
            // A second click starts nothing more.
            bar.connect()
            fake.releaseConnect()
            try await until { LostHost.hosts(of: panes).isEmpty }
            #expect(fake.connects.dropFirst(before) == [true])
        }
    }

    /// A try of the sweep asks nothing, so a click during it connects again.
    @Test
    func connect_of_the_bar_during_a_quiet_try_may_ask() async throws {
        try await withFakeHost { fake in
            let pane = fake.pane()
            let driver = fake.driver(pane, RecordingPaneHost())
            defer { driver.stop() }
            driver.start()
            try await until { pane.hostSessionDirectory != nil }
            try #require(fake.host.link).close()
            try await until { pane.isRemoteLinkLost && fake.waiters(pane) == 1 }
            fake.holdsConnect = true
            fake.host.reconnect(answered: true, now: Date())
            try await until { fake.connects == [true, false] }
            let bar = try #require(LostHost.hosts(of: [pane]).first)
            #expect(bar.badge == .reconnecting)
            bar.connect()
            try await until { fake.connects == [true, false, true] }
            fake.releaseConnect()
            try await until { LostHost.hosts(of: [pane]).isEmpty }
        }
    }

    @Test
    func a_pane_whose_session_is_gone_closes() async throws {
        try await withFakeHost { fake in
            let pane = fake.pane()
            // The session ran on the host, and the host has none now.
            pane.hostSessionDirectory = fake.directory
            let view = RecordingPaneHost()
            let driver = fake.driver(pane, view)
            defer { driver.stop() }
            driver.start()
            try await until { view.snapshot().exit != nil }
            #expect(fake.host.sessions[pane.session] == nil)
        }
    }

    // MARK: - A pane that shows a file

    @Test
    func a_file_pane_is_lost_with_the_link_and_the_sweep_connects_for_it() async throws {
        try await withFakeHost { fake in
            let pane = fake.filePane()
            // It never starts the first connect, and it is not lost before it.
            #expect(pane.remoteLinkBadge == nil && fake.connects.isEmpty)
            await fake.host.connectAsking()
            #expect(pane.remoteLinkBadge == nil)

            // No terminal pane is there to report the end of the link.
            try #require(fake.host.link).close()
            try await until { pane.remoteLinkBadge == .lost }
            #expect(pane.isDisconnected)
            #expect(AppState.lostDestinations([pane], destination: nil) == ["fake"])
            #expect(fake.ended == ["fake"])

            // The link ended soon after its connect, so the next try waits.
            fake.holdsConnect = true
            fake.host.reconnect(answered: false, now: Date())
            #expect(pane.remoteLinkBadge == .lost)
            fake.host.reconnect(answered: false, now: Date() + 6)
            #expect(pane.remoteLinkBadge == .reconnecting)
            try await until { fake.connects == [true, false] }
            fake.fails = true
            fake.releaseConnect()
            try await until { pane.remoteLinkBadge == .lost }

            // The host's backoff holds the next try.
            let retryAt = try #require(fake.host.nextTryAt)
            fake.host.reconnect(answered: false, now: retryAt - 1)
            #expect(pane.remoteLinkBadge == .lost)
            fake.fails = false
            fake.host.reconnect(answered: false, now: retryAt)
            #expect(pane.remoteLinkBadge == .reconnecting)
            try await until { pane.remoteLinkBadge == nil }
            #expect(fake.connects == [true, false, false])
            #expect(fake.host.link != nil)
        }
    }

    @Test
    func a_file_pane_and_a_terminal_pane_share_one_try() async throws {
        try await withFakeHost { fake in
            let pane = fake.pane()
            let file = fake.filePane()
            let view = RecordingPaneHost()
            let driver = fake.driver(pane, view)
            defer { driver.stop() }
            driver.start()
            try await view.waitFor { $0.resets > 0 }
            try await until { pane.hostSessionDirectory != nil }
            try #require(fake.host.link).close()
            try await until { pane.isRemoteLinkLost && file.isRemoteLinkLost && fake.waiters(pane) == 1 }
            fake.holdsConnect = true
            fake.host.reconnect(answered: false, now: Date())
            try await until { pane.remoteLinkBadge == .reconnecting && file.remoteLinkBadge == .reconnecting }
            // A later sweep starts no second try.
            fake.host.reconnect(answered: true, now: Date())
            fake.releaseConnect()
            try await until { pane.remoteLinkBadge == nil && file.remoteLinkBadge == nil }
            #expect(fake.connects == [true, false])
        }
    }

    /// A file pane has no driver, so no key wakes it: the button connects.
    @Test(arguments: [false, true])
    func connect_of_the_bar_serves_a_file_pane(withTerminal: Bool) async throws {
        try await withFakeHost { fake in
            fake.fails = true
            let terminal = fake.pane()
            let driver = fake.driver(terminal, RecordingPaneHost())
            defer { driver.stop() }
            let file = fake.filePane()
            if withTerminal {
                driver.start()
                try await until { terminal.isRemoteLinkLost && fake.waiters(terminal) == 1 }
            } else {
                await fake.host.connectAsking()
            }
            let panes = withTerminal ? [terminal, file] : [file]
            #expect(file.isRemoteLinkLost)
            let before = fake.connects.count
            fake.fails = false
            try #require(LostHost.hosts(of: panes).first).connect()
            try await until { fake.host.link != nil && LostHost.hosts(of: panes).isEmpty }
            #expect(fake.connects.dropFirst(before) == [true])
        }
    }

    @Test
    func a_failed_connect_makes_a_file_pane_lost_and_a_slow_one_says_so() async throws {
        try await withFakeHost { fake in
            let pane = fake.filePane()
            fake.fails = true
            fake.holdsConnect = true
            let connect = Task { await fake.host.connectForFiles() }
            try await until { fake.connects == [true] }
            #expect(pane.remoteLinkBadge == nil)
            try await until { pane.remoteLinkBadge == .reconnecting }
            fake.releaseConnect()
            await connect.value
            #expect(pane.remoteLinkBadge == .lost)
            // A pane that opens now has the same state.
            #expect(fake.filePane().remoteLinkBadge == .lost)
        }
    }

    /// The host connects for a pane that shows a file only after a
    /// connection that ended.
    @Test
    func the_sweep_never_starts_the_first_connect_for_a_file_pane() async throws {
        try await withFakeHost { fake in
            let pane = fake.filePane()
            fake.host.reconnect(answered: false, now: Date())
            #expect(fake.connects.isEmpty && pane.remoteLinkBadge == nil)
            await fake.host.connectAsking()
            fake.host.drop()
            // A pane that opens now has the same state as one that was open.
            #expect(pane.remoteLinkBadge == .lost && fake.filePane().remoteLinkBadge == .lost)
        }
    }

    /// The connect of `installServer` is the live one: a host name that is
    /// not valid makes it fail at once.
    @Test
    func an_install_that_fails_on_a_plain_host_ends_no_connection() async throws {
        let hosts = RemoteHosts(connections: .shared, servers: .shared, configuration: .init(key: "k", declines: .memory()))
        hosts.configuration.open = { _, _, _ in .plain(.init(controlPath: "/nowhere", isUsersOwn: false)) }
        let host = hosts.host("-not-valid")
        await host.connectAsking()
        #expect(host.isPlain)
        await #expect(throws: (any Error).self) { try await host.installServer() }
        guard case .idle = host.state else {
            Issue.record("state: \(host.state)")
            return
        }
        #expect(!host.connectionEnded && !host.isReconnectingFiles)
    }

    /// Issue 1435: the notice comes only when the connect started an install.
    @Test(arguments: [false, true])
    func a_first_connect_from_a_file_pane_reports_a_failure_after_the_install_started(installs: Bool) async {
        let hosts = RemoteHosts(connections: .shared, servers: .shared, configuration: .init(key: "k", declines: .memory()))
        hosts.configuration.open = { _, _, step in
            if installs {
                step(.installing)
                step(.checking)
            }
            throw RemoteServers.Failure.attachFailed("fake")
        }
        var failures: [RemoteServers.Failure?] = []
        hosts.onInstallFailed = { failures.append($1 as? RemoteServers.Failure) }
        await hosts.host("box").connectForFiles()
        #expect(failures == (installs ? [.attachFailed("fake")] : []))
    }

    /// Issue 1446: what the cards of a host read on, and why not.
    @Test
    func the_cards_know_a_connect_a_link_and_a_lost_host() async throws {
        try await withFakeHost { fake in
            fake.holdsConnect = true
            let connect = Task { await fake.host.connectAsking() }
            try await until { fake.connects == [true] }
            guard case .connecting = HostLink("fake", level: 0, hosts: fake.hosts) else {
                Issue.record("no connect runs")
                return
            }
            fake.releaseConnect()
            await connect.value
            guard case .link = HostLink("fake", level: 0, hosts: fake.hosts) else {
                Issue.record("no link")
                return
            }
            fake.host.drop()
            guard case .unreachable = HostLink("fake", level: 0, hosts: fake.hosts) else {
                Issue.record("a lost host is not out of reach")
                return
            }
        }
    }

    /// UI review 1487: the Disk card reads each 30 s, and it changes at once
    /// with each state of the host's link.
    @Test
    func the_disk_card_follows_each_state_of_the_link() async throws {
        try await withFakeHost { fake in
            let space = DiskReader.Space(available: 40 * 1024, total: 100 * 1024, volumeName: "/")
            let df = "Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/sda1 100 60 40 60% /"
            let link: @MainActor () -> HostLink.Status = { HostLink.status(of: "fake", hosts: fake.hosts) }
            let sampler = SystemSampler(
                reader: DiskReader(destination: "fake", directory: "/") { _, _, _ in
                    .init(output: ProtocolBin(Data(df.utf8)), code: 0)
                } link: { _ in link() },
                cadence: .seconds(3600),
                observesSystem: false,
                readsOnChangeOf: { link() }
            )
            let place = DiskCardContent.Place.host(destination: "fake", host: "fake", directory: "/")
            @MainActor
            func shown() -> DiskCardContent.State {
                DiskCardContent.state(place, readings: sampler.recentReadings, link: link())
            }
            let noServer = DiskCardContent.State.unavailable(.host(.noServer(host: "fake")))
            let noConnection = DiskCardContent.State.unavailable(.host(.noConnection(host: "fake")))

            // The first show is during the connect of the launch, which fails.
            fake.holdsConnect = true
            fake.fails = true
            let launch = Task { await fake.host.connectAsking() }
            try await until { fake.connects.count == 1 }
            let use = sampler.acquire { true }
            defer { sampler.release(use) }
            try await until { sampler.reads == 1 }
            #expect(shown() == .reading)
            fake.releaseConnect()
            await launch.value
            #expect(shown() == noConnection)

            // Connect.
            fake.holdsConnect = false
            fake.fails = false
            try await until { sampler.latest == .unreachable }
            await fake.host.connectAsking()
            try await until { shown() == .space(space) }

            // Declined, then installed.
            fake.host.drop()
            fake.hosts.decline("fake")
            #expect(shown() == noServer)
            try await until { sampler.latest == .noServer }
            fake.hosts.undecline("fake")
            await fake.host.connectAsking()
            try await until { sampler.latest == .space(space) }
            #expect(shown() == .space(space))

            // A lost host keeps its space for the span of the readings.
            fake.host.drop()
            try await until { sampler.latest == .unreachable }
            #expect(shown() == .space(space))
            #expect(DiskCardContent.state(place, readings: [.unreachable], link: link()) == noConnection)
        }
    }

    /// The panes run plain shells and the user declined nothing: the host has
    /// no build. It stays so when the connection is lost.
    @Test
    func the_cards_say_that_a_plain_host_has_no_server() async {
        let hosts = RemoteHosts(connections: .shared, servers: .shared, configuration: .init(key: "k", declines: .memory()))
        hosts.configuration.open = { _, _, _ in .plain(.init(controlPath: "/nowhere", isUsersOwn: false)) }
        await hosts.host("box").connectAsking()
        for _ in 0 ..< 2 {
            guard case .noServer = HostLink("box", level: 0, hosts: hosts) else {
                Issue.record("the plain host has a server")
                return
            }
            hosts.host("box").drop()
        }
    }

    @Test
    func more_file_panes_leave_a_live_link_alone() async throws {
        try await withFakeHost { fake in
            await fake.host.connectAsking()
            let link = try #require(fake.host.link)
            let panes = [fake.filePane(), fake.filePane(), fake.filePane()]
            try await Task.sleep(for: .milliseconds(1500))
            #expect(fake.host.link === link && link.connection.isOpen)
            #expect(panes.allSatisfy { $0.remoteLinkBadge == nil })
        }
    }

    // MARK: - Fixture

    private func until(seconds: TimeInterval = 20, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        if !condition() { Issue.record("timed out") }
    }

    /// The bundled server in a new runtime directory, and a host whose
    /// connect gives a link to it.
    private func withFakeHost(_ body: (FakeHost) async throws -> Void) async throws {
        let bundled = try #require(LocalServer.bundled, "bin/macterm missing from the built bundle. Run `mise run setup`.")
        let root = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appending(path: "mt-\(UInt32.random(in: 0 ... .max))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        var server = bundled
        server.directory = root.appending(path: "run", directoryHint: .isDirectory)
        server.stateDirectory = root.appending(path: "state", directoryHint: .isDirectory)
        let fake = FakeHost(server: server, directory: root.path)
        do {
            try await body(fake)
        } catch {
            await fake.cleanUp()
            throw error
        }
        await fake.cleanUp()
    }

    @MainActor
    private final class FakeHost {
        let server: LocalServer
        let directory: String
        let hosts: RemoteHosts
        /// The `prompts` of each connect, in order.
        private(set) var connects: [Bool] = []
        /// The destinations of each `hostLost`.
        private(set) var lost: [String] = []
        /// The destinations of each `connectionEnded`.
        private(set) var ended: [String] = []
        /// A connect waits for `releaseConnect`.
        var holdsConnect = false
        var fails = false
        /// The link pings its server, as a link over ssh does.
        var watches = false
        private var held: [CheckedContinuation<Void, Never>] = []
        private var steps: [@MainActor (RemoteHost.Step) -> Void] = []

        var host: RemoteHost {
            hosts.host("fake")
        }

        init(server: LocalServer, directory: String) {
            self.server = server
            self.directory = directory
            var configuration = RemoteHosts.Configuration(key: "k", declines: .memory())
            configuration.hostDidConnect = { _ in }
            hosts = RemoteHosts(connections: .shared, servers: .shared, configuration: configuration)
            hosts.configuration.hostLost = { [weak self] in self?.lost.append($0) }
            hosts.configuration.connectionEnded = { [weak self] in self?.ended.append($0) }
            hosts.configuration.open = { [weak self] _, prompts, step in
                guard let self else { throw CancellationError() }
                return try await connect(prompts: prompts, step: step)
            }
        }

        private func connect(prompts: Bool, step: @escaping @MainActor (RemoteHost.Step) -> Void) async throws -> RemoteHost.Opened {
            connects.append(prompts)
            steps.append(step)
            if holdsConnect {
                await withCheckedContinuation { held.append($0) }
            }
            if fails { throw RemoteServers.Failure.attachFailed("fake") }
            let connection = try await server.connect()
            let link = RemoteServers.Link(connection: connection, process: nil, installed: false, commands: 1)
            if watches { link.watch() }
            return .link(link)
        }

        func step(_ step: RemoteHost.Step) {
            steps.last?(step)
        }

        func releaseConnect() {
            holdsConnect = false
            let all = held
            held = []
            all.forEach { $0.resume() }
        }

        func pane() -> Pane {
            let pane = Pane(projectPath: "fake:\(directory)", projectID: UUID())
            let panes = panes
            panes.mutate { $0[pane.session] = pane }
            hosts.pane = { [panes] session in panes.value[session] }
            return pane
        }

        func filePane() -> Pane {
            let pane = Pane(projectPath: "fake:\(directory)", projectID: UUID(), markdown: "\(directory)/a.md")
            _ = hosts.host(of: pane)
            return pane
        }

        private let panes = LockedBox<[String: Pane]>([:])

        func waiters(_ pane: Pane) -> Int {
            host.waiterCount(for: pane.session)
        }

        func attachment(_ pane: Pane, prompts: Bool = true) async throws -> RemoteHost.Attachment {
            let host = try #require(hosts.host(of: pane))
            return try await host.attachment(for: pane.session, pane: pane, directory: directory, prompts: prompts)
        }

        func driver(_ pane: Pane, _ view: RecordingPaneHost) -> OneViewDriver {
            OneViewDriver(name: pane.session, surface: view, hosts: hosts, slowConnectAfter: .seconds(60))
        }

        /// Leaves no session and no server behind.
        func cleanUp() async {
            releaseConnect()
            guard let connection = try? ServerConnection.connect(path: server.socketPath) else { return }
            for session in await (try? connection.call(MactermProtocol.SessionList.self, .init()).sessions) ?? [] {
                _ = try? await connection.call(MactermProtocol.SessionKill.self, .init(id: session.id))
            }
            _ = try? await connection.call(MactermProtocol.ServerExit.self, .init())
            connection.close()
        }
    }
}
