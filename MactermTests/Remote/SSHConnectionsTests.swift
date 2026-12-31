import Darwin
import Foundation
@testable import Macterm
import Testing

@MainActor
struct SSHConnectionsTests {
    // MARK: - ControlPath

    @Test
    func a_pane_is_a_tty_channel_over_the_connection_that_never_logs_in() {
        let connections = SSHConnections(configuration: .init(
            options: ["-F", "/tmp/config"], controlDirectory: URL(fileURLWithPath: NSTemporaryDirectory())
        ))
        let route = SSHConnections.Route(controlPath: "/tmp/Macterm Debug/cm/abc", isUsersOwn: false)
        let argv = connections.ttyArguments(route, "deploy@10.0.0.5", "sh -c 'x'")
        #expect(argv == [
            "/usr/bin/env", "ssh", "-F", "/tmp/config",
            "-S", "/tmp/Macterm Debug/cm/abc",
            "-o", "ControlMaster=no",
            "-o", "BatchMode=yes",
            "-o", "ProxyCommand=/usr/bin/false",
            "-o", "RemoteCommand=none",
            "-q", "-t", "--", "deploy@10.0.0.5", "sh -c 'x'",
        ])
    }

    @Test
    func the_user_control_path_comes_from_ssh_G() {
        let output = """
        user bob
        hostname example.com
        controlmaster auto
        controlpath /Users/bob/.ssh/cm-9dd075ce77cd1913d0c9b4f893e1395ac1183c8a
        controlpersist no
        """
        #expect(SSHControlPath.userPath(fromConfig: output) == "/Users/bob/.ssh/cm-9dd075ce77cd1913d0c9b4f893e1395ac1183c8a")
    }

    @Test
    func no_control_path_or_none_gives_nil() {
        #expect(SSHControlPath.userPath(fromConfig: "user bob\ncontrolmaster false\n") == nil)
        #expect(SSHControlPath.userPath(fromConfig: "controlpath none\n") == nil)
    }

    @Test
    func the_own_path_is_short_and_follows_where_the_config_sends_the_host() {
        let directory = URL(fileURLWithPath: "/tmp/cm")
        let config = "user bob\nhostname example.com\nport 22\ncontrolpersist no\n"
        let path = SSHControlPath.own(forConfig: config, in: directory)
        // Keys that do not change the endpoint do not change the path.
        #expect(path == SSHControlPath.own(forConfig: config + "serveraliveinterval 60\n", in: directory))
        #expect(path != SSHControlPath.own(forConfig: "user alice\nhostname example.com\nport 22\n", in: directory))
        #expect(path != SSHControlPath.own(forConfig: "user bob\nhostname example.com\nport 2222\n", in: directory))
        #expect(path != SSHControlPath.own(forConfig: config + "proxyjump bastion\n", in: directory))
        #expect(path.hasPrefix("/tmp/cm/"))
        #expect((path as NSString).lastPathComponent.count == 16)
        #expect(SSHControlPath.fitsSocket(path))
        #expect(!SSHControlPath.fitsSocket("/" + String(repeating: "a", count: 90)))
    }

    /// `server/src/fixtures/ssh_master.json`: the server finds a remote
    /// pane's master with the same rules (`ssh_master.zig`), so the two
    /// sides read one file.
    private struct ControlFixtures: Decodable {
        struct OwnName: Decodable {
            var config: String
            var name: String
        }

        struct UserPath: Decodable {
            var config: String
            var path: String?
        }

        struct Destination: Decodable {
            var destination: String
            var valid: Bool
        }

        struct ConfigFile: Decodable {
            var home: String
            var accountHome: String?
            var file: String?
        }

        var ownName: [OwnName]
        var userPath: [UserPath]
        var destination: [Destination]
        var configFile: [ConfigFile]
    }

    @Test
    func the_rules_pass_the_fixtures_that_the_server_shares() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Remote
            .deletingLastPathComponent() // MactermTests
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("server/src/fixtures/ssh_master.json")
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let f = try decoder.decode(ControlFixtures.self, from: Data(contentsOf: file))
        // An empty list would check nothing.
        #expect(!f.ownName.isEmpty && !f.userPath.isEmpty && !f.destination.isEmpty && !f.configFile.isEmpty)
        for c in f.configFile {
            let options = SSHConfigHosts.sshOptions(home: c.home, accountHome: c.accountHome)
            #expect(options == (c.file.map { ["-F", $0] } ?? []), "\(c.home)")
        }
        let directory = URL(fileURLWithPath: "/tmp/cm")
        for c in f.ownName {
            #expect(SSHControlPath.own(forConfig: c.config, in: directory) == "/tmp/cm/\(c.name)", "\(c.config)")
        }
        for c in f.userPath {
            #expect(SSHControlPath.userPath(fromConfig: c.config) == c.path, "\(c.config)")
        }
        for c in f.destination {
            #expect(SSHConnections.isValidDestination(c.destination) == c.valid, "\(c.destination)")
        }
    }

    @Test
    func a_destination_cannot_be_an_option_or_split() {
        #expect(SSHConnections.isValidDestination("bob@example.com"))
        #expect(SSHConnections.isValidDestination("devbox"))
        #expect(!SSHConnections.isValidDestination(""))
        #expect(!SSHConnections.isValidDestination("-oProxyCommand=evil"))
        #expect(!SSHConnections.isValidDestination("host other"))
        #expect(!SSHConnections.isValidDestination("host\nother"))
    }

    // MARK: - Notice

    @Test
    func a_login_that_asks_nothing_shows_its_last_line_after_the_delay() {
        var notice = SSHLoginNotice()
        let start = ContinuousClock.now
        let text = "\nTo authenticate, visit:\n\n\thttps://login.example.test/a/1\n\n"
        #expect(notice.update(text: text, asking: false, now: start) == nil)
        #expect(notice.update(text: text, asking: false, now: start + .milliseconds(1900)) == nil)
        #expect(notice.update(text: text, asking: false, now: start + SSHLoginNotice.delay) == "https://login.example.test/a/1")
        // A new line waits the delay again.
        let more = text + "Still waiting\n"
        #expect(notice.update(text: more, asking: false, now: start + .seconds(3)) == nil)
        #expect(notice.update(text: more, asking: false, now: start + .seconds(5)) == "Still waiting")
    }

    @Test
    func text_before_a_question_and_ssh_warnings_show_no_notice() {
        var notice = SSHLoginNotice()
        let start = ContinuousClock.now
        let banner = "Authorized use only.\n"
        _ = notice.update(text: banner, asking: false, now: start)
        #expect(notice.update(text: banner, asking: true, now: start + .seconds(1)) == nil)
        // After the question, the banner is old text.
        #expect(notice.update(text: banner, asking: false, now: start + .seconds(9)) == nil)
        let warned = banner + "Warning: Permanently added 'box' (ED25519) to the list of known hosts.\n"
            + "** WARNING: connection is not using a post-quantum key exchange algorithm.\n"
            + "** The server may need to be upgraded. See https://openssh.com/pq.html\n"
        _ = notice.update(text: warned, asking: false, now: start + .seconds(10))
        #expect(notice.update(text: warned, asking: false, now: start + .seconds(20)) == nil)
    }

    @Test
    func a_notice_links_only_an_https_url() {
        #expect(SSHLoginPrompts.link(in: "To authenticate, visit: https://login.example.test/a/1.")?.absoluteString
            == "https://login.example.test/a/1")
        #expect(SSHLoginPrompts.link(in: "Go to http://example.test/x") == nil)
        #expect(SSHLoginPrompts.link(in: "Waiting for the host") == nil)
        #expect(SSHLoginPrompts.link(in: "see https:// now") == nil)
        #expect(SSHLoginPrompts.link(in: "Open <https://example.test/y>.")?.absoluteString == "https://example.test/y")
        #expect(SSHLoginPrompts.link(in: "(https://example.test/z)")?.absoluteString == "https://example.test/z")
    }

    @Test
    func a_notice_puts_its_link_on_a_line_of_its_own() {
        #expect(SSHLoginPrompts.noticeText("To authenticate, visit: https://example.test/x")
            == "To authenticate, visit:\nhttps://example.test/x")
        #expect(SSHLoginPrompts.noticeText("Open <https://example.test/y> now.") == "Open\n<https://example.test/y> now.")
        #expect(SSHLoginPrompts.noticeText("https://example.test/z") == "https://example.test/z")
        #expect(SSHLoginPrompts.noticeText("Waiting for the host") == "Waiting for the host")
    }

    @Test(.timeLimit(.minutes(1)))
    func a_login_that_waits_on_a_link_reports_it_until_it_ends() async throws {
        let directory = URL(fileURLWithPath: "/tmp").appendingPathComponent("mt-notice-\(UInt32.random(in: 0 ... .max))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // A stand-in ssh: no config, no master, and a login that writes a
        // link and waits, as a host that waits for a log-in in the browser.
        let ssh = directory.appendingPathComponent("ssh")
        try """
        #!/bin/sh
        case " $* " in
          *" -G "*) echo 'hostname box'; exit 0 ;;
          *" -M "*) echo 'To authenticate, visit: https://example.test/x' >&2; exec sleep 30 ;;
          *) exit 255 ;;
        esac

        """.write(to: ssh, atomically: true, encoding: .utf8)
        chmod(ssh.path, 0o700)
        let connections = SSHConnections(configuration: .init(ssh: [ssh.path], controlDirectory: directory.appendingPathComponent("cm")))
        let ui = RecordingLoginUI()
        connections.loginUI = ui
        let login = Task { try await connections.connect("box") }
        while ui.notices.isEmpty {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(ui.notices == ["To authenticate, visit: https://example.test/x"])
        await connections.disconnect("box")
        await #expect(throws: SSHConnections.Failure.self) { try await login.value }
        #expect(ui.notices == ["To authenticate, visit: https://example.test/x", nil])
        #expect(ui.hosts == ["box", "box"])
    }

    /// Records the notices of a login.
    @MainActor
    private final class RecordingLoginUI: LoginUI {
        var notices: [String?] = []
        var hosts: [String] = []

        func showNotice(host: String, sshPID _: pid_t, line: String?) {
            hosts.append(host)
            notices.append(line)
        }

        func cancel(sshPID _: pid_t) {}

        func askToInstallServer(on _: String) async -> Bool {
            false
        }
    }

    @Test
    func the_parent_of_a_process_is_its_ppid() {
        #expect(ProcessInspector.parentPID(of: getpid()) == getppid())
    }

    @Test
    func an_askpass_that_no_connection_started_gets_no_answer() {
        let connections = SSHConnections(configuration: .init(controlDirectory: URL(fileURLWithPath: NSTemporaryDirectory())))
        // This test process and its parent are no connections of Macterm.
        #expect(connections.askpassOwner(forPeer: getpid()) == nil)
        #expect(connections.askpassOwner(forPeer: getppid()) == nil)
    }

    // MARK: - Against a local sshd

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(1)))
    func two_commands_cost_one_login() async throws {
        let sshd = try LocalSSHD()
        defer { sshd.stop() }
        let connections = SSHConnections(configuration: sshd.configuration)

        let first = try await connections.run("box", "echo one")
        let second = try await connections.run("box", "echo two")
        #expect(first.status == 0)
        #expect(first.stdout == "one\n")
        #expect(second.stdout == "two\n")
        #expect(connections.logins["box"] == 1)
        #expect(sshd.acceptedLogins() == 1)
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(1)))
    func a_control_directory_with_a_space_works() async throws {
        let sshd = try LocalSSHD()
        defer { sshd.stop() }
        var configuration = sshd.configuration
        // As "Macterm Debug" in Application Support.
        configuration.controlDirectory = sshd.directory.appendingPathComponent("M D", isDirectory: true)
        let connections = SSHConnections(configuration: configuration)

        let route = try await connections.connect("box")
        #expect(route.controlPath.contains("M D/"))
        #expect(try await connections.run("box", "echo spaced").stdout == "spaced\n")
        #expect(sshd.acceptedLogins() == 1)
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(1)))
    func one_cancel_ends_the_login() async throws {
        let sshd = try LocalSSHD(passphrase: "open sesame")
        defer { sshd.stop() }
        let pidFile = sshd.directory.appendingPathComponent("askpass.pid")
        let askpass = sshd.directory.appendingPathComponent("askpass")
        // It waits for an answer that never comes, as a sheet up on screen.
        try "#!/bin/sh\necho $$ > '\(pidFile.path)'\nsleep 30\n".write(to: askpass, atomically: true, encoding: .utf8)
        chmod(askpass.path, 0o700)
        var configuration = sshd.configuration
        configuration.askpass = askpass.path

        let connections = SSHConnections(configuration: configuration)
        defer {
            // The fake askpass outlives its master.
            if let text = try? String(contentsOf: pidFile, encoding: .utf8),
               let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
            {
                kill(pid, SIGKILL)
            }
        }
        let login = Task { try await connections.connect("box") }
        var owner: (host: String, pid: pid_t)?
        for _ in 0 ..< 100 where owner == nil {
            try await Task.sleep(for: .milliseconds(100))
            let pid = (try? String(contentsOf: pidFile, encoding: .utf8))
                .flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            owner = pid.flatMap { connections.askpassOwner(forPeer: $0) }
        }
        let connection = try #require(owner).pid
        connections.cancelLogin(connectionPID: connection)
        await #expect(throws: SSHConnections.Failure.cancelled) { try await login.value }
        #expect(kill(connection, 0) != 0)
        #expect(connections.logins["box"] == nil)
        #expect(sshd.acceptedLogins() == 0)
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(1)))
    func a_live_control_socket_of_the_user_is_used_and_no_login_happens() async throws {
        let sshd = try LocalSSHD()
        defer { sshd.stop() }
        let userPath = sshd.directory.appendingPathComponent("user-cm").path
        try sshd.addToConfig("ControlPath \(userPath)")
        let user = try sshd.startUsersOwnControl(controlPath: userPath)
        defer { user.terminate() }

        let connections = SSHConnections(configuration: sshd.configuration)
        let route = try await connections.connect("box")
        #expect(route == .init(controlPath: userPath, isUsersOwn: true))
        #expect(try await connections.run("box", "echo reused").stdout == "reused\n")
        #expect(connections.logins["box"] == nil)
        #expect(sshd.acceptedLogins() == 1)
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(1)))
    func a_config_change_ends_only_the_own_connection_and_never_the_users() async throws {
        let sshd = try LocalSSHD()
        defer { sshd.stop() }
        let connections = SSHConnections(configuration: sshd.configuration)
        let own = try await connections.connect("box")

        let userPath = sshd.directory.appendingPathComponent("user-cm").path
        try sshd.addToConfig("ControlPath \(userPath)")
        let user = try sshd.startUsersOwnControl(controlPath: userPath)
        defer { user.terminate() }
        try sshd.addToConfig("HostName localhost")

        #expect(try await connections.connect("box") == .init(controlPath: userPath, isUsersOwn: true))
        try await expectSocketGoes(own.controlPath)
        await connections.endStaleConnections()
        await connections.disconnect("box")
        #expect(user.isRunning)
        #expect(FileManager.default.fileExists(atPath: userPath))
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(1)))
    func a_connection_that_two_destinations_share_ends_only_with_the_last() async throws {
        let sshd = try LocalSSHD()
        defer { sshd.stop() }
        let connections = SSHConnections(configuration: sshd.configuration)
        // The same user, host and port: one path.
        let other = "\(NSUserName())@box"
        let route = try await connections.connect("box")
        #expect(try await connections.connect(other) == route)

        await connections.disconnect("box")
        #expect(FileManager.default.fileExists(atPath: route.controlPath))
        #expect(try await connections.run(other, "echo shared").stdout == "shared\n")
        #expect(sshd.acceptedLogins() == 1)

        await connections.disconnect(other)
        try await expectSocketGoes(route.controlPath)
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(1)))
    func the_login_asks_its_askpass_for_a_passphrase() async throws {
        let sshd = try LocalSSHD(passphrase: "open sesame")
        defer { sshd.stop() }
        let log = sshd.directory.appendingPathComponent("askpass.log")
        let askpass = sshd.directory.appendingPathComponent("askpass")
        try "#!/bin/sh\necho \"$1\" >> '\(log.path)'\necho 'open sesame'\n".write(to: askpass, atomically: true, encoding: .utf8)
        chmod(askpass.path, 0o700)
        var configuration = sshd.configuration
        configuration.askpass = askpass.path

        let connections = SSHConnections(configuration: configuration)
        #expect(try await connections.run("box", "echo in").stdout == "in\n")
        let prompts = try String(contentsOf: log, encoding: .utf8)
        #expect(prompts.contains("passphrase"))
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(1)))
    func a_quiet_login_never_asks_and_a_login_that_may_ask_does() async throws {
        let sshd = try LocalSSHD(passphrase: "open sesame")
        defer { sshd.stop() }
        let log = sshd.directory.appendingPathComponent("askpass.log")
        let askpass = sshd.directory.appendingPathComponent("askpass")
        try "#!/bin/sh\necho \"$1\" >> '\(log.path)'\necho 'open sesame'\n".write(to: askpass, atomically: true, encoding: .utf8)
        chmod(askpass.path, 0o700)
        var configuration = sshd.configuration
        configuration.askpass = askpass.path
        let connections = SSHConnections(configuration: configuration)

        // The key needs its passphrase: a quiet login fails and asks nothing.
        await #expect(throws: SSHConnections.Failure.self) {
            try await connections.connect("box", prompts: false)
        }
        #expect(!FileManager.default.fileExists(atPath: log.path))
        // A login that may ask gets the passphrase from askpass.
        _ = try await connections.connect("box")
        #expect(try String(contentsOf: log, encoding: .utf8).contains("passphrase"))
        await connections.disconnect("box")
    }

    @Test
    func a_quiet_connection_runs_in_batch_mode() {
        let quiet = SSHConnections.connectionArguments("box", path: "/tmp/cm", prompts: false)
        #expect(quiet.contains("BatchMode=yes"))
        #expect(!SSHConnections.connectionArguments("box", path: "/tmp/cm", prompts: true).contains("BatchMode=yes"))
        #expect(quiet.suffix(2) == ["--", "box"])
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(1)))
    func a_quit_and_a_new_launch_log_in_once() async throws {
        let sshd = try LocalSSHD()
        defer { sshd.stop() }
        let first = SSHConnections(configuration: sshd.configuration)
        #expect(try await first.run("box", "echo one").stdout == "one\n")
        first.endLogins()

        // The next launch finds the master on the same path.
        let second = SSHConnections(configuration: sshd.configuration)
        #expect(try await second.run("box", "echo two").stdout == "two\n")
        #expect(second.logins["box"] == nil)
        #expect(sshd.acceptedLogins() == 1)
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(1)))
    func a_changed_config_does_not_use_the_connection_of_an_earlier_run() async throws {
        let sshd = try LocalSSHD()
        defer { sshd.stop() }
        let first = SSHConnections(configuration: sshd.configuration)
        let old = try await first.connect("box")
        first.endLogins()

        // ssh takes the first value: the host now has another name.
        try sshd.addToConfig("HostName localhost")
        let second = SSHConnections(configuration: sshd.configuration)
        let new = try await second.connect("box")
        #expect(new.controlPath != old.controlPath)
        #expect(second.logins["box"] == 1)
        #expect(sshd.acceptedLogins() == 2)
        // The old master is Macterm's, so it ends.
        try await expectSocketGoes(old.controlPath)
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(1)))
    func a_config_change_while_macterm_runs_logs_in_again_and_ends_the_old_connection() async throws {
        let sshd = try LocalSSHD()
        defer { sshd.stop() }
        let connections = SSHConnections(configuration: sshd.configuration)
        let old = try await connections.connect("box")

        try sshd.addToConfig("HostName localhost")
        let new = try await connections.connect("box")
        #expect(new.controlPath != old.controlPath)
        #expect(connections.logins["box"] == 2)
        try await expectSocketGoes(old.controlPath)
        #expect(try await connections.run("box", "echo new").stdout == "new\n")
        #expect(sshd.acceptedLogins() == 2)
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(1)))
    func a_launch_ends_a_connection_that_the_config_no_longer_gives() async throws {
        let sshd = try LocalSSHD()
        defer { sshd.stop() }
        let first = SSHConnections(configuration: sshd.configuration)
        let old = try await first.connect("box")
        first.endLogins()

        try sshd.addToConfig("HostName localhost")
        let second = SSHConnections(configuration: sshd.configuration)
        await second.endStaleConnections()
        try await expectSocketGoes(old.controlPath)
        #expect(second.logins["box"] == nil)
        #expect(sshd.acceptedLogins() == 1)
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(1)))
    func a_launch_keeps_a_connection_that_the_config_still_gives() async throws {
        let sshd = try LocalSSHD()
        defer { sshd.stop() }
        let first = SSHConnections(configuration: sshd.configuration)
        let route = try await first.connect("box")
        first.endLogins()

        let second = SSHConnections(configuration: sshd.configuration)
        await second.endStaleConnections()
        #expect(FileManager.default.fileExists(atPath: route.controlPath))
        #expect(try await second.run("box", "echo kept").stdout == "kept\n")
        #expect(sshd.acceptedLogins() == 1)
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(1)))
    func a_config_that_ssh_cannot_read_ends_the_connection() async throws {
        let sshd = try LocalSSHD()
        defer { sshd.stop() }
        let first = SSHConnections(configuration: sshd.configuration)
        let route = try await first.connect("box")
        first.endLogins()

        try sshd.addToConfig("Port not-a-number")
        let second = SSHConnections(configuration: sshd.configuration)
        await second.endStaleConnections()
        try await expectSocketGoes(route.controlPath)
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(1)))
    func a_dropped_link_ends_the_connection_and_the_next_command_logs_in() async throws {
        let sshd = try LocalSSHD()
        defer { sshd.stop() }
        let connections = SSHConnections(configuration: sshd.configuration)
        let route = try await connections.connect("box")

        sshd.dropConnections()
        try await expectSocketGoes(route.controlPath)
        #expect(try await connections.run("box", "echo back").stdout == "back\n")
        #expect(connections.logins["box"] == 2)
        #expect(sshd.acceptedLogins() == 2)
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(1)))
    func disconnect_ends_the_connection() async throws {
        let sshd = try LocalSSHD()
        defer { sshd.stop() }
        let connections = SSHConnections(configuration: sshd.configuration)
        let route = try await connections.connect("box")
        await connections.disconnect("box")
        try await expectSocketGoes(route.controlPath)
        _ = try await connections.connect("box")
        #expect(connections.logins["box"] == 2)
    }

    @Test
    func the_peer_must_run_the_bundled_askpass() throws {
        let own = try #require(ProcessInspector.executablePath(pid: getpid()))
        #expect(SSHConnections.process(getpid(), runs: own))
        #expect(!SSHConnections.process(getpid(), runs: "/bin/ls"))
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(1)))
    func the_askpass_of_a_login_belongs_to_its_connection() async throws {
        let sshd = try LocalSSHD(passphrase: "open sesame")
        defer { sshd.stop() }
        let pidFile = sshd.directory.appendingPathComponent("askpass.pid")
        let go = sshd.directory.appendingPathComponent("go")
        let askpass = sshd.directory.appendingPathComponent("askpass")
        // It waits until the test has looked at it, as the real one waits
        // for the user.
        try """
        #!/bin/sh
        echo $$ > '\(pidFile.path)'
        i=0
        while [ ! -e '\(go.path)' ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i+1)); done
        echo 'open sesame'

        """.write(to: askpass, atomically: true, encoding: .utf8)
        chmod(askpass.path, 0o700)
        var configuration = sshd.configuration
        // As in the app: ssh through env, so the pid chain is the same.
        configuration.ssh = ["/usr/bin/env", "ssh"]
        configuration.askpass = askpass.path

        let connections = SSHConnections(configuration: configuration)
        let login = Task { try await connections.connect("box") }
        var pid: pid_t?
        for _ in 0 ..< 100 where pid == nil {
            try await Task.sleep(for: .milliseconds(100))
            pid = (try? String(contentsOf: pidFile, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        let askpassPID = try #require(pid)
        #expect(connections.askpassOwner(forPeer: askpassPID)?.host == "box")
        #expect(connections.askpassOwner(forPeer: getpid()) == nil)
        FileManager.default.createFile(atPath: go.path, contents: nil)
        _ = try await login.value
        #expect(connections.logins["box"] == 1)
    }

    @Test(.enabled(if: LocalSSHD.isAvailable), .timeLimit(.minutes(1)))
    func a_refused_login_fails_and_counts_no_login() async throws {
        let sshd = try LocalSSHD(passphrase: "right")
        defer { sshd.stop() }
        let askpass = sshd.directory.appendingPathComponent("askpass")
        try "#!/bin/sh\nexit 1\n".write(to: askpass, atomically: true, encoding: .utf8)
        chmod(askpass.path, 0o700)
        var configuration = sshd.configuration
        configuration.askpass = askpass.path

        let connections = SSHConnections(configuration: configuration)
        await #expect(throws: SSHConnections.Failure.self) { try await connections.run("box", "echo no") }
        #expect(connections.logins["box"] == nil)
        #expect(sshd.acceptedLogins() == 0)
    }

    @Test
    func a_direct_host_name_comes_from_the_config_unless_a_jump_or_a_proxy_is_set() {
        let plain = "user bob\nhostname box.example\nport 22\nproxyjump none\nproxycommand none\n"
        #expect(SSHControlPath.directHostname(fromConfig: plain) == "box.example")
        #expect(SSHControlPath.directHostname(fromConfig: "hostname box\n") == "box")
        #expect(SSHControlPath.directHostname(fromConfig: "hostname box\nproxyjump bastion\n") == nil)
        #expect(SSHControlPath.directHostname(fromConfig: "hostname box\nproxycommand nc %h %p\n") == nil)
        #expect(SSHControlPath.directHostname(fromConfig: "user bob\nport 22\n") == nil)
    }

    /// Waits until the socket of an ended master is gone. `ssh -O exit` can
    /// return some milliseconds before the master removes it.
    private func expectSocketGoes(_ path: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while FileManager.default.fileExists(atPath: path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(
            !FileManager.default.fileExists(atPath: path),
            "The control socket is still there after 10 s.",
            sourceLocation: sourceLocation
        )
    }
}
