import Foundation
@testable import Macterm
import Testing

@MainActor
struct RemoteHostsTests {
    // MARK: - Pure rules

    @Test
    func a_running_session_attaches_and_a_missing_one_is_made_only_when_it_never_ran_on_the_host() {
        func step(running: Bool = false, directory: String? = nil, justCreated: Bool = false) -> RemoteHosts.Step {
            RemoteHosts.step(running: running, sessionDirectory: directory, justCreated: justCreated, projectDirectory: "~/app")
        }
        #expect(step(running: true, directory: "/srv") == .attach)
        // A new pane, or one from before v2: a new session, no question.
        #expect(step() == .create(directory: "~/app"))
        // Its session ran on the host and is gone (a host restart): the
        // pane closes.
        #expect(step(directory: "/srv/app/src") == .gone)
        // The app made it a moment ago: it counts as made, in its folder.
        #expect(step(directory: "/srv/app/src", justCreated: true) == .create(directory: "/srv/app/src"))
    }

    @Test
    func a_pane_that_closed_ends_its_view_and_a_local_pane_has_no_host() async throws {
        let hosts = RemoteHosts(connections: .shared, servers: .shared, configuration: .init(key: "k", declines: .memory()))
        hosts.pane = { _ in nil }
        let view = RecordingPaneHost()
        let driver = OneViewDriver(name: "macterm-x-1", surface: view, hosts: hosts)
        defer { driver.stop() }
        driver.start()
        try await view.waitFor { $0.exit != nil }
        // A local pane has no host: its view ends too.
        let local = Pane(projectPath: "/tmp", projectID: UUID())
        #expect(hosts.host(of: local) == nil)
        hosts.pane = { _ in local }
        let localView = RecordingPaneHost()
        let localDriver = OneViewDriver(name: local.session, surface: localView, hosts: hosts)
        defer { localDriver.stop() }
        localDriver.start()
        try await localView.waitFor { $0.exit != nil }
    }

    // MARK: - Against a local sshd

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func one_login_serves_every_pane_and_the_host_foreground_reaches_the_pane() async throws {
        try await withSSHDHost { host in
            let fixture = Fixture(host)
            let panes = (0 ..< 3).map { _ in fixture.pane() }
            var running: [Fixture.Running] = []
            defer { running.forEach { $0.stop() } }
            for pane in panes {
                let session = try await fixture.start(pane)
                running.append(session)
                session.type("printf 'ready-%s\\n' \(pane.session)\n")
                try await session.host.waitFor { $0.screen.contains("ready-\(pane.session)") }
                #expect(pane.hostSessionDirectory == fixture.directory)
            }
            #expect(host.sshd.acceptedLogins() == 1)
            #expect(host.connections.logins["box"] == 1)

            // The host pushes the foreground of the session on the channel,
            // so a program names the tab and shows its logo with no probe.
            running[0].type("sleep 30\n")
            try await running[0].host.waitFor { $0.foreground?.idle == false }
        }
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func the_shells_pid_reaches_the_pane_and_the_host_reads_its_folder() async throws {
        try await withSSHDHost { host in
            let fixture = Fixture(host)
            let session = try await fixture.start(fixture.pane())
            defer { session.stop() }
            // The session's `state` message passes the driver's forward
            // (UI review 0631: it was dropped, so the pid never came).
            try await session.host.waitFor { $0.shellPid != nil }
            let pid = try #require(session.host.snapshot().shellPid.flatMap { Int32(exactly: $0) })
            session.type("mkdir -p sub && cd sub && printf 'in-%s\\n' sub\n")
            try await session.host.waitFor { $0.screen.contains("in-sub") }
            let folder = try #require(await fixture.hosts.processFolder(pid: pid, destination: "box"))
            let expected = URL(fileURLWithPath: fixture.directory).appendingPathComponent("sub").resolvingSymlinksInPath().path
            #expect(URL(fileURLWithPath: folder).resolvingSymlinksInPath().path == expected, "the folder of the shell after its cd")
        }
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_background_read_runs_on_the_hosts_server_with_no_login_of_its_own() async throws {
        try await withSSHDHost { host in
            let fixture = Fixture(host)
            // No connection yet: a background read never logs in.
            #expect(await fixture.hosts.run(["/bin/sh", "-c", "true"], destination: "box", timeout: .seconds(5)) == nil)
            #expect(host.sshd.acceptedLogins() == 0)

            _ = try await fixture.attach(fixture.pane())
            #expect(fixture.ready == ["box"])
            let result = try #require(
                await fixture.hosts.run(["/bin/sh", "-c", "printf read-%s ok; exit 3"], destination: "box", timeout: .seconds(5))
            )
            #expect(String(decoding: result.output.bytes, as: UTF8.self) == "read-ok")
            #expect(result.code == 3)
            #expect(host.sshd.acceptedLogins() == 1)
        }
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_dropped_link_waits_dimmed_and_heals_on_a_trigger() async throws {
        try await withSSHDHost { host in
            let fixture = Fixture(host)
            let pane = fixture.pane()
            let first = try await fixture.start(pane)
            defer { first.stop() }
            first.type("printf 'before-%s\\n' drop\n")
            try await first.host.waitFor { $0.screen.contains("before-drop") }

            // The link drops: the channel ends, and the driver reports it.
            host.sshd.dropConnections()
            try await first.host.waitFor { $0.linkLost > 0 }
            // No line goes into the pane: its badge shows the state.
            fixture.host.lost(pane.session, pane: pane)
            #expect(pane.isRemoteLinkLost)
            #expect(pane.isDisconnected)
            #expect(fixture.lostHosts == ["box"])

            // The sweep wakes the pane; it logs in again with no question and
            // attaches to the same session, which replays its screen.
            #expect(try await fixture.sweep(pane) == false)
            let second = try await fixture.start(pane, prompts: false)
            defer { second.stop() }
            try await second.host.waitFor { $0.screen.contains("before-drop") }
            #expect(!pane.isRemoteLinkLost)
            #expect(host.sshd.acceptedLogins() == 2)
        }
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_host_that_stops_answering_on_the_roaming_link_is_quiet_until_it_answers_again() async throws {
        try await withSSHDHost { host in
            let fixture = Fixture(host, roaming: true)
            let pane = fixture.pane()
            let first = try await fixture.start(pane)
            defer { first.stop() }
            // The roaming link opens in the background and becomes the
            // host's link.
            let link = try await fixture.roamingLink(for: pane)
            #expect(fixture.hosts.quietDestinations.isEmpty)

            // The host's server stops: no packet comes back over UDP.
            let server = try host.serverPID()
            #expect(kill(server, SIGSTOP) == 0)
            defer { kill(server, SIGCONT) }
            var deadline = Date().addingTimeInterval(20)
            while !fixture.hosts.quietDestinations.contains("box"), Date() < deadline {
                try await Task.sleep(for: .milliseconds(200))
            }
            #expect(fixture.hosts.quietDestinations == ["box"])

            // The server goes on: the next keepalive comes back.
            #expect(kill(server, SIGCONT) == 0)
            deadline = Date().addingTimeInterval(20)
            while !fixture.hosts.quietDestinations.isEmpty, Date() < deadline {
                try await Task.sleep(for: .milliseconds(200))
            }
            #expect(fixture.hosts.quietDestinations.isEmpty)
            // The same link heals: it was not dropped and opened again.
            #expect(try await fixture.attach(pane).link === link)
        }
    }

    /// 0685: on a loaded CI runner, the first open of the roaming link
    /// passed a time limit, and the host kept its ssh link until its next
    /// connect. A failed open now tries again.
    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_roaming_link_whose_first_open_fails_opens_on_the_next_try() async throws {
        try await withSSHDHost { host in
            // The first try uses a key that the host does not know, so its
            // handshake fails at the time limit on any machine.
            let fixture = Fixture(host, roaming: true, wrongKey: { $0 == 0 })
            let pane = fixture.pane()
            let connect = Date()
            let first = try await fixture.start(pane)
            defer { first.stop() }
            let link = try await fixture.roamingLink(for: pane)
            #expect(Date().timeIntervalSince(connect) >= 5, "the second try waits RoamingLink.retryAfter")
            // A new pane attaches over it.
            let next = fixture.pane()
            let running = try await fixture.start(next)
            defer { running.stop() }
            #expect(try await fixture.attach(next).link === link)
        }
    }

    /// 0329: a pane on the roaming link kept a live look while its host
    /// heard nothing, until the link ended after 5 minutes. A quiet link now
    /// gives it the badge and the faint cursor. The channel stays, so the
    /// badge goes with no try when the host answers again.
    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_pane_on_a_quiet_roaming_link_looks_lost_until_the_host_answers_again() async throws {
        try await withSSHDHost { host in
            let fixture = Fixture(host, roaming: true)
            // The first pane attaches over ssh, before the roaming link
            // opens. It stays on the ssh standby.
            let first = fixture.pane()
            let opener = try await fixture.start(first)
            defer { opener.stop() }
            // A pane with no channel asks until the roaming link is the
            // host's link.
            let probe = fixture.pane()
            _ = try await fixture.roamingLink(for: probe)

            // A new pane attaches over the roaming link.
            let pane = fixture.pane()
            let running = try await fixture.start(pane)
            defer { running.stop() }
            running.type("printf 'before-%s\\n' freeze\n")
            try await running.host.waitFor { $0.screen.contains("before-freeze") }
            #expect(pane.remoteLinkBadge == nil)
            #expect(!pane.looksRemoteLinkLost)
            let file = Pane(projectPath: pane.projectPath, projectID: UUID(), markdown: "/tmp/a.md")
            _ = fixture.hosts.host(of: file)
            #expect(file.remoteLinkBadge == nil)
            let document = host.home.appending(path: "a.md")
            try Data("# A".utf8).write(to: document)
            let remote = RemoteFile(destination: "box", path: document.path(percentEncoded: false))
            let view = MarkdownView(url: remote.url, hosts: fixture.hosts)
            await view.waitForLoad()
            #expect(view.content == .text("# A"))

            // The host's server stops: the link becomes quiet, and the pane
            // looks lost. It is not lost: the sweep tries nothing for it.
            let server = try host.serverPID()
            #expect(kill(server, SIGSTOP) == 0)
            defer { kill(server, SIGCONT) }
            var deadline = Date().addingTimeInterval(20)
            while pane.remoteLinkBadge == nil, Date() < deadline {
                try await Task.sleep(for: .milliseconds(200))
            }
            #expect(fixture.hosts.quietDestinations == ["box"])
            #expect(pane.isRemoteLinkQuiet)
            #expect(pane.remoteLinkBadge == .lost)
            #expect(pane.looksRemoteLinkLost)
            #expect(!pane.isRemoteLinkLost)
            #expect(!pane.isDisconnected)
            // A pane on the ssh standby gets no sign from the quiet link,
            // and neither does a session that the host does not know.
            #expect(!first.isRemoteLinkQuiet)
            #expect(!fixture.host.isOnQuietLink("no-such-session"))
            // A pane that shows a file looks lost too. Connect asks the
            // host over the quiet link, then over ssh. The link stays.
            #expect(file.remoteLinkBadge == .lost && !file.isDisconnected)
            await fixture.host.connectForFiles()
            #expect(file.remoteLinkBadge == .reconnecting)
            // The ssh login past the link gets no answer either.
            deadline = Date().addingTimeInterval(60)
            while file.remoteLinkBadge != .lost, Date() < deadline {
                try await Task.sleep(for: .milliseconds(200))
            }
            #expect(file.remoteLinkBadge == .lost)
            // Connect on the project screen does the same for a terminal pane.
            let bar = try #require(LostHost.hosts(of: [pane]).first)
            #expect(bar.badge == .lost)
            bar.connect()
            #expect(bar.badge == .reconnecting)
            // Reload does the same, and its text stays (UI review 1173).
            // The ssh login past the link gets no answer either.
            deadline = Date().addingTimeInterval(60)
            while file.remoteLinkBadge != .lost, Date() < deadline {
                try await Task.sleep(for: .milliseconds(200))
            }
            #expect(file.remoteLinkBadge == .lost)
            try Data("# B".utf8).write(to: document)
            view.reload()
            #expect(file.remoteLinkBadge == .reconnecting)
            #expect(view.content == .text("# A"))

            // The server goes on: the badge goes, and the same channel is
            // live again.
            #expect(kill(server, SIGCONT) == 0)
            deadline = Date().addingTimeInterval(20)
            while pane.remoteLinkBadge != nil, Date() < deadline {
                try await Task.sleep(for: .milliseconds(200))
            }
            #expect(pane.remoteLinkBadge == nil)
            #expect(!pane.looksRemoteLinkLost)
            deadline = Date().addingTimeInterval(20)
            while file.remoteLinkBadge != nil, Date() < deadline {
                try await Task.sleep(for: .milliseconds(200))
            }
            #expect(file.remoteLinkBadge == nil)
            #expect(try await MarkdownMediaTests.poll { view.content == .text("# B") })
            running.type("printf 'after-%s\\n' freeze\n")
            try await running.host.waitFor { $0.screen.contains("after-freeze") }
            // No pane became lost, so no try ran.
            #expect(fixture.lostHosts.isEmpty)
            #expect(!pane.isRemoteLinkLost)
        }
    }

    /// 1335: the server of a host that restarted never answers on the roaming
    /// link, which stays open for `LinkTransport.deadAfter` (5 minutes). A
    /// key or Connect asked only over it, so the login never asked. Now ssh
    /// logs in past it.
    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)), arguments: Ask.allCases)
    func the_user_logs_in_past_the_dead_roaming_link_of_a_host_that_restarted(ask: Ask) async throws {
        try await withSSHDHost(passphrase: "open-sesame") { host in
            let fixture = Fixture(host, roaming: true)
            let first = try await fixture.start(fixture.pane())
            defer { first.stop() }
            let pane = fixture.pane()
            let link = try await fixture.roamingLink(for: pane)
            let running = try await fixture.start(pane)
            defer { running.stop() }
            let questions = host.askpassQuestions

            // The host restarts: its server and each ssh connection end.
            #expect(try kill(host.serverPID(), SIGKILL) == 0)
            host.sshd.dropConnections()
            #expect(try await Self.poll(for: .seconds(20)) { fixture.host.isQuiet })

            // A try that may not ask changes nothing.
            await #expect(throws: RemoteHost.Failure.self) { try await fixture.attach(pane, prompts: false) }
            #expect(host.askpassQuestions == questions)
            #expect(fixture.host.link === link)

            switch ask {
            case .connect:
                fixture.host.setLinkState(of: pane.session, lost: false, reconnecting: false)
                let bar = try #require(LostHost.hosts(of: [pane]).first)
                bar.connect()
                #expect(bar.badge == .reconnecting)
                #expect(try await Self.poll(for: .seconds(30)) { fixture.host.link.map { $0 !== link } ?? false })
            case .key:
                #expect(try await fixture.attach(pane).link !== link)
            case .keyDuringAnAutomaticTry:
                let attachment = Task { try await fixture.attach(pane, prompts: false).link }
                try await Task.sleep(for: .milliseconds(500))
                fixture.host.retry(pane.session)
                #expect(try await attachment.value !== link)
            }
            #expect(host.askpassQuestions == questions + 1)
            #expect(!link.connection.isOpen)
            #expect(!fixture.host.isQuiet)
        }
    }

    enum Ask: CaseIterable {
        case key
        /// The driver waits for its automatic try, not for a key.
        case keyDuringAnAutomaticTry
        /// Connect on the project screen, for a pane whose channel is on the
        /// quiet link and that is not lost.
        case connect
    }

    /// 1345: a pane whose channel is on the quiet link is not lost, so its
    /// driver runs on. Its keys went only into the stream, which a host that
    /// restarted never reads.
    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_key_in_a_pane_on_the_dead_roaming_link_asks_for_the_login() async throws {
        try await withSSHDHost(passphrase: "open-sesame") { host in
            let fixture = Fixture(host, roaming: true)
            let link = try await fixture.roamingLink(for: fixture.pane())
            let pane = fixture.pane()
            fixture.hosts.pane = { _ in pane }
            let view = RecordingPaneHost()
            let driver = RemotePaneDriver(name: pane.session, hosts: fixture.hosts)
            defer { driver.stop() }
            let route = try #require(driver.start(showing: [view]).first)
            try await view.waitFor { $0.resets > 0 }
            route.sendInput(Data("printf 'before-%s\\n' restart\n".utf8))
            try await view.waitFor { $0.screen.contains("before-restart") }

            #expect(try kill(host.serverPID(), SIGKILL) == 0)
            host.sshd.dropConnections()
            #expect(try await Self.poll(for: .seconds(20)) { fixture.host.isOnQuietLink(pane.session) })
            #expect(!pane.isRemoteLinkLost)
            #expect(pane.remoteLinkBadge == .lost)

            let logins = LockedBox<[Bool]>([])
            fixture.hosts.configuration.open = { _, prompts, _ in
                logins.mutate { $0.append(prompts) }
                throw SSHConnections.Failure.cancelled
            }
            // What the terminal writes by itself asks nothing.
            route.sendInput(Data("\u{1B}[I".utf8))
            try await Task.sleep(for: .seconds(5))
            #expect(logins.value.isEmpty)
            #expect(pane.remoteLinkBadge == .lost)

            route.sendInput(Data("l".utf8))
            #expect(try await Self.poll(for: .seconds(2)) { pane.remoteLinkBadge == .reconnecting })
            #expect(try await Self.poll(for: .seconds(8)) { logins.value == [true] && pane.remoteLinkBadge == .lost })
            // The focus comes back after the Cancel: no second question.
            route.sendInput(Data("\u{1B}[I".utf8))
            try await Task.sleep(for: .seconds(5))
            #expect(logins.value == [true])
            #expect(fixture.host.link === link)

            // The next key asks again, and the login brings the pane back.
            fixture.hosts.configuration.open = nil
            let questions = host.askpassQuestions
            route.sendInput(Data("\r".utf8))
            #expect(try await Self.poll(for: .seconds(30)) { fixture.host.link.map { $0 !== link } ?? false })
            #expect(host.askpassQuestions == questions + 1)
            #expect(!link.connection.isOpen)
            // The pane left the dead link: it waits for the sweep, as each
            // lost pane of a host that connects.
            #expect(try await Self.poll(for: .seconds(10)) { pane.isRemoteLinkLost })
            try await fixture.untilWaiting(pane)
            fixture.hosts.reconnect(["box"], answered: true)
            #expect(try await Self.poll(for: .seconds(20)) { pane.remoteLinkBadge == nil })
        }
    }

    /// A Cancel of the login past the roaming link keeps the link, and a pane
    /// that asked before the Cancel does not ask again after it.
    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_cancel_of_the_login_past_the_roaming_link_is_the_answer_for_every_pane() async throws {
        try await withSSHDHost { host in
            let fixture = Fixture(host, roaming: true)
            let pane = fixture.pane()
            let first = try await fixture.start(pane)
            defer { first.stop() }
            let link = try await fixture.roamingLink(for: pane)
            let server = try host.serverPID()
            #expect(kill(server, SIGSTOP) == 0)
            defer { kill(server, SIGCONT) }
            #expect(try await Self.poll(for: .seconds(20)) { fixture.host.isQuiet })

            let logins = LockedBox<[Bool]>([])
            fixture.hosts.configuration.open = { _, prompts, _ in
                logins.mutate { $0.append(prompts) }
                throw SSHConnections.Failure.cancelled
            }
            let other = fixture.pane()
            let one = Task { try await fixture.attach(pane).link }
            // Its request over the link ends after the Cancel.
            try await Task.sleep(for: .seconds(1))
            let two = Task { try await fixture.attach(other).link }
            await #expect(throws: RemoteHost.Failure.self) { _ = try await one.value }
            await #expect(throws: RemoteHost.Failure.self) { _ = try await two.value }
            #expect(logins.value == [true])
            #expect(pane.isRemoteLinkLost && other.isRemoteLinkLost)

            // The next key asks again.
            await #expect(throws: RemoteHost.Failure.self) { try await fixture.attach(pane) }
            #expect(logins.value == [true, true])

            #expect(fixture.host.link === link)
            #expect(kill(server, SIGCONT) == 0)
            #expect(try await Self.poll(for: .seconds(20)) { !fixture.host.isQuiet })
            #expect(try await fixture.attach(pane, prompts: false).link === link)
        }
    }

    /// 0381: a pane that became lost while the host's server was frozen
    /// attached only at the next backoff step (up to 60 s) or at a key. The
    /// quiet roaming link that hears the host again is the sign that the
    /// host answers: the app hears it once, and the sweep's try attaches
    /// the pane with no key.
    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_lost_pane_attaches_with_no_key_soon_after_its_quiet_host_answers_again() async throws {
        try await withSSHDHost { host in
            let fixture = Fixture(host, roaming: true)
            let pane = fixture.pane()
            fixture.hosts.pane = { _ in pane }
            let first = try await fixture.start(pane)
            defer { first.stop() }
            first.type("printf 'before-%s\\n' freeze\n")
            try await first.host.waitFor { $0.screen.contains("before-freeze") }
            _ = try await fixture.roamingLink(for: pane)

            // The host's server stops, and the host becomes quiet. The pane
            // reports its link lost, as a driver does when the ping of the
            // ssh standby fails.
            let server = try host.serverPID()
            #expect(kill(server, SIGSTOP) == 0)
            defer { kill(server, SIGCONT) }
            fixture.host.lost(pane.session, pane: pane)
            var deadline = Date().addingTimeInterval(20)
            while !fixture.hosts.quietDestinations.contains("box"), Date() < deadline {
                try await Task.sleep(for: .milliseconds(200))
            }
            #expect(fixture.hosts.quietDestinations == ["box"])

            // A sweep's try while the host is down fails, and asks nothing.
            let wait = Task { try await fixture.host.nextTry(for: pane.session) }
            try await fixture.untilWaiting(pane)
            fixture.hosts.reconnect(["box"])
            #expect(pane.isRemoteReconnecting)
            #expect(try await wait.value == false)
            await #expect(throws: RemoteHost.Failure.self) { try await fixture.attach(pane, prompts: false) }
            #expect(pane.isRemoteLinkLost)
            #expect(fixture.answered.isEmpty)

            // The server goes on. The host answers once, within a few
            // keepalives.
            #expect(kill(server, SIGCONT) == 0)
            let healed = Date()
            deadline = healed.addingTimeInterval(10)
            while fixture.answered.isEmpty, Date() < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(fixture.answered == ["box"])

            // What the sweep does then (`AppState.lostDestinations`, then the
            // host with its backoff cleared): a try with no key. The pane
            // attaches to its session, which replays its screen.
            #expect(try await fixture.sweep(pane, answered: true) == false)
            let second = try await fixture.start(pane, prompts: false)
            defer { second.stop() }
            try await second.host.waitFor { $0.screen.contains("before-freeze") }
            #expect(!pane.isRemoteLinkLost)
            #expect(Date().timeIntervalSince(healed) < 10)
            #expect(fixture.answered == ["box"])
        }
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_pane_lost_in_a_short_freeze_attaches_with_no_key_soon_after_the_host_answers() async throws {
        try await withSSHDHost { host in
            let fixture = Fixture(host, roaming: true)
            let pane = fixture.pane()
            fixture.hosts.pane = { _ in pane }
            let first = try await fixture.start(pane)
            defer { first.stop() }
            first.type("printf 'before-%s\\n' pause\n")
            try await first.host.waitFor { $0.screen.contains("before-pause") }
            _ = try await fixture.roamingLink(for: pane)
            #expect(fixture.answered.isEmpty)

            // The host's server stops for less than `quietAfter`. The pane
            // reports its link lost, as a driver does when the ping of the
            // ssh standby fails (after about 6 s). The link never becomes
            // quiet.
            let server = try host.serverPID()
            #expect(kill(server, SIGSTOP) == 0)
            defer { kill(server, SIGCONT) }
            fixture.host.lost(pane.session, pane: pane)
            try await Task.sleep(for: .milliseconds(LinkTransport.answersAfter + 500))
            #expect(fixture.hosts.quietDestinations.isEmpty)
            #expect(pane.isRemoteLinkLost)
            #expect(fixture.answered.isEmpty)

            // The server goes on. The host answers once, within about one
            // keepalive.
            #expect(kill(server, SIGCONT) == 0)
            let resumed = Date()
            let deadline = resumed.addingTimeInterval(10)
            while fixture.answered.isEmpty, Date() < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(fixture.answered == ["box"])
            let answered = Date()
            #expect(answered.timeIntervalSince(resumed) < 5)

            // What the sweep does then: a try with no key. The pane attaches
            // within about 5 s, and its session replays its screen.
            #expect(try await fixture.sweep(pane, answered: true) == false)
            let second = try await fixture.start(pane, prompts: false)
            defer { second.stop() }
            try await second.host.waitFor { $0.screen.contains("before-pause") }
            #expect(!pane.isRemoteLinkLost)
            #expect(Date().timeIntervalSince(answered) < 5)
            #expect(fixture.answered == ["box"])
        }
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_killed_ssh_connection_dims_the_pane_and_a_key_connects_again() async throws {
        try await withSSHDHost { host in
            try await lostConnection(host, signal: "TERM", byKey: true)
        }
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_hung_ssh_connection_dims_the_pane_and_a_key_connects_again() async throws {
        try await withSSHDHost { host in
            try await lostConnection(host, signal: "STOP", byKey: true)
        }
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_killed_ssh_connection_connects_again_by_itself() async throws {
        try await withSSHDHost { host in
            try await lostConnection(host, signal: "TERM", byKey: false)
        }
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_slow_try_shows_reconnecting_until_the_pane_attaches() async throws {
        try await withSSHDHost { host in
            try await lostConnection(host, signal: "TERM", byKey: false, slowTry: true)
        }
    }

    /// After a restart of the app, a pane whose session ran on the host
    /// connects for the first time. A slow connect shows `Reconnecting`, and
    /// the attach clears it. A new pane in the same connect shows nothing.
    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_slow_first_connect_of_a_restored_pane_shows_reconnecting() async throws {
        try await withSSHDHost { host in
            let before = Fixture(host)
            let restored = before.pane()
            before.hosts.pane = { _ in restored }
            let first = RemotePaneDriver(name: restored.session, hosts: before.hosts)
            first.start(showing: [RecordingPaneHost()])
            let deadline = Date().addingTimeInterval(30)
            while restored.hostSessionDirectory == nil, Date() < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(restored.hostSessionDirectory == before.directory)
            // The app quits: the channel and the login end, the session stays.
            first.stop()
            host.sshd.dropConnections()

            // The next login takes 4 s to reach the host.
            try host.sshd.addToConfig("ProxyCommand /bin/sh -c 'sleep 4; exec /usr/bin/nc %h %p'")
            let after = Fixture(host)
            let fresh = after.pane()
            after.hosts.pane = { $0 == restored.sessionName ? restored : fresh }
            let views = [RecordingPaneHost(), RecordingPaneHost()]
            let drivers = [restored, fresh].map { pane in
                RemotePaneDriver(name: pane.session, hosts: after.hosts, slowConnectAfter: .seconds(1))
            }
            defer { drivers.forEach { $0.stop() } }
            for (driver, view) in zip(drivers, views) {
                driver.start(showing: [view])
            }
            try await Task.sleep(for: .seconds(2))
            #expect(restored.remoteLinkBadge == .reconnecting)
            #expect(!restored.isRemoteLinkLost)
            #expect(fresh.remoteLinkBadge == nil)

            try await views[0].waitFor { $0.resets > 0 }
            try await views[1].waitFor { $0.resets > 0 }
            let attached = Date().addingTimeInterval(10)
            while restored.remoteLinkBadge != nil, Date() < attached {
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(restored.remoteLinkBadge == nil)
            #expect(fresh.remoteLinkBadge == nil)
        }
    }

    /// A lost pane runs the app's sweep: the default `hostLost` posts the
    /// host on the next turn of the main queue, after the pane waits for its
    /// try.
    @Test
    func a_lost_pane_names_its_host_to_the_sweep() async throws {
        let configuration = RemoteHosts.Configuration(key: nil, declines: .memory())
        let objects = LockedBox<[String]>([])
        let observer = NotificationCenter.default.addObserver(forName: .remoteLinkDidStop, object: nil, queue: nil) { note in
            if let object = note.object as? String { objects.mutate { $0.append(object) } }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let destination = "host-\(UUID().uuidString)"
        configuration.hostLost(destination)
        #expect(!objects.value.contains(destination))
        let deadline = Date().addingTimeInterval(5)
        while !objects.value.contains(destination), Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(objects.value.contains(destination))
    }

    /// The first connect of a pane that came back after a restart fails
    /// after a slow start: the badge changes from `Reconnecting` to
    /// `Connection Lost`, and the failure is a failed try, so the sweep
    /// waits its backoff before the next try.
    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_failed_slow_first_connect_of_a_restored_pane_shows_connection_lost() async throws {
        try await withSSHDHost { host in
            let fixture = Fixture(host)
            let pane = fixture.pane()
            // The session ran on the host before the restart.
            pane.hostSessionDirectory = fixture.directory
            fixture.hosts.pane = { _ in pane }
            // The login fails after 4 s.
            try host.sshd.addToConfig("ProxyCommand /bin/sh -c 'sleep 4; exit 1'")
            let driver = RemotePaneDriver(name: pane.session, hosts: fixture.hosts, slowConnectAfter: .seconds(1))
            defer { driver.stop() }
            driver.start(showing: [RecordingPaneHost()])
            try await Task.sleep(for: .seconds(2))
            #expect(pane.remoteLinkBadge == .reconnecting)
            let deadline = Date().addingTimeInterval(30)
            while pane.remoteLinkBadge != .lost, Date() < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(pane.remoteLinkBadge == .lost)
            // A failed try: the sweep waits the host's backoff.
            #expect(fixture.host.backoff.nextAttempt != nil)
        }
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func an_automatic_try_asks_nothing_and_a_key_logs_in() async throws {
        try await withSSHDHost(passphrase: "open sesame") { host in
            try await lostConnection(host, signal: "TERM", byKey: false, needsLogin: true)
        }
    }

    /// Two windows show one pane. The link stops with nothing typed; then a
    /// key, or the sweep with no key, brings both views back. `needsLogin`:
    /// the key has a passphrase, so the sweep's quiet try fails and asks
    /// nothing, and only a key logs in.
    private func lostConnection(
        _ host: SSHDHost,
        signal: String,
        byKey: Bool,
        needsLogin: Bool = false,
        slowTry: Bool = false
    ) async throws {
        let fixture = Fixture(host)
        let pane = fixture.pane()
        fixture.hosts.pane = { _ in pane }
        let left = RecordingPaneHost()
        let right = RecordingPaneHost()
        // One driver for the pane, with a view for each window.
        let driver = RemotePaneDriver(name: pane.session, hosts: fixture.hosts)
        defer { driver.stop() }
        let routes = driver.start(showing: [left, right])
        try await left.waitFor { $0.resets > 0 }
        routes[0].sendInput(Data("printf 'before-%s\\n' kill\n".utf8))
        try await left.waitFor { $0.screen.contains("before-kill") }
        try await right.waitFor { $0.screen.contains("before-kill") }
        // The first attach's lead message marks the folder: the session ran.
        #expect(pane.hostSessionDirectory == fixture.directory)
        let resets = [left.snapshot().resets, right.snapshot().resets]
        let questions = host.askpassQuestions

        try host.signalConnection(signal: signal)
        let deadline = Date().addingTimeInterval(20)
        while !pane.isRemoteLinkLost, Date() < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(pane.remoteLinkBadge == .lost)
        #expect(fixture.lostHosts.contains("box"))
        // The badge shows it: no line goes into either view.
        #expect(!left.snapshot().screen.contains("onnection"))
        #expect(!right.snapshot().screen.contains("onnection"))

        if needsLogin {
            // The sweep's try asks nothing, fails, and the badge says so.
            try await fixture.untilWaiting(pane)
            fixture.hosts.reconnect(["box"])
            #expect(pane.isRemoteReconnecting)
            while pane.isRemoteReconnecting, Date() < deadline.addingTimeInterval(20) {
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(pane.isRemoteLinkLost && !pane.isRemoteReconnecting)
            #expect(host.askpassQuestions == questions)
        }
        if needsLogin {
            // The focus that comes back after a Cancel starts nothing.
            routes[0].sendInput(Data("\u{1B}[I".utf8))
            try await Task.sleep(for: .seconds(1))
            #expect(pane.isRemoteLinkLost && !pane.isRemoteReconnecting)
            #expect(host.askpassQuestions == questions)
        }
        if byKey || needsLogin {
            // A key starts a try at once, and its bytes are dropped: they
            // were typed at a stale screen.
            routes[0].sendInput(Data("printf 'dropped-%s\\n' key\n".utf8))
        } else {
            // The sweep, with no key.
            if slowTry {
                // The next login takes 3 s to reach the host.
                try host.sshd.addToConfig("ProxyCommand /bin/sh -c 'sleep 3; exec /usr/bin/nc %h %p'")
            }
            try await fixture.untilWaiting(pane)
            fixture.hosts.reconnect(["box"])
            #expect(pane.remoteLinkBadge == .reconnecting)
            if slowTry {
                try await Task.sleep(for: .seconds(1))
                // Still trying: the badge says so, in every view of the pane.
                #expect(pane.remoteLinkBadge == .reconnecting)
            }
        }
        // Both views attach to the same session again.
        while pane.isRemoteLinkLost || pane.isRemoteReconnecting, Date() < deadline.addingTimeInterval(40) {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(!pane.isRemoteLinkLost && !pane.isRemoteReconnecting)
        if needsLogin { #expect(host.askpassQuestions > questions) }
        routes[0].sendInput(Data("printf 'after-%s\\n' key\n".utf8))
        try await left.waitFor { $0.screen.contains("after-key") }
        try await right.waitFor { $0.screen.contains("after-key") }
        #expect(!left.snapshot().screen.contains("dropped-key"))
        // Both views resumed: the screen and the scrollback stay, and no
        // byte comes twice.
        for (view, before) in zip([left, right], resets) {
            let state = view.snapshot()
            #expect(state.resets == before)
            #expect(state.screen.components(separatedBy: "before-kill").count == 2)
        }
        #expect(host.sshd.acceptedLogins() == 2)
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_key_in_one_lost_pane_brings_back_every_lost_pane_of_the_host() async throws {
        try await withSSHDHost { host in
            let fixture = Fixture(host)
            let left = fixture.pane()
            let right = fixture.pane()
            let first = try await fixture.start(left)
            defer { first.stop() }
            let second = try await fixture.start(right)
            defer { second.stop() }
            second.type("printf 'right-%s\\n' up\n")
            try await second.host.waitFor { $0.screen.contains("right-up") }

            host.sshd.dropConnections()
            try await first.host.waitFor { $0.linkLost > 0 }
            try await second.host.waitFor { $0.linkLost > 0 }
            for pane in [left, right] {
                fixture.host.lost(pane.session, pane: pane)
                #expect(pane.isRemoteLinkLost)
            }
            let rightWait = Task { try await fixture.host.nextTry(for: right.session) }
            try await fixture.untilWaiting(right)

            // A key in the left pane logs in again. The link that came back
            // is a trigger: the sweep wakes the right pane, which attaches
            // with no key and no second login.
            let logins = fixture.connected.count
            let again = try await fixture.start(left)
            defer { again.stop() }
            #expect(fixture.connected.dropFirst(logins) == ["box"])
            #expect(fixture.host.waiterCount(for: right.session) == 1)
            fixture.hosts.reconnect(["box"])
            #expect(try await rightWait.value == false)
            let rightAgain = try await fixture.start(right, prompts: false)
            defer { rightAgain.stop() }
            try await rightAgain.host.waitFor { $0.screen.contains("right-up") }
            #expect(!right.isRemoteLinkLost)
            #expect(host.sshd.acceptedLogins() == 2)
        }
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_pane_whose_session_is_gone_from_the_host_closes() async throws {
        try await withSSHDHost { host in
            // The host restarts at once: no grace for a new session.
            let fixture = Fixture(host, creationGrace: 0)
            let pane = fixture.pane()
            let first = try await fixture.start(pane)
            first.type("printf 'up-%s\\n' 1\n")
            try await first.host.waitFor { $0.screen.contains("up-1") }
            first.stop()
            #expect(pane.hostSessionDirectory == fixture.directory)

            // The host restarts: its server and sessions are gone, so the
            // pane closes. No new shell takes its place.
            try await host.stopServer()
            #expect(try await fixture.ask(pane).isEnded)
        }
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_second_view_that_asks_before_the_new_session_starts_makes_it_too() async throws {
        try await withSSHDHost { host in
            let fixture = Fixture(host)
            let pane = fixture.pane()
            _ = try await fixture.attach(pane)
            // No attach yet: the folder does not count.
            #expect(pane.hostSessionDirectory == nil)
            // The first pane has not made its session yet: the host has no
            // session. A second window's view of the pane asks now.
            let (_, create) = try await fixture.attach(pane)
            #expect(create == fixture.directory)
        }
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_pane_whose_create_never_attached_is_made_again_and_not_closed() async throws {
        try await withSSHDHost { host in
            // The grace is over at once, as after a failed create.
            let fixture = Fixture(host, creationGrace: 0)
            let pane = fixture.pane()
            _ = try await fixture.attach(pane)
            // The create never ran: the pane asks again, and gets a new
            // session, not a close.
            let (_, create) = try await fixture.attach(pane)
            #expect(create == fixture.directory)
            #expect(pane.hostSessionDirectory == nil)
        }
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_new_session_gets_the_folder_and_the_settled_terminal_environment_from_the_host() async throws {
        try await withSSHDHost { host in
            let fixture = Fixture(host)
            let pane = fixture.pane()
            let (link, create) = try await fixture.attach(pane)
            let directory = try #require(create)
            let made = try #require(await fixture.hosts.createLaunch(link: link, directory: directory))
            #expect(made.note == nil)
            #expect(made.launch.cwd?.hasPrefix("/") == true)
            #expect(made.launch.env.contains("COLORTERM=truecolor"))
            #expect(made.launch.env.contains("TERM_PROGRAM=ghostty"))
            #expect(made.launch.env.contains { $0.hasPrefix("TERM=") })
            let missing = try #require(await fixture.hosts.createLaunch(link: link, directory: "/no/such/folder/here"))
            #expect(missing.note == "macterm: cannot cd to /no/such/folder/here")
        }
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_declined_server_gives_plain_shells_and_asks_once() async throws {
        try await withSSHDHost(answer: false) { host in
            let fixture = Fixture(host)
            for _ in 0 ..< 2 {
                let pane = fixture.pane()
                let answer = try await fixture.ask(pane)
                guard case let .plain(arguments) = answer else {
                    Issue.record("no plain shell: \(answer)")
                    return
                }
                #expect(arguments.last?.contains("connect") == false)
            }
            #expect(host.asked == ["box"])
            #expect(fixture.hosts.declined == ["box"])
            #expect(fixture.hosts.plainDestinations == ["box"])
            // A lost connection drops the host, and the host stays plain.
            let lost = fixture.pane()
            _ = fixture.hosts.host(of: lost)
            fixture.host.lost(lost.session, pane: lost)
            #expect(lost.isRemoteLinkLost)
            #expect(fixture.hosts.plainDestinations == ["box"])
            // A second decline from Settings keeps the host plain.
            await #expect(throws: RemoteServers.Failure.self) { try await fixture.hosts.installServer("box") }
            #expect(fixture.hosts.plainDestinations == ["box"])
        }
    }

    /// Issue 1414: two names of one host and user. The user declined the
    /// server for one name, then installed it for the other. The declined
    /// name stays plain at each connect after its connection is lost: a
    /// background read, a sweep and a key do not use the other name's server.
    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_declined_name_never_uses_the_server_that_another_name_of_the_host_installed() async throws {
        try await withSSHDHost(answer: false) { host in
            try host.sshd.addName("alias")
            let fixture = Fixture(host)
            let declined = fixture.pane()
            guard case .plain = try await fixture.ask(declined) else {
                Issue.record("the declined name has no plain shell")
                return
            }
            host.answer = true
            _ = try await fixture.attach(fixture.pane(on: "alias"))
            #expect(host.asked == ["box", "alias"])
            #expect(fixture.hosts.declined == ["box"])

            // The connection of the declined name is lost. Its master stays.
            fixture.host.lost(declined.session, pane: declined)
            #expect(await fixture.hosts.run(["/bin/sh", "-c", "true"], destination: "box", timeout: .seconds(5)) == nil)
            await #expect(throws: (any Error).self) { try await fixture.ask(declined, prompts: false) }
            #expect(fixture.host.link == nil)
            let answer = try await fixture.ask(declined)
            guard case .plain = answer else {
                Issue.record("a key after the lost connection gave \(answer)")
                return
            }
            #expect(fixture.host.link == nil)
            #expect(fixture.hosts.plainDestinations.contains("box"))
            #expect(host.asked == ["box", "alias"])

            // Install Server on Host, or a Markdown pane's Connect, asks
            // again, also with the server there. A No keeps the decline.
            host.answer = false
            await #expect(throws: RemoteServers.Failure.declined) { try await fixture.hosts.installServer("box") }
            #expect(host.asked == ["box", "alias", "box"])
            #expect(fixture.hosts.declined == ["box"])
            #expect(fixture.host.link == nil)
            host.answer = true
            try await fixture.hosts.installServer("box")
            #expect(host.asked == ["box", "alias", "box", "box"])
            #expect(fixture.hosts.declined.isEmpty)
            #expect(fixture.host.link != nil)
        }
    }

    /// Issue 1435: `~/.local` on the host is a file, so the install writes
    /// `no-home`. `declinedFirst`: the user declined the server there before,
    /// so the host is plain and Connect asks for the install only. Without
    /// it, Connect logs in first.
    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)), arguments: [false, true])
    func an_install_that_fails_from_a_file_pane_says_why(declinedFirst: Bool) async throws {
        try await withSSHDHost(answer: !declinedFirst) { host in
            try Data().write(to: host.home.appending(path: ".local"))
            let fixture = Fixture(host)
            var failures: [(String, RemoteServers.Failure?)] = []
            fixture.hosts.onInstallFailed = { failures.append(($0, $1 as? RemoteServers.Failure)) }
            if declinedFirst {
                await fixture.host.connectForFiles()
                #expect(fixture.host.isPlain && failures.isEmpty)
                host.answer = true
            }
            await fixture.host.connectForFiles()
            #expect(failures.map(\.0) == ["box"])
            #expect(failures.first?.1 == .installFailed("no-home"))
            // The pane of a plain host still says that it needs the server.
            #expect(fixture.host.isPlain == declinedFirst)
            if declinedFirst {
                guard case .needsServer = fixture.host.fileAccess else {
                    Issue.record("access: \(fixture.host.fileAccess)")
                    return
                }
            }
        }
    }

    /// Issue 1477: the terminal panes of a project make the first connect at
    /// a launch. They share it, so the user reads one notice.
    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func an_install_that_fails_for_terminal_panes_gives_one_notice() async throws {
        try await withSSHDHost { host in
            try Data().write(to: host.home.appending(path: ".local"))
            let fixture = Fixture(host)
            var failures: [RemoteServers.Failure?] = []
            fixture.hosts.onInstallFailed = { failures.append($1 as? RemoteServers.Failure) }
            let panes = [fixture.pane(), fixture.pane()]
            let first = Task { try await fixture.ask(panes[0]) }
            let second = Task { try await fixture.ask(panes[1]) }
            await #expect(throws: RemoteHost.Failure.self) { _ = try await first.value }
            await #expect(throws: RemoteHost.Failure.self) { _ = try await second.value }
            #expect(host.asked == ["box"])
            #expect(failures == [.installFailed("no-home")])

            // The user answers the question again, so the result shows.
            await #expect(throws: RemoteHost.Failure.self) { _ = try await fixture.ask(fixture.pane()) }
            #expect(host.asked.count == 2 && failures.count == 2)
        }
    }

    /// Review 1485: the check of a new project's folder gives the reason to
    /// its caller, and no notice shows. Retry asks for the install again.
    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_new_project_gets_the_reason_of_a_failed_install_and_no_notice() async throws {
        try await withSSHDHost { host in
            let blocker = host.home.appending(path: ".local")
            try Data().write(to: blocker)
            let fixture = Fixture(host)
            var failures: [RemoteServers.Failure?] = []
            fixture.hosts.onInstallFailed = { failures.append($1 as? RemoteServers.Failure) }
            for asks in 1 ... 2 {
                guard case let .installFailed(failure) = await fixture.hosts.checkFolder("~", destination: "box") else {
                    Issue.record("no reason")
                    return
                }
                #expect(failure.sentence == ServerInstallNotice.sentence(for: RemoteServers.Failure.installFailed("no-home")))
                #expect(failure.reason.contains("no-home"))
                #expect(host.asked.count == asks)
            }
            #expect(failures.isEmpty)

            // The user closed the palette while the question was up: the
            // notice says what came of it.
            let answer = AsyncSignal<Bool>()
            host.answerLater = { await (try? answer.wait()) ?? false }
            let check = Task { await fixture.hosts.checkFolder("~", destination: "box") }
            try await waitUntil { host.asked.count == 3 }
            check.cancel()
            _ = await check.value
            answer.fire(true)
            try await waitUntil { !failures.isEmpty }
            #expect(failures == [.installFailed("no-home")])

            host.answerLater = nil
            try FileManager.default.removeItem(at: blocker)
            #expect(await fixture.hosts.checkFolder("~", destination: "box") == .exists)
        }
    }

    /// Issue 1477: Back and Forward in a Markdown pane ask as Connect does.
    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func back_and_forward_ask_for_the_install_on_a_declined_name_with_no_connection() async throws {
        try await withSSHDHost { host in
            let fixture = Fixture(host)
            await fixture.host.connectForFiles()
            for (name, text) in [("a.md", "[b](b.md)"), ("b.md", "# B")] {
                try text.write(to: host.home.appending(path: name), atomically: true, encoding: .utf8)
            }
            let folder = host.home.path(percentEncoded: false)
            let first = RemoteFile(destination: "box", path: (folder as NSString).appendingPathComponent("a.md")).url
            let view = MarkdownView(url: first, hosts: fixture.hosts)
            await view.waitForLoad()
            view.follow(MarkdownLink("b.md", from: view.url))
            try await waitUntil { view.canGoBack }
            let second = view.url

            for (step, page) in [(view.goBack, first), (view.goForward, second)] {
                fixture.hosts.decline("box")
                fixture.host.drop()
                let asked = host.asked.count
                step()
                try await waitUntil { view.url == page }
                #expect(host.asked.count == asked + 1)
                #expect(fixture.hosts.declined.isEmpty)
            }
        }
    }

    /// The host keeps the user's consent, so a new build installs with no
    /// question. The panes of a launch start one after another.
    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func an_update_that_fails_for_panes_one_after_another_gives_one_notice() async throws {
        try await withSSHDHost { host in
            let fixture = Fixture(host)
            var failures: [RemoteServers.Failure?] = []
            fixture.hosts.onInstallFailed = { failures.append($1 as? RemoteServers.Failure) }
            await fixture.host.connectForFiles()
            #expect(fixture.host.link != nil)
            fixture.host.drop()

            let bin = host.home.appending(path: ".local/share/macterm/bin")
            let aside = host.home.appending(path: "bin-aside")
            try FileManager.default.moveItem(at: bin, to: aside)
            try Data().write(to: bin)
            for _ in 0 ..< 2 {
                await #expect(throws: RemoteHost.Failure.self) { _ = try await fixture.ask(fixture.pane()) }
            }
            #expect(host.asked.count == 1)
            #expect(failures == [.installFailed("no-home")])
            // An action of the user gets its notice: Connect, and then a key
            // in a lost pane.
            await fixture.host.connectForFiles()
            #expect(failures.count == 2)
            let pane = fixture.pane()
            fixture.host.retry(pane.session)
            await #expect(throws: RemoteHost.Failure.self) { _ = try await fixture.ask(pane) }
            #expect(failures.count == 3)

            try FileManager.default.removeItem(at: bin)
            try FileManager.default.moveItem(at: aside, to: bin)
        }
    }

    /// Two presses of Connect during one login, and a press while the
    /// question is up: one question, and the No counts for all.
    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func requests_at_the_same_time_are_one_install_question() async throws {
        try await withSSHDHost(answer: false) { host in
            let fixture = Fixture(host)
            await fixture.host.connectForFiles()
            fixture.host.drop()
            #expect(host.asked.count == 1)

            let presses = [0, 1].map { _ in Task { await fixture.host.connectForFiles() } }
            for press in presses {
                await press.value
            }
            #expect(host.asked.count == 2)

            // The menu's question is up when the user presses Connect.
            let answer = AsyncSignal<Bool>()
            host.answerLater = { await (try? answer.wait()) ?? false }
            let menu = Task { try await fixture.host.installServer() }
            try await waitUntil { host.asked.count == 3 }
            var pressed = false
            let press = Task {
                pressed = true
                await fixture.host.connectForFiles()
            }
            try await waitUntil { pressed }
            answer.fire(false)
            await #expect(throws: RemoteServers.Failure.declined) { try await menu.value }
            await press.value
            #expect(host.asked.count == 3)

            // Connect on the project screen only connects.
            fixture.host.drop()
            await fixture.host.connectForFiles(installs: false)
            #expect(host.asked.count == 3)
            #expect(fixture.host.isPlain)
        }
    }

    /// Issue 1477: after a failed install on a declined name, the host has no
    /// connection. One press of Connect logs in and asks again. A No is the
    /// answer to that press.
    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func one_press_of_connect_asks_again_after_a_server_that_did_not_answer() async throws {
        try await withSSHDHost(answer: false) { host in
            let fixture = Fixture(host)
            var failures: [RemoteServers.Failure?] = []
            fixture.hosts.onInstallFailed = { failures.append($1 as? RemoteServers.Failure) }
            await fixture.host.connectForFiles()
            #expect(host.asked.count == 1, "the No to the first question is not asked again")
            #expect(fixture.host.isPlain)

            // A server of this build that ends with no answer.
            let bin = host.home.appending(path: ".local/share/macterm/bin")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            let server = bin.appending(path: "macterm-\(host.key)")
            try "#!/bin/sh\nexit 1\n".write(to: server, atomically: true, encoding: .utf8)
            chmod(server.path(percentEncoded: false), 0o700)
            host.answer = true
            await fixture.host.connectForFiles()
            #expect(host.asked.count == 2)
            guard failures.count == 1, case .attachFailed = failures[0] else {
                Issue.record("failures: \(failures)")
                return
            }
            guard case .notConnected = fixture.host.fileAccess else {
                Issue.record("the state after the failure: \(fixture.host.state)")
                return
            }

            try FileManager.default.removeItem(at: server)
            host.answer = false
            await fixture.host.connectForFiles()
            #expect(host.asked.count == 3)
            fixture.host.drop()
            host.answer = true
            await fixture.host.connectForFiles()
            #expect(host.asked.count == 4)
            #expect(fixture.host.link != nil && fixture.hosts.declined.isEmpty)
            // A No is no failure.
            #expect(failures.count(where: { $0 != .declined }) == 1)
        }
    }

    /// Issue 1414, review 1419: on a declined name, Install Server on Host…
    /// and a Markdown pane's Connect ask before anything reaches the host's
    /// server. While the question is up, no link opens and a background
    /// read gets nothing. A No keeps the name plain.
    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)), arguments: [false, true])
    func a_declined_name_connects_nothing_to_the_server_while_the_question_is_up(markdown: Bool) async throws {
        try await withSSHDHost(answer: false) { host in
            try host.sshd.addName("alias")
            let fixture = Fixture(host)
            guard case .plain = try await fixture.ask(fixture.pane()) else {
                Issue.record("the declined name has no plain shell")
                return
            }
            host.answer = true
            _ = try await fixture.attach(fixture.pane(on: "alias"))
            let proxies = try host.proxyCount()
            #expect(proxies > 0)

            let answer = AsyncSignal<Bool>()
            host.answerLater = { await (try? answer.wait()) ?? false }
            let box = fixture.host
            let ask = Task {
                if markdown {
                    await box.connectForFiles()
                } else {
                    try await fixture.hosts.installServer("box")
                }
            }
            try await waitUntil { host.asked == ["box", "alias", "box"] }
            #expect(fixture.hosts.declined == ["box"])
            #expect(box.link == nil)
            #expect(try host.proxyCount() == proxies)
            #expect(await fixture.hosts.run(["/bin/sh", "-c", "true"], destination: "box", timeout: .seconds(5)) == nil)
            answer.fire(false)
            _ = await ask.result
            #expect(fixture.hosts.declined == ["box"])
            #expect(box.link == nil)
            #expect(fixture.hosts.plainDestinations.contains("box"))
            #expect(try host.proxyCount() == proxies)
        }
    }

    /// Two windows show one pane on a host with no server. The first view
    /// runs the pane's one plain shell and keeps it: the second gets no
    /// output, and its keys and claims do nothing. When the first view goes,
    /// the second gets a fresh shell, with nothing of the old one.
    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_plain_shell_stays_in_its_view_and_the_other_view_gets_a_fresh_one_when_it_goes() async throws {
        try await withSSHDHost(answer: false) { host in
            let fixture = Fixture(host)
            let pane = fixture.pane()
            fixture.hosts.pane = { _ in pane }
            let left = RecordingPaneHost()
            let right = RecordingPaneHost()
            var owner: ObjectIdentifier?
            let driver = RemotePaneDriver(name: pane.session, hosts: fixture.hosts)
            driver.onPlainOwner = { host in owner = host.map(ObjectIdentifier.init) }
            defer { driver.stop() }
            let routes = driver.start(showing: [left, right])
            try await waitUntil { owner == ObjectIdentifier(left) }
            #expect(driver.showsPlainShell(in: right) == false)
            routes[0].sendInput(Data("MT_MARK=old; printf 'left-%s\\n' typed\n".utf8))
            try await left.waitFor { $0.screen.contains("left-typed") }

            // The second view claims and types, as a key window would:
            // nothing reaches the shell, and it shows nothing of it.
            routes[1].claim(grid: nil)
            routes[1].sendInput(Data("printf 'right-%s\\n' typed\n".utf8))
            routes[0].sendInput(Data("printf 'still-%s\\n' left\n".utf8))
            try await left.waitFor { $0.screen.contains("still-left") }
            #expect(!left.snapshot().screen.contains("right-typed"))
            #expect(!right.snapshot().screen.contains("left-typed"))
            #expect(driver.showsPlainShell(in: left) == true)
            // No view leads a plain shell, so none blurs.
            #expect(left.snapshot().leads.allSatisfy { $0 == nil })
            #expect(right.snapshot().leads.allSatisfy { $0 == nil })

            // The first window closes: the second gets a fresh shell.
            routes[0].stop()
            try await waitUntil { owner == ObjectIdentifier(right) }
            routes[1].sendInput(Data("printf 'fresh-%s\\n' \"${MT_MARK:-none}\"\n".utf8))
            try await right.waitFor { $0.screen.contains("fresh-none") }
            #expect(!right.snapshot().screen.contains("left-typed"))
            #expect(right.snapshot().exit == nil)
        }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(30)
        while !condition(), Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(condition())
    }

    // MARK: - The folder check of a new project (0358)

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_new_project_finds_its_folder_over_ssh_then_on_the_hosts_server_and_the_login_stays_for_its_panes() async throws {
        try await withSSHDHost { host in
            let fixture = Fixture(host)
            #expect(await fixture.hosts.checkFolder(fixture.directory, destination: "box") == .exists)
            #expect(await fixture.hosts.checkFolder("~", destination: "box") == .exists)
            #expect(await fixture.hosts.checkFolder("~/none-\(UUID().uuidString)", destination: "box") == .missing)
            // 0583: a file is not a folder, over the host's server.
            try Data().write(to: host.home.appendingPathComponent("notes.txt"))
            #expect(await fixture.hosts.checkFolder("~/notes.txt", destination: "box") == .notDirectory)
            #expect(fixture.ready == ["box"])
            // The project's first pane uses the same login.
            _ = try await fixture.attach(fixture.pane())
            #expect(host.sshd.acceptedLogins() == 1)
        }
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_new_project_finds_its_folder_over_ssh_when_the_host_has_no_server() async throws {
        try await withSSHDHost(answer: false) { host in
            let fixture = Fixture(host)
            #expect(await fixture.hosts.checkFolder(fixture.directory, destination: "box") == .exists)
            #expect(await fixture.hosts.checkFolder("~/none-\(UUID().uuidString)", destination: "box") == .missing)
            // 0583: a file is not a folder, over ssh.
            try Data().write(to: host.home.appendingPathComponent("notes.txt"))
            #expect(await fixture.hosts.checkFolder("~/notes.txt", destination: "box") == .notDirectory)
            #expect(fixture.hosts.plainDestinations == ["box"])
        }
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func a_missing_folder_is_told_before_the_install_question() async throws {
        // 0384: a wrong folder must not cost a server install first.
        try await withSSHDHost { host in
            let fixture = Fixture(host)
            #expect(await fixture.hosts.checkFolder("~/none-\(UUID().uuidString)", destination: "box") == .missing)
            #expect(host.asked.isEmpty)
            #expect(fixture.ready.isEmpty)
            #expect(await fixture.hosts.checkFolder(fixture.directory, destination: "box") == .exists)
            #expect(host.asked == ["box"])
            #expect(fixture.ready == ["box"])
            #expect(host.sshd.acceptedLogins() == 1)
        }
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(3)))
    func the_folder_check_needs_no_host_script_of_the_bundle() async throws {
        // 0358: a bundle with no host scripts refused every host at once.
        try await withSSHDHost(answer: false) { host in
            let fixture = Fixture(host, scripts: nil)
            #expect(await fixture.hosts.checkFolder(fixture.directory, destination: "box") == .exists)
            #expect(await fixture.hosts.checkFolder("~/none-\(UUID().uuidString)", destination: "box") == .missing)
        }
    }

    @Test
    func a_host_name_that_is_not_valid_is_unreachable() async {
        let hosts = RemoteHosts(connections: .shared, servers: .shared, configuration: .init(key: "k", declines: .memory()))
        #expect(await hosts.checkFolder("/tmp", destination: "-oProxyCommand=x") == .unreachable)
    }

    // MARK: - The probe of a new session

    @Test
    func the_probe_output_gives_the_folder_the_environment_and_a_note_when_the_folder_is_missing() throws {
        let found = try #require(RemoteHosts.parseCreateProbe(
            "ok\n/srv/app\nTERM=xterm-256color\nHOME=/home/a\nnoise\n",
            directory: "~/app"
        ))
        #expect(found.launch.cwd == "/srv/app")
        #expect(found.launch.env == ["TERM=xterm-256color", "HOME=/home/a"])
        #expect(found.note == nil)
        let home = try #require(RemoteHosts.parseCreateProbe("home\n/home/a\nTERM=x\n", directory: "~/gone"))
        #expect(home.note == "macterm: cannot cd to ~/gone")
        #expect(RemoteHosts.parseCreateProbe("ok\nrelative\nTERM=x\n", directory: "~") == nil)
    }

    private static func poll(for limit: Duration, _ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + limit
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        return condition()
    }

    // MARK: - Fixture

    /// A `RemoteHosts` over the host's connection and server, and panes of
    /// a project on it.
    @MainActor
    private final class Fixture {
        let hosts: RemoteHosts
        let directory: String
        private let connections = LockedBox<[String]>([])
        /// The hosts whose link came back (`hostDidConnect`).
        var connected: [String] { connections.value }
        private let readyHosts = LockedBox<[String]>([])
        private let lost = LockedBox<[String]>([])
        private let answers = LockedBox<[String]>([])
        /// The hosts whose quiet roaming link heard them again
        /// (`hostAnswered`), in order.
        var answered: [String] { answers.value }
        /// The hosts of each pane that became lost (`hostLost`), in order.
        var lostHosts: [String] { lost.value }

        /// The hosts whose link became ready, in order.
        var ready: [String] {
            readyHosts.value
        }

        var host: RemoteHost {
            hosts.host("box")
        }

        /// `roaming`: a roaming link (UDP) opens after the ssh connect.
        /// `scripts`: the host scripts of the bundle; nil as in a bundle
        /// without them.
        init(
            _ host: SSHDHost,
            creationGrace: TimeInterval = 30,
            roaming: Bool = false,
            wrongKey: @escaping @MainActor (Int) -> Bool = { _ in false },
            scripts: HostCommands.Scripts? = .bundled
        ) {
            directory = host.home.path
            var configuration = RemoteHosts.Configuration(key: host.key, declines: .memory(), creationGrace: creationGrace)
            configuration.roamingEnabled = { roaming }
            configuration.roamingWrongKey = wrongKey
            configuration.scripts = scripts
            configuration.hostDidConnect = { [connections] destination in connections.mutate { $0.append(destination) } }
            configuration.linkReady = { [readyHosts] destination, _ in readyHosts.mutate { $0.append(destination) } }
            configuration.hostLost = { [lost] destination in lost.mutate { $0.append(destination) } }
            configuration.hostAnswered = { [answers] destination in answers.mutate { $0.append(destination) } }
            hosts = RemoteHosts(connections: host.connections, servers: host.servers, configuration: configuration)
        }

        func pane(on destination: String = "box") -> Pane {
            Pane(projectPath: "\(destination):\(directory)", projectID: UUID())
        }

        /// What the pane runs, after the waits that a login or an install
        /// cause.
        func ask(_ pane: Pane, prompts: Bool = true) async throws -> RemoteHost.Attachment {
            let host = try #require(hosts.host(of: pane))
            return try await host.attachment(for: pane.session, pane: pane, directory: directory, prompts: prompts)
        }

        /// The link that the pane attaches over, and the folder when it
        /// makes its session.
        func attach(_ pane: Pane, prompts: Bool = true) async throws -> (link: RemoteServers.Link, create: String?) {
            let answer = try await ask(pane, prompts: prompts)
            guard case let .channel(link, create) = answer else {
                throw Unexpected(answer: answer)
            }
            return (link, create)
        }

        /// The roaming link, once it is the host's link. It opens in the
        /// background after the ssh connect, and a failed open tries again
        /// (`RoamingLink.tries`). The wait covers every try.
        func roamingLink(for pane: Pane) async throws -> RemoteServers.Link {
            let deadline = Date().addingTimeInterval(60)
            repeat {
                let link = try await attach(pane).link
                if link.isRoaming { return link }
                try await Task.sleep(for: .milliseconds(200))
            } while Date() < deadline
            Issue.record("The roaming link did not open.")
            throw NoRoamingLink()
        }

        struct NoRoamingLink: Error {}

        /// Waits until a view of the pane waits for its next try.
        func untilWaiting(_ pane: Pane) async throws {
            let deadline = Date().addingTimeInterval(20)
            while host.waiterCount(for: pane.session) == 0, Date() < deadline {
                try await Task.sleep(for: .milliseconds(25))
            }
        }

        /// The sweep of the app, for a lost pane with no driver: the value
        /// that its view's wait gets.
        func sweep(_ pane: Pane, answered: Bool = false) async throws -> Bool {
            let wait = Task { try await host.nextTry(for: pane.session) }
            try await untilWaiting(pane)
            hosts.reconnect(["box"], answered: answered)
            return try await wait.value
        }

        struct Running {
            let session: PaneSession
            let host: RecordingPaneHost

            func type(_ text: String) {
                session.sendInput(Data(text.utf8))
            }

            func stop() {
                session.stop()
            }
        }

        /// What the pane's driver does: the session on the host's link, with
        /// no reconnect of its own.
        func start(_ pane: Pane, prompts: Bool = true) async throws -> Running {
            let (link, create) = try await attach(pane, prompts: prompts)
            var launch: PaneSession.Launch?
            if let create {
                launch = try #require(await hosts.createLaunch(link: link, directory: create)).launch
            }
            let host = RecordingPaneHost()
            let session = PaneSession(
                name: pane.session, launch: launch, wantsForeground: true,
                host: host, endpoint: link
            )
            session.start()
            try await host.waitFor { $0.resets > 0 }
            // What the driver does at the session's first lead message.
            self.host.sessionAttached(pane.session, pane: pane)
            return Running(session: session, host: host)
        }

        struct Unexpected: Error {
            var answer: RemoteHost.Attachment
        }
    }
}

extension RemoteHost.Attachment {
    var isEnded: Bool {
        if case .ended = self { true } else { false }
    }
}

extension RemoteHosts.DeclineStore {
    static func memory() -> Self {
        let box = LockedBox<[String]>([])
        return .init(read: { box.value }, write: { value in box.mutate { $0 = value } })
    }
}
