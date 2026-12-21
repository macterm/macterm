import Darwin
@testable import Macterm
import Testing

struct V1SessionsTests {
    private typealias Proc = V1Sessions.Process

    @Test
    func a_v1_daemon_is_found_by_its_argv() {
        #expect(V1Sessions.daemonSession(argv: ["/A/zmx", "__daemon", "macterm-a", "--", "sh"]) == "macterm-a")
        #expect(V1Sessions.daemonSession(argv: ["zmx", "__daemon", "ctl"]) == "ctl")
        // A v2 session, a client and another program are not v1 daemons.
        #expect(V1Sessions.daemonSession(argv: ["/A/zmx", "_internal", "session", "macterm-a", "--", "sh"]) == nil)
        #expect(V1Sessions.daemonSession(argv: ["/A/zmx", "attach", "macterm-a"]) == nil)
        #expect(V1Sessions.daemonSession(argv: ["/bin/other", "__daemon", "macterm-a"]) == nil)
        #expect(V1Sessions.daemonSession(argv: []) == nil)
    }

    @Test
    func the_targets_are_the_named_daemons_and_the_programs_of_their_panes() {
        let processes = [
            // The named daemon, its login shell, and a program in its pty.
            Proc(pid: 10, ppid: 1, sid: 10, argv: ["/A/zmx", "__daemon", "macterm-a", "--", "login"]),
            Proc(pid: 11, ppid: 10, sid: 11, argv: []),
            Proc(pid: 12, ppid: 11, sid: 11, argv: []),
            // A program in the same pty session that was reparented.
            Proc(pid: 13, ppid: 1, sid: 11, argv: []),
            // A child that left the pty session but is still a descendant.
            Proc(pid: 14, ppid: 12, sid: 14, argv: []),
            // A daemon that no pane names, and its shell.
            Proc(pid: 20, ppid: 1, sid: 20, argv: ["/A/zmx", "__daemon", "ctl"]),
            Proc(pid: 21, ppid: 20, sid: 21, argv: []),
            // A v2 session of the same name, and its shell.
            Proc(pid: 30, ppid: 1, sid: 30, argv: ["/A/zmx", "_internal", "session", "macterm-a", "--", "sh"]),
            Proc(pid: 31, ppid: 30, sid: 31, argv: []),
        ]
        let targets = V1Sessions.targets(in: processes, names: ["macterm-a", "macterm-gone"])
        #expect(targets.daemons == [10])
        #expect(targets.programs == [11, 12, 13, 14])
    }

    // MARK: - The sessions to keep

    /// A daemon with a `login`, its shell (pid + 2), and `front` in front.
    private func pane(_ name: String, daemon: pid_t, front: pid_t) -> [Proc] {
        [
            Proc(pid: daemon, ppid: 1, sid: daemon, name: "zmx", argv: ["/A/zmx", "__daemon", name]),
            Proc(pid: daemon + 1, ppid: daemon, sid: daemon + 1, foregroundGroup: front, name: "login", argv: []),
            Proc(pid: daemon + 2, ppid: daemon + 1, sid: daemon + 1, foregroundGroup: front, name: "nu", argv: []),
            Proc(pid: daemon + 3, ppid: daemon + 2, sid: daemon + 1, foregroundGroup: front, argv: []),
        ]
    }

    @Test
    func a_session_with_a_program_in_front_is_busy_and_one_at_its_prompt_is_not() {
        let processes = pane("idle", daemon: 10, front: 12) + pane("ssh", daemon: 20, front: 23) + pane("other", daemon: 30, front: 33)
        let busy = V1Sessions.busy(in: processes, names: ["idle", "ssh", "gone"]) { [12].contains($0) }
        #expect(busy == ["ssh"], "a busy session that no pane names is not in it")
    }

    /// `(make; make test)` runs in a fork of the shell, which has the argv of
    /// an idle shell. A shell with a script has the pid of the pane's shell.
    @Test
    func a_subshell_and_a_shell_with_a_script_are_busy() {
        let processes = pane("subshell", daemon: 10, front: 13) + pane("script", daemon: 20, front: 22)
        #expect(V1Sessions.busy(in: processes, names: ["subshell", "script"]) { $0 == 13 } == ["subshell", "script"])
    }

    @Test
    func a_shell_with_no_login_is_judged_by_its_own_group() {
        func shell(_ name: String, daemon: pid_t, front: pid_t) -> [Proc] {
            [
                Proc(pid: daemon, ppid: 1, sid: daemon, argv: ["zmx", "__daemon", name]),
                Proc(pid: daemon + 1, ppid: daemon, sid: daemon + 1, foregroundGroup: front, name: "zsh", argv: []),
            ]
        }
        // The leader of the group in front can be gone (`true | less`).
        let processes = shell("idle", daemon: 10, front: 11) + shell("busy", daemon: 20, front: 29)
        #expect(V1Sessions.busy(in: processes, names: ["idle", "busy"]) { $0 == 11 } == ["busy"])
    }

    @Test
    func a_session_whose_terminal_says_nothing_is_busy() {
        let daemons = [
            Proc(pid: 10, ppid: 1, sid: 10, argv: ["zmx", "__daemon", "no-shell"]),
            Proc(pid: 20, ppid: 1, sid: 20, argv: ["zmx", "__daemon", "no-tty"]),
            Proc(pid: 21, ppid: 20, sid: 21, foregroundGroup: 0, argv: []),
        ]
        #expect(V1Sessions.busy(in: daemons, names: ["no-shell", "no-tty"]) { _ in true } == ["no-shell", "no-tty"])
    }

    /// An earlier launch that could not end the v1 session gave its pane a
    /// v2 shell, which an attach to the v1 session would hide.
    @Test
    func a_session_whose_pane_has_a_v2_session_is_not_kept() {
        let v2 = Proc(pid: 40, ppid: 1, sid: 40, name: "server", argv: ["/A/server", "_internal", "session", "ssh"])
        #expect(V1Sessions.busy(in: pane("ssh", daemon: 10, front: 13) + [v2], names: ["ssh"]) { _ in false }.isEmpty)
    }

    @Test
    func no_named_daemon_gives_no_targets() {
        let processes = [
            Proc(pid: 20, ppid: 1, sid: 20, argv: ["/A/zmx", "__daemon", "ctl"]),
            Proc(pid: 21, ppid: 20, sid: 21, argv: []),
        ]
        #expect(V1Sessions.targets(in: processes, names: ["macterm-a"]) == .init(daemons: [], programs: []))
    }

    @Test
    func the_scan_finds_this_process_with_its_parent_and_session() throws {
        let processes = try #require(V1Sessions.snapshot())
        let me = try #require(processes.first { $0.pid == getpid() })
        #expect(me.ppid == getppid())
        #expect(me.sid == getsid(0))
    }

    /// A `zmx` that exited and is not collected yet has no argv to read.
    /// The scan must not fail for it (issue 1050).
    @Test
    func the_scan_skips_a_zmx_that_exited() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "v1-zombie-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let zmx = folder.appending(path: "zmx").path
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: zmx)
        var pid: pid_t = 0
        var argv: [UnsafeMutablePointer<CChar>?] = [strdup(zmx), nil]
        defer { argv.forEach { free($0) } }
        try #require(posix_spawn(&pid, zmx, nil, nil, &argv, nil) == 0)
        defer {
            var status: Int32 = 0
            waitpid(pid, &status, 0)
        }
        // Wait for the exit, and leave the process to collect.
        var info = siginfo_t()
        try #require(waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == 0)
        #expect(ProcessInspector.argv(pid: pid) == nil)
        let processes = try #require(V1Sessions.snapshot())
        #expect(!processes.contains { $0.pid == pid })
    }

    /// The launch sweep ends only the daemons of this app's bundle with a
    /// Macterm name: a zmx of the user and another copy of Macterm keep
    /// theirs.
    @Test
    func a_macterm_daemon_has_the_zmx_of_the_bundle_and_a_macterm_name() {
        let app = "/Applications/Macterm.app"
        let zmx = app + "/Contents/Resources/zmx/zmx"
        let name = "macterm-api-0123456789ab"
        #expect(V1Sessions.mactermSession(argv: [zmx, "__daemon", name], bundlePath: app) == name)
        #expect(V1Sessions.mactermSession(argv: [zmx, "__daemon", name, "--", "/bin/zsh"], bundlePath: app) == name)
        #expect(V1Sessions.mactermSession(argv: ["/opt/homebrew/bin/zmx", "__daemon", name], bundlePath: app) == nil)
        #expect(V1Sessions.mactermSession(argv: [zmx, "__daemon", name], bundlePath: "/tmp/Macterm Debug.app") == nil)
        #expect(V1Sessions.mactermSession(argv: [zmx, "__daemon", "work"], bundlePath: app) == nil)
        #expect(V1Sessions.mactermSession(argv: [zmx, "attach", name], bundlePath: app) == nil)
        let processes = [
            V1Sessions.Process(pid: 10, ppid: 1, sid: 10, argv: [zmx, "__daemon", name]),
            V1Sessions.Process(pid: 11, ppid: 1, sid: 11, argv: ["/usr/local/bin/zmx", "__daemon", "macterm-own-0123456789ab"]),
        ]
        #expect(V1Sessions.mactermSessions(in: processes, bundlePath: app) == [name])
    }

    /// A unit-test host and a hermetic run share the process table with the
    /// user's real sessions: the sweep gets no name there, and does not scan.
    @Test
    func a_hermetic_run_and_the_test_host_sweep_nothing() {
        let app = "/Applications/Macterm.app"
        let daemon = V1Sessions.Process(
            pid: 10, ppid: 1, sid: 10, argv: [app + "/Contents/Resources/zmx/zmx", "__daemon", "macterm-api-0123456789ab"]
        )
        var scanned = false
        let scan: () -> [V1Sessions.Process]? = {
            scanned = true
            return [daemon]
        }
        #expect(V1Sessions.sweepableSessions(runsSessions: true, isHermetic: true, bundlePath: app, snapshot: scan)?.isEmpty == true)
        #expect(V1Sessions.sweepableSessions(runsSessions: false, isHermetic: false, bundlePath: app, snapshot: scan)?.isEmpty == true)
        #expect(!scanned)
        #expect(V1Sessions
            .sweepableSessions(runsSessions: true, isHermetic: false, bundlePath: app, snapshot: scan) == ["macterm-api-0123456789ab"])
        #expect(V1Sessions.sweepableSessions(runsSessions: true, isHermetic: false, bundlePath: app, snapshot: { nil }) == nil)
    }
}
