import Darwin
import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "V1Sessions")

/// Finds v1's local zmx sessions, and ends them without zmx's IPC
/// (design/008 §4, Q3 A). A session with a program in front stays
/// (`sessionsToKeep`, research 0983).
///
/// v1.33.2 ships zmx 0.8.1, and the bundled zmx 1.0.1 cannot talk to a
/// daemon from before 1.0: `zmx kill` hangs until its timeout. So Macterm
/// finds each v1 daemon by its argv (`zmx __daemon <name> …`) and signals
/// it and the programs of its pane. A v2 session is `zmx _internal session <id>`,
/// so it never matches.
///
/// Migration code, with `ZmxSocketBudget.v1SocketDir`. One stable release
/// after the first v2 stable release, stop the keeping and remove the v1
/// client: that release ends each v1 session that is left. Remove this code
/// in the release after it.
enum V1Sessions {
    /// One process of the user, from the kernel's process table.
    struct Process: Equatable {
        var pid: pid_t
        var ppid: pid_t
        /// The session of the process (`getsid`). A pane's programs share
        /// the session of the pty that the daemon opened for its shell.
        var sid: pid_t
        /// The process group in front on the terminal of the process, or 0
        /// or less when it has none (`e_tpgid`).
        var foregroundGroup: pid_t = 0
        /// The kernel's short name of the process.
        var name = ""
        var argv: [String]
    }

    /// The processes to end for these session names.
    struct Targets: Equatable {
        /// The v1 daemons of the names.
        var daemons: [pid_t]
        /// The programs of their panes: every descendant of a daemon, and
        /// every process in the pty session of a daemon's child. A program
        /// that `setsid`'d away and was reparented is in neither set.
        var programs: [pid_t]
    }

    /// The v1 daemon of `argv`, or nil: `zmx __daemon <name> [-- …]`.
    static func daemonSession(argv: [String]) -> String? {
        guard argv.count >= 3, argv[1] == "__daemon",
              (argv[0] as NSString).lastPathComponent == "zmx"
        else { return nil }
        return argv[2]
    }

    /// The v1 daemon of `argv` when the Macterm at `bundlePath` started it,
    /// or nil. v1.33.2 ran the zmx of its bundle (`Contents/Resources/zmx/zmx`).
    /// It named each session `macterm-<slug>-<hex>` (`ZmxSessionName`). An
    /// update keeps the bundle's path. The launch sweep needs the path and
    /// the name: a zmx that the user runs from a shell uses the same socket
    /// folder, and another copy of Macterm (a Debug build) has its own panes.
    static func mactermSession(argv: [String], bundlePath: String) -> String? {
        guard let name = daemonSession(argv: argv),
              argv[0] == bundlePath + "/Contents/Resources/zmx/zmx",
              ZmxSessionName.slug(fromName: name) != nil
        else { return nil }
        return name
    }

    /// The names of the v1 daemons that the Macterm at `bundlePath` started
    /// (`mactermSession`).
    static func mactermSessions(in processes: [Process], bundlePath: String) -> Set<String> {
        Set(processes.compactMap { mactermSession(argv: $0.argv, bundlePath: bundlePath) })
    }

    /// The sessions for the launch sweep, or nil when `snapshot` failed.
    /// Empty on the unit-test host and in a hermetic run: such a run shares
    /// the process table with the user's real sessions, and its model does
    /// not name them.
    static func sweepableSessions(
        runsSessions: Bool, isHermetic: Bool, bundlePath: String, snapshot: () -> [Process]?
    ) -> Set<String>? {
        guard runsSessions, !isHermetic else { return [] }
        return snapshot().map { mactermSessions(in: $0, bundlePath: bundlePath) }
    }

    /// The v2 session of `argv`, or nil: `<server> _internal session <name>`.
    static func v2Session(argv: [String]) -> String? {
        guard argv.count >= 4, argv[1] == "_internal", argv[2] == "session" else { return nil }
        return argv[3]
    }

    /// The v1 sessions of `names` that have a program in front, so the user
    /// wants them to run on. The pane's own shell that waits at its prompt is
    /// not one (`isIdleShell`, for a pid). The same shell with a script or a
    /// loop to run is, and so is a shell that the user started in it, or a
    /// subshell. A session whose terminal does not say what is in front is
    /// busy: to keep it is safe. A name that has a v2 session too is not
    /// busy: an earlier launch gave the pane a v2 shell, which the user
    /// works in now.
    static func busy(in processes: [Process], names: Set<String>, isIdleShell: (pid_t) -> Bool) -> Set<String> {
        let replaced = Set(processes.compactMap { v2Session(argv: $0.argv) })
        var busy: Set<String> = []
        for daemon in processes {
            guard let name = daemonSession(argv: daemon.argv), names.contains(name), !replaced.contains(name) else { continue }
            // The daemon's child is the pane's shell, or the `login` of it.
            guard let child = processes.first(where: { $0.ppid == daemon.pid && $0.foregroundGroup > 0 }) else {
                busy.insert(name)
                continue
            }
            let front = child.foregroundGroup
            let isOwnShell = child.name == "login"
                ? processes.contains { $0.pid == front && $0.ppid == child.pid }
                : front == child.pid
            if !isOwnShell || !isIdleShell(front) { busy.insert(name) }
        }
        return busy
    }

    /// A shell waits at its prompt when its line editor reads keys, with the
    /// terminal out of line mode. A shell that runs a loop, a function or a
    /// builtin (`while …`, `wait`) put line mode back. Its argv alone does
    /// not show that.
    static func isShellAtPrompt(pid: pid_t) -> Bool {
        ProcessInspector.isIdleShellProcess(pid: pid)
            && ProcessInspector.terminalIsNonCanonical(ttyPath: ProcessInspector.controllingTTYPath(pid: pid))
    }

    /// The v1 sessions of `names` that this launch must not end: the busy
    /// ones that the v1 client can attach to, which needs a socket in
    /// `socketDir`. A scan that fails keeps each name, because any of them
    /// can have a program. A pane whose v1 session is not there then gets a
    /// v2 session from its link.
    static func sessionsToKeep(names: Set<String>, socketDir: String) -> Set<String> {
        guard !names.isEmpty else { return [] }
        guard let processes = snapshot() else {
            logger.error("The process scan failed; keeping each v1 session")
            return names
        }
        return busy(in: processes, names: names, isIdleShell: isShellAtPrompt)
            .filter { access("\(socketDir)/\($0)", F_OK) == 0 }
    }

    static func targets(in processes: [Process], names: Set<String>) -> Targets {
        let daemons = processes.filter { process in
            daemonSession(argv: process.argv).map(names.contains) ?? false
        }
        let daemonPIDs = Set(daemons.map(\.pid))
        var children: [pid_t: [Process]] = [:]
        for process in processes {
            children[process.ppid, default: []].append(process)
        }
        // A daemon is the leader of its own session; its child's session
        // is the pane's pty.
        let paneSessions = Set(daemons.flatMap { children[$0.pid] ?? [] }.map(\.sid))
            .subtracting(daemonPIDs)
            .filter { $0 > 0 }
        var programs = Set(processes.filter { paneSessions.contains($0.sid) }.map(\.pid))
        var walked = daemonPIDs
        var queue = Array(daemonPIDs)
        while let pid = queue.popLast() {
            for child in children[pid] ?? [] where walked.insert(child.pid).inserted {
                programs.insert(child.pid)
                queue.append(child.pid)
            }
        }
        programs.subtract(daemonPIDs)
        programs.remove(getpid())
        return Targets(daemons: daemonPIDs.sorted(), programs: programs.sorted())
    }

    /// The folder of the shell of a v1 session, for its restart. The link
    /// reports `shellPID`, which is the shell or the `login` that started
    /// it. root owns `login`, so its folder cannot be read: then it is the
    /// folder of its child. nil when no folder can be read.
    @MainActor
    static func shellWorkingDirectory(shellPID: pid_t) -> String? {
        guard ProcessInspector.comm(pid: shellPID) == "login" else {
            return ProcessInspector.workingDirectory(pid: shellPID)
        }
        var children = [pid_t](repeating: 0, count: 16)
        let count = proc_listchildpids(shellPID, &children, Int32(children.count * MemoryLayout<pid_t>.size))
        guard count > 0 else { return nil }
        return children.prefix(Int(count)).lazy.compactMap(ProcessInspector.workingDirectory(pid:)).first
    }

    /// Ends the v1 sessions of these names, and removes their sockets from
    /// `socketDir`. True only when a full scan finds no v1 daemon of the
    /// names after it. A scan that fails counts as "still running".
    static func end(names: Set<String>, socketDir: String) async -> Bool {
        guard !names.isEmpty else { return true }
        guard let first = snapshot().map({ targets(in: $0, names: names) }) else { return false }
        if !first.daemons.isEmpty {
            logger.info(
                "Ending \(first.daemons.count, privacy: .public) v1 session(s), \(first.programs.count, privacy: .public) program(s)"
            )
            // A shell ends on SIGHUP, as when its terminal closes.
            for pid in first.programs {
                kill(pid, SIGHUP)
                kill(pid, SIGTERM)
            }
            for pid in first.daemons {
                kill(pid, SIGTERM)
            }
            if await !waitUntilGone(first.daemons + first.programs, timeout: .seconds(2)) {
                // Scan again: a pid of the first scan can be gone and used
                // again, and a program can have started since.
                if let left = snapshot().map({ targets(in: $0, names: names) }) {
                    for pid in left.daemons + left.programs {
                        kill(pid, SIGKILL)
                    }
                    _ = await waitUntilGone(left.daemons + left.programs, timeout: .seconds(1))
                }
            }
        }
        guard let left = snapshot().map({ targets(in: $0, names: names) }) else { return false }
        guard left.daemons.isEmpty else {
            logger.error("\(left.daemons.count, privacy: .public) v1 session(s) still run; trying again at the next launch")
            return false
        }
        for name in names {
            unlink("\(socketDir)/\(name)")
        }
        return true
    }

    private static func isAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    private static func waitUntilGone(_ pids: [pid_t], timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if !pids.contains(where: isAlive) { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return !pids.contains(where: isAlive)
    }

    /// The processes of the user's real uid, so that a setuid program in a
    /// pane (`top`, `sudo`) is in it. argv is read only for a process whose
    /// name is `zmx` (v1), or `server` or `macterm` (v2: the app runs a copy
    /// of its server with that name). nil when the table or the argv of a
    /// `zmx` process cannot be read: a daemon that was not read is not known
    /// to be gone.
    ///
    /// A process that exits (`P_WEXIT`, which a zombie also has) is not in
    /// the list: it runs no program, and the kernel gives no argv for it
    /// (`EINVAL`) while `kill(pid, 0)` still finds it. A `zmx` client that
    /// ended and that its parent did not collect yet made the scan fail
    /// (issue 1050). A `zmx` can also exit after the read of the table: when
    /// its argv cannot be read, the scan reads that process again
    /// (`runs(pid:)`).
    static func snapshot() -> [Process]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_RUID, Int32(bitPattern: getuid())]
        var table: [kinfo_proc] = []
        var size = 0
        var read = false
        // The table can grow between the size call and the read.
        for _ in 0 ..< 3 where !read {
            guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return nil }
            size += 64 * MemoryLayout<kinfo_proc>.stride
            table = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
            read = table.withUnsafeMutableBytes { raw in
                sysctl(&mib, 4, raw.baseAddress, &size, nil, 0) == 0
            }
            guard read || errno == ENOMEM else { return nil }
        }
        guard read else { return nil }
        table.removeLast(table.count - size / MemoryLayout<kinfo_proc>.stride)
        var processes: [Process] = []
        for info in table {
            let pid = info.kp_proc.p_pid
            guard pid > 0, info.kp_proc.p_flag & P_WEXIT == 0 else { continue }
            let comm = withUnsafeBytes(of: info.kp_proc.p_comm) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            var argv: [String] = []
            if comm == "zmx" {
                if let read = ProcessInspector.argv(pid: pid) {
                    argv = read
                } else if runs(pid: pid) {
                    return nil
                } else {
                    continue
                }
            } else if comm == "server" || comm == "macterm" {
                argv = ProcessInspector.argv(pid: pid) ?? []
            }
            processes.append(Process(
                pid: pid,
                ppid: info.kp_eproc.e_ppid,
                sid: getsid(pid),
                foregroundGroup: info.kp_eproc.e_tpgid,
                name: comm,
                argv: argv
            ))
        }
        return processes
    }

    /// True when `pid` is in the process table and does not exit. A read
    /// that fails counts as "runs": the scan then fails closed.
    private static func runs(pid: pid_t) -> Bool {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return true }
        return size > 0 && info.kp_proc.p_flag & P_WEXIT == 0
    }
}
