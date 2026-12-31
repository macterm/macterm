import Darwin
import Foundation

/// Reads a local pane's foreground process from the OS process table
/// (`KERN_PROCARGS2`, `proc_pidpath`), for the code that needs a pid: the
/// password asker and the `run:` capture of a layout. The tab's name comes
/// from the session's report (`Pane.applyForeground`), not from here.
///
/// Everything is best-effort: any failure yields nil rather than throwing. Only
/// same-uid processes are readable, which the pane's foreground process is.
enum ProcessInspector {
    /// The pid of the pane's foreground process. A pane that runs in a local
    /// session has no process on its surface: the shell runs in the session.
    /// The channel's `state` message gives the shell (`Pane.sessionShell`),
    /// and the foreground is the process group that holds its tty. Until the
    /// first `state`, the pane reads as resolving (the shell name, no saved
    /// run). The surface's own pid is correct only for a plain shell (no
    /// bundled server, or a bypass), also when a palette command wraps it.
    @MainActor
    static func foregroundPID(forPane pane: Pane) -> pid_t? {
        // Remote panes (#104): the only local process is the ssh client. Every
        // pid-based API returns nil or false; `runningCommand` answers from
        // the latest report's command line.
        guard !pane.isRemote else { return nil }
        if let shell = pane.sessionShell { return foregroundGroup(ofLeader: shell.pid) }
        if SurfaceRegistry.shared.view(of: pane)?.runsInLocalSession == true { return nil }
        return SurfaceRegistry.shared.view(of: pane)?.foregroundPID
    }

    /// The top process of a local pane, for a walk of the processes under it
    /// (`PortScan`): the shell of its session. A pane with no session has
    /// only its foreground process. Nil for a remote pane.
    @MainActor
    static func rootPID(forPane pane: Pane) -> pid_t? {
        if !pane.isRemote, let shell = pane.sessionShell { return shell.pid }
        return foregroundPID(forPane: pane)
    }

    /// The foreground process group of the tty that `leaderPID` controls, or
    /// nil when the process is gone. From `kinfo_proc.kp_eproc.e_tpgid`, as
    /// `ps` computes its `+` flag. Not `tcgetpgrp`: that ioctl works only on
    /// the caller's own controlling terminal. Not `proc_pidinfo` either: the
    /// leader is root's `/usr/bin/login`, which it refuses across uids.
    static func foregroundGroup(ofLeader leaderPID: pid_t) -> pid_t? {
        guard let group = kernelInfo(of: leaderPID)?.kp_eproc.e_tpgid, group > 0 else { return nil }
        return group
    }

    private static func kernelInfo(of pid: pid_t) -> kinfo_proc? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        // A reaped pid gives a zeroed struct, not an error.
        return info.kp_proc.p_pid == pid ? info : nil
    }

    /// Whether `pid` did not `exec` after its `fork`, so it is a copy of its
    /// parent, such as a subshell.
    static func isForkedCopy(pid: pid_t) -> Bool {
        kernelInfo(of: pid).map { $0.kp_proc.p_flag & P_EXEC == 0 } ?? false
    }

    /// The device path of the terminal that controls `pid`, or nil.
    static func controllingTTYPath(pid: pid_t) -> String? {
        guard let info = kernelInfo(of: pid) else { return nil }
        let device = info.kp_eproc.e_tdev
        guard device != -1, let name = devname(device, S_IFCHR) else { return nil }
        return "/dev/" + String(cString: name)
    }

    /// What is in front on the terminal of a local shell, in the form of a
    /// session's report. For a v1 session, which sends none. `shellPID` is
    /// the shell, or the `login` that started it. nil when the process
    /// group's leader is gone.
    static func foreground(ofShell shellPID: pid_t) -> SessionForeground? {
        guard let pid = foregroundGroup(ofLeader: shellPID), let path = execPath(pid: pid) ?? comm(pid: pid) else { return nil }
        let isShell = isShellProcess(pid: pid)
        let isIdle = pid == shellPID || (isShell && isStarted(pid, byLogin: shellPID))
        let args = argv(pid: pid)
        // sudo is named by the command that it runs, and a shell that runs a
        // script by the script, as in the session's report (`man` is a
        // `/bin/sh` script). `isShell` stays the verdict for the leader.
        var name = path
        var isSudo = false
        if !isIdle {
            var named = pid
            if let command = sudoCommand(of: pid), let commandPath = executablePath(pid: command) {
                named = command
                name = commandPath
                isSudo = true
            }
            if isShellProcess(pid: named), let script = argv(pid: named).flatMap(scriptPath(ofShellInvocation:)) {
                name = script
            }
        }
        // macOS does not show the arguments of root's sudo. The leader's name
        // then says that the program in front is sudo, not `comm`.
        return SessionForeground(
            comm: name,
            isIdle: isIdle,
            isShell: isShell,
            command: args?.joined(separator: " ") ?? (isSudo ? path : nil)
        )
    }

    /// Whether `pid` is the shell that the `login` process `loginPID` started.
    private static func isStarted(_ pid: pid_t, byLogin loginPID: pid_t) -> Bool {
        comm(pid: loginPID) == "login" && parentPID(of: pid) == loginPID
    }

    /// The process that sudo runs for `leader`, or nil when `leader` is not
    /// sudo, or runs no command yet: it asks for the password.
    static func sudoCommand(of leader: pid_t) -> pid_t? {
        sudoCommand(
            of: leader,
            isSudo: { executablePath(pid: $0).map { ($0 as NSString).lastPathComponent == "sudo" } },
            onlyChild: onlyChild(of:)
        )
    }

    /// With `use_pty`, sudo runs the command on a second pty under a second
    /// sudo process, and without it the command is sudo's own child. So this
    /// goes from each sudo to its only child, to the first process that is
    /// not sudo. It fails closed: nil for a sudo with more than one child, or
    /// one that cannot be read. `sudoCommand` in `server/src/foreground.zig`
    /// has the same rule, and `server/src/fixtures/sudo_command.json` holds
    /// the cases of the two.
    static func sudoCommand(of leader: pid_t, isSudo: (pid_t) -> Bool?, onlyChild: (pid_t) -> pid_t?) -> pid_t? {
        var pid = leader
        // A chain that changes while it is read must end.
        for depth in 0 ..< 16 {
            guard let sudo = isSudo(pid) else { return nil }
            guard sudo else { return depth == 0 ? nil : pid }
            guard let child = onlyChild(pid) else { return nil }
            pid = child
        }
        return nil
    }

    /// The child of `pid`, of any user, or nil when it has none or more than
    /// one.
    private static func onlyChild(of pid: pid_t) -> pid_t? {
        guard let children = processes(PROC_PPID_ONLY, pid), children.count == 1 else { return nil }
        return children[0]
    }

    /// The command running in the pane's foreground, or nil if the pane is idle
    /// at a shell prompt, has no live surface, or the process can't be read.
    /// The string is the resolved argv joined with spaces (e.g.
    /// `node …/npm-cli.js run dev`), not necessarily what the user typed.
    @MainActor
    static func runningCommand(forPane pane: Pane) -> String? {
        // Remote panes (#104): the local process table only knows the ssh
        // client, so the answer comes from the remote foreground probe's
        // cached command line instead (`ps -o args=` on the host — the same
        // full-argv shape, nil while idle at the remote prompt or before any
        // probe result has landed).
        if pane.isRemote { return pane.remoteForegroundCommand }
        guard let pid = foregroundPID(forPane: pane) else { return nil }
        // With no line of the shell, only one command on the terminal has a
        // line that runs the same again (`RunLine`).
        return isOnTerminal(pid: pid) ? runningCommand(pid: pid) : nil
    }

    /// `runningCommand(forPane:)` for the leader of the foreground group.
    static func runningCommand(pid: pid_t) -> String? {
        guard let args = argv(pid: pid), !args.isEmpty else { return nil }
        // Idle at a prompt: the foreground process is the shell itself. A
        // shell that runs a script is a command.
        if isIdleShellInvocation(args) { return nil }
        return RunLine.quoted(args)
    }

    /// Whether the standard input and output of `pid` are a terminal, so that
    /// no pipe and no redirect is on them.
    static func isOnTerminal(pid: pid_t) -> Bool {
        [0, 1].allSatisfy { fd in
            var info = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(pid, Int32(fd), PROC_PIDFDVNODEPATHINFO, &info, size) == size else { return false }
            let path = withUnsafeBytes(of: &info.pvip.vip_path) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
            return path.hasPrefix("/dev/tty")
        }
    }

    /// Who is reading a password in the pane: the foreground program named
    /// by its executable's real path — what a saved password is filed under.
    /// `runningCommand` above reads argv, which the process sets for itself:
    /// `exec -a ssh ./fake prod` reports `ssh prod` and would collect the
    /// password saved for the real ssh. `proc_pidpath` comes from the
    /// kernel's vnode, so only the binary at that path matches. Arguments stay
    /// argv (the program parses those itself, so it can't be lied to about
    /// them). A shell running a script or a `-c` command counts as a program
    /// here (`isIdleShellInvocation`), so a prompt inside `./deploy.sh` is
    /// filed under the script; an idle shell is `.shell`, by its file and not
    /// by its argv[0] (`isShellFile`). Anything unreadable is `.unknown`, never
    /// `.shell`: a prompt-alone entry must not answer a program Macterm merely
    /// failed to identify.
    @MainActor
    static func passwordAsker(forPane pane: Pane) -> PasswordAsker {
        guard let pid = foregroundPID(forPane: pane) else { return .unknown }
        return passwordAsker(pid: pid, sessionShell: pane.sessionShell?.pid)
    }

    /// `passwordAsker(forPane:)` for the leader of the foreground group.
    /// `sessionShell` is the shell of the pane's session, or the `login` that
    /// started it.
    static func passwordAsker(pid: pid_t, sessionShell: pid_t? = nil) -> PasswordAsker {
        let path = executablePath(pid: pid)
        return passwordAsker(
            path: path,
            argv: argv(pid: pid),
            isProtected: path.map(isProtectedExecutable(atPath:)) ?? false,
            isSessionShell: { sessionShell.map { pid == $0 || isStarted(pid, byLogin: $0) } ?? false },
            isAlone: { isAloneInFront(pid: pid) }
        )
    }

    /// The rule of `passwordAsker(forPane:)`. macOS does not show the
    /// arguments of a process of root (`KERN_PROCARGS2` fails with `EINVAL`),
    /// and the real sudo is such a process. Its entry is `sudo` alone, so it
    /// needs no arguments.
    ///
    /// The path names the leader of the foreground group, and another process
    /// can ask on the same tty: a command that sudo runs (`sudo ssh prod`), or
    /// a member of its group (`sudo -S true | ./fake`). So sudo is the asker
    /// only while it is alone (`isAloneInFront`). Else the prompt is
    /// `.unknown`. This does not prove who reads the tty: the kernel does not
    /// say it, and a process of another session can open the tty by its path.
    ///
    /// Do not add a check of the processes that hold the tty open. Ethan
    /// accepted this risk (issue 1158), because such a check cannot stop the
    /// attack. A helper that opens the tty for an instant is almost never in
    /// the list, and a background job of the pane's shell looks like any other
    /// job. Both read the password in a test. They also read a password that
    /// the user types.
    ///
    /// An idle shell is `.shell` only when its file is a shell
    /// (`isShellFile`), because a process sets its own argv[0]
    /// (`exec -a zsh ./fake`). The shell of the pane's session needs less: an
    /// update can delete its file, or leave it at the path of the old version
    /// (Homebrew's Cellar). Then no path, or a file with the name of a shell,
    /// is sufficient. Code that can put such a file in place of that shell
    /// (`exec`) runs in the shell already, and can ask with `read -s`. Any
    /// other program is filed under its own path, also a nested shell that is
    /// not in the list of shells (Homebrew's bash).
    static func passwordAsker(
        path: String?,
        argv: [String]?,
        isProtected: Bool,
        isSessionShell: () -> Bool,
        isAlone: () -> Bool
    ) -> PasswordAsker {
        if let path, isProtected, (path as NSString).lastPathComponent == "sudo" {
            return isAlone() ? .program(path: path, command: path, isProtected: true) : .unknown
        }
        guard let argv, !argv.isEmpty else { return .unknown }
        if isIdleShellInvocation(argv) {
            if let path, isShellFile(path) { return .shell }
            if path.map(isShellProcessName) ?? true, isSessionShell() { return .shell }
        }
        guard let path, let command = displayCommand([path] + argv.dropFirst()) else { return .unknown }
        return .program(path: path, command: command, isProtected: isProtected)
    }

    /// True only when the kernel answers that `pid` has no child and is the
    /// one member of the process group that it leads.
    static func isAloneInFront(pid: pid_t) -> Bool {
        processes(PROC_PPID_ONLY, pid)?.isEmpty == true && processes(PROC_PGRP_ONLY, pid) == [pid]
    }

    /// The programs of OpenSSH that ask for the passphrase of a key. `scp`,
    /// `sftp`, `rsync` and git run `ssh`; git runs `ssh-keygen` to sign.
    static let sshTools: Set<String> = ["ssh", "ssh-add", "ssh-keygen"]

    /// `sshTool(inGroup:)` for the foreground group of the pane.
    @MainActor
    static func sshTool(forPane pane: Pane) -> SSHTool? {
        foregroundPID(forPane: pane).flatMap { sshTool(inGroup: $0) }
    }

    /// The member of the process group that is one of `sshTools`, a protected
    /// one first. The leader is often another program: a script, git, `scp`,
    /// or the idle shell that runs `x=$(ssh prod)`.
    ///
    /// This does not prove who asks: a script can run the real ssh and print
    /// a prompt of its own beside it. Do not try to close that gap here. The
    /// kernel does not say who reads the tty (issue 1158, `passwordAsker`).
    static func sshTool(inGroup group: pid_t) -> SSHTool? {
        let tools = (processes(PROC_PGRP_ONLY, group, limit: 4096) ?? []).compactMap { pid -> SSHTool? in
            guard let path = executablePath(pid: pid), sshTools.contains((path as NSString).lastPathComponent) else { return nil }
            return SSHTool(path: path, isProtected: isProtectedExecutable(atPath: path))
        }
        return tools.first(where: \.isProtected) ?? tools.first
    }

    /// The first `limit` processes, of any user, that match the filter, or
    /// nil for an error. `proc_listpids` returns 0 for an error too, so
    /// `errno` decides.
    private static func processes(_ filter: Int32, _ value: pid_t, limit: Int = 2) -> [pid_t]? {
        var pids = [pid_t](repeating: 0, count: limit)
        let size = MemoryLayout<pid_t>.size
        errno = 0
        let bytes = proc_listpids(UInt32(filter), UInt32(value), &pids, Int32(size * pids.count))
        guard bytes > 0 || (bytes == 0 && errno == 0) else { return nil }
        return Array(pids.prefix(Int(bytes) / size))
    }

    /// Whether no process running as this user can have replaced or changed
    /// the executable at `path`: it and every directory above it are owned by
    /// root and not writable by us. That holds for the sealed system volume
    /// (`/usr/bin/sudo`, `/usr/bin/ssh`) and for root-owned installs such as
    /// the Command Line Tools; it fails for Homebrew (`/opt/homebrew` belongs
    /// to the user), anything under the home directory, and a directory the
    /// admin group can write when the user is an admin. `lstat`, so a symlink
    /// the user owns anywhere on the way counts against it.
    nonisolated static func isProtectedExecutable(atPath path: String) -> Bool {
        guard path.hasPrefix("/") else { return false }
        var current = (path as NSString).standardizingPath
        while true {
            var info = stat()
            guard lstat(current, &info) == 0, info.st_uid == 0 else { return false }
            // `access` answers for the real uid and folds in group and ACL
            // grants; EACCES/EPERM/EROFS all mean "not by us".
            if access(current, W_OK) == 0 { return false }
            guard errno == EACCES || errno == EPERM || errno == EROFS else { return false }
            if current == "/" { return true }
            current = (current as NSString).deletingLastPathComponent
        }
    }

    /// The parent of `pid` (`proc_pidinfo`), or nil when the process is gone.
    nonisolated static func parentPID(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(info.pbi_ppid)
    }

    /// True when the process runs and the file it runs from is deleted: an
    /// update removed the old app bundle. `proc_pidpath` then fails with
    /// `ENOENT` (measured), and tccd, which makes the same call, denies
    /// every protected folder to the process and to the programs it is
    /// responsible for. A process that is gone (`ESRCH`) or that the kernel
    /// does not show is not marked.
    nonisolated static func executableIsDeleted(pid: pid_t) -> Bool {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) <= 0 && errno == ENOENT
    }

    /// The executable's resolved absolute path from the kernel
    /// (`proc_pidpath`), or nil when the process is gone or unreadable.
    static func executablePath(pid: pid_t) -> String? {
        // PROC_PIDPATHINFO_MAXSIZE (4 × MAXPATHLEN) isn't imported into Swift.
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// The display *name* of the pane's foreground process — the kernel's short
    /// accounting name (`hx`, `btop`, `nvim`), with no path and no arguments.
    /// Returns nil when the pane is idle at a shell prompt (the foreground
    /// process is the shell itself), so callers can fall back to a shell name.
    /// This is the tab name's default source: it's deterministic and immune to
    /// the shell's prompt-title churn (Starship & ghostty shell-integration
    /// emit cwd/prompt titles), unlike OSC 0/2. (A program-reported OSC title
    /// can override it for display — see `Pane.programTitle`.)
    ///
    /// This mirrors how tmux names a window under `automatic-rename` on macOS
    /// (`osdep-darwin.c`): it reads the foreground process group's `pbsi_comm`
    /// via `proc_pidinfo(PROC_PIDT_SHORTBSDINFO)`, NOT argv. `comm` is already a
    /// basename truncated to `MAXCOMLEN` (15 chars), which is exactly the short
    /// name we want — no path, no flags, no argv parsing. (We keep the
    /// argv-based `runningCommand` for layout *save*, which wants the full
    /// command, not a display name.)
    /// We do NOT suppress shells here (unlike `runningCommand`, which returns nil
    /// at an idle prompt because there's no command to save). For a *display*
    /// name the foreground `comm` is always the right answer: an idle pane's
    /// foreground is its own shell, so its `comm` is that shell's name (`nu`);
    /// and a nested shell the user launched (`zsh` inside `nu`) shows `zsh`
    /// rather than collapsing back to the login shell. This is also more
    /// accurate than `Pane.defaultShellName` for a layout pane with a per-pane
    /// `shell:`. The shell-name fallback only applies when there's no foreground
    /// pid at all (surface not yet created).
    @MainActor
    static func runningProcessName(forPane pane: Pane) -> String? {
        guard let pid = foregroundPID(forPane: pane) else { return nil }
        return runningProcessName(pid: pid)
    }

    static func runningProcessName(pid: pid_t) -> String? {
        guard var comm = comm(pid: pid), !comm.isEmpty else { return nil }
        // A login shell's comm may carry a leading `-` (e.g. `-zsh`).
        if comm.hasPrefix("-") { comm.removeFirst() }
        // Some programs overwrite `p_comm` via `setproctitle`/`process.title` —
        // Claude Code sets it to its bare version (`2.1.202`), which is useless
        // as a tab name. When `comm` is version-shaped, fall back to the
        // executable's basename (the real program name, e.g. `claude`), which
        // `p_comm` no longer reflects but `exec_path` still does.
        if looksLikeVersionString(comm), let exec = execPath(pid: pid) {
            let base = (exec as NSString).lastPathComponent
            if !base.isEmpty { return base }
        }
        return comm
    }

    /// The name a process was invoked as: argv[0]'s basename (login-shell
    /// `-` stripped) — or, when argv[0] is an interpreter (`node …/bin/pi`),
    /// the script's basename from argv[1] with a script extension stripped,
    /// so an npm-installed CLI still yields its command name.
    static func invokedName(argv args: [String]) -> String? {
        guard var first = args.first, !first.isEmpty else { return nil }
        if first.hasPrefix("-") { first.removeFirst() }
        let name = (first as NSString).lastPathComponent
        if isInterpreterName(name), args.count > 1 {
            let script = (args[1] as NSString).lastPathComponent
            guard !script.isEmpty, !script.hasPrefix("-") else { return name }
            let ns = script as NSString
            return scriptExtensions.contains(ns.pathExtension.lowercased())
                ? ns.deletingPathExtension
                : script
        }
        return name
    }

    /// The names a remote foreground may have been invoked as, from its
    /// `ps -o args=` line — the remote stand-in for `invokedName(argv:)`.
    /// `args` joins argv with spaces and loses the quoting, so for an
    /// interpreter the script path's end can't be read back: `node /home/me/My
    /// Tools/gemini/bin/gemini --yolo`. So each possible end is offered in
    /// turn, shortest first (`My`, then `gemini`), and the caller takes the
    /// first one it recognizes. A word starting with `-` (a flag), `/` or `~`
    /// (another path: a spaced path continues with `Tools/…`, never `/…`),
    /// or a path with a script extension ends the script path. Anything else
    /// is argv[0] alone, which an invoked name rarely puts a space in.
    static func remoteInvokedNames(commandLine: String) -> [String] {
        let words = commandLine.split(separator: " ").map(String.init)
        guard let argv0 = words.first else { return [] }
        guard words.count > 1, let program = invokedName(argv: [argv0]), isInterpreterName(program) else {
            return invokedName(argv: [argv0]).map { [$0] } ?? []
        }
        var names: [String] = []
        var script = ""
        for word in words.dropFirst().prefix(maxRemoteScriptWords) {
            guard !word.hasPrefix("-"), script.isEmpty || !(word.hasPrefix("/") || word.hasPrefix("~")) else {
                break
            }
            script = script.isEmpty ? word : script + " " + word
            if let name = invokedName(argv: [argv0, script]) { names.append(name) }
            if scriptExtensions.contains((script as NSString).pathExtension.lowercased()) { break }
        }
        return names
    }

    /// Bounds `remoteInvokedNames` on a long command line. A script path
    /// with more spaces than this is left unrecognized.
    private static let maxRemoteScriptWords = 8

    /// Whether `name` is a script interpreter — a process name that can never
    /// identify the CLI being run (the script in argv[1] does).
    static func isInterpreterName(_ name: String) -> Bool {
        interpreterNames.contains(name.lowercased())
    }

    private static let interpreterNames: Set<String> = ["node", "bun", "deno", "python", "python3"]
    private static let scriptExtensions: Set<String> = ["js", "mjs", "cjs", "ts", "py"]

    /// Whether `value` is a bare dotted version number (e.g. `2.1.202`, `1.0`) —
    /// i.e. a `setproctitle`-clobbered `p_comm` rather than a real process name.
    /// Digits and dots only, at least one dot, digits at both ends.
    static func looksLikeVersionString(_ value: String) -> Bool {
        guard value.contains(".") else { return false }
        return value.allSatisfy { $0.isNumber || $0 == "." }
            && (value.first?.isNumber ?? false)
            && (value.last?.isNumber ?? false)
    }

    /// Whether the pane's foreground process is a shell. Prefer the process's
    /// executable/argv path over its display name; the shell set itself comes
    /// from the host (`getusershell`, login shell, `$SHELL`) rather than a
    /// Macterm-maintained list.
    @MainActor
    static func foregroundProcessIsShell(forPane pane: Pane) -> Bool {
        guard let pid = foregroundPID(forPane: pane) else { return false }
        return isIdleShellProcess(pid: pid)
    }

    static func isShellProcess(pid: pid_t) -> Bool {
        if let path = execPath(pid: pid), isShellProcessName(path) { return true }
        if let firstArg = argv(pid: pid)?.first, isShellProcessName(firstArg) { return true }
        if let name = comm(pid: pid), isShellProcessName(name) { return true }
        return false
    }

    /// Whether `pid` is a shell sitting at an interactive prompt. A shell that
    /// is executing a script (including a shebang script like
    /// `/tmp/spinner-test.sh`) or a `-c` command is foreground work, not idle.
    static func isIdleShellProcess(pid: pid_t) -> Bool {
        if let args = argv(pid: pid), let first = args.first, isShell(first) {
            return isIdleShellInvocation(args)
        }
        return isShellProcess(pid: pid)
    }

    static func isIdleShellInvocation(_ argv: [String]) -> Bool {
        // A login shell (`-nu`), and a shell that a `command =` of the ghostty
        // config names, are shells also when the system does not list them.
        guard let first = argv.first,
              isShell(first) || first.hasPrefix("-") || usualShells.contains(shellBasename(first))
        else { return false }
        return !shellInvocationRunsCommand(argv)
    }

    /// The script that a shell runs, from the shell's argv, or nil. It
    /// names the tab: `/bin/sh /usr/bin/man less` runs `man`. It fails
    /// closed: nil for a login shell (`-zsh`), an empty or `-` argument, and
    /// every option that it does not know. Only a POSIX shell
    /// (`posixShells`) may have options before the script: `--`, and
    /// clusters of letters that take no value (`-e`, `-eux`, `+x`). So `-c`,
    /// `-s`, `-i`, `-l`, `-o pipefail` and every long option give nil. A
    /// shell that is not POSIX (fish, nu, tcsh) names a script only as its
    /// first argument. `scriptPath` in `server/src/foreground.zig` has the
    /// same rule, and `server/src/fixtures/shell_script.json` holds the
    /// cases of the two. The idle rule (`isIdleShellInvocation`) is apart
    /// from it.
    nonisolated static func scriptPath(ofShellInvocation argv: [String]) -> String? {
        guard let shell = argv.first, !shell.hasPrefix("-") else { return nil }
        let posix = posixShells.contains(String(shell.split(separator: "/").last ?? ""))
        var words = argv.dropFirst().makeIterator()
        while let word = words.next() {
            if word.isEmpty || word == "-" { return nil }
            guard word.hasPrefix("-") || word.hasPrefix("+") else { return word }
            guard posix else { return nil }
            if word == "--" {
                guard let script = words.next(), !script.isEmpty else { return nil }
                return script
            }
            guard word.count > 1, word.dropFirst().allSatisfy(noValueFlags.contains) else { return nil }
        }
        return nil
    }

    /// The shells whose options are the POSIX `sh` options.
    nonisolated private static let posixShells: Set<String> = [
        "sh", "bash", "rbash", "zsh", "dash", "ash", "ksh", "ksh93", "mksh", "yash",
    ]

    /// The option letters of a POSIX shell that take no value and do not
    /// change what the shell runs (not `c`, `s`, `i`, `l` or `o`).
    nonisolated private static let noValueFlags = Set("abefhkmnptuvxBCEHPT")

    private static func shellInvocationRunsCommand(_ argv: [String]) -> Bool {
        guard argv.count > 1 else { return false }
        var index = 1
        while index < argv.count {
            let arg = argv[index]
            if arg == "--" { return index + 1 < argv.count }
            if !arg.hasPrefix("-") || arg == "-" { return true }
            if arg == "-c" || (arg.hasPrefix("-") && !arg.hasPrefix("--") && arg.dropFirst().contains("c")) {
                return true
            }
            index += shellOptionConsumesNextArgument(arg) ? 2 : 1
        }
        return false
    }

    /// Options that take a separate value argument, so the scan above must skip
    /// that value instead of mistaking it for a command word.
    ///
    /// `--execute` is nushell's "run this, THEN drop into the interactive REPL"
    /// flag — unlike `-c`, the shell stays at a prompt afterwards, so an
    /// invocation carrying it is still an idle shell. This matters for every
    /// nushell pane: ghostty's command-wrapper injects
    /// `nu --execute 'use ghostty *'` to load shell integration, and without
    /// this entry the scan reads `use ghostty *` as a command word and reports
    /// the pane's idle prompt as foreground work.
    private static func shellOptionConsumesNextArgument(_ option: String) -> Bool {
        option == "--rcfile" || option == "--init-file" || option == "--execute"
    }

    /// Whether a tty is in raw or cbreak input mode: canonical input or echo
    /// is off. Editors, ssh and agent TUIs run so while they idle at their
    /// own prompt; `sleep 20` leaves the tty canonical.
    static func terminalInputIsRaw(ttyPath: String?) -> Bool {
        guard let flags = localModes(ttyPath: ttyPath) else { return false }
        let canonical = flags & tcflag_t(ICANON) != 0
        let echo = flags & tcflag_t(ECHO) != 0
        return !canonical || !echo
    }

    /// The tty's local modes (`c_lflag`), or nil when it can't be read.
    private static func localModes(ttyPath: String?) -> tcflag_t? {
        guard let ttyPath else { return nil }
        let fd = open(ttyPath, O_RDONLY | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var attrs = termios()
        guard tcgetattr(fd, &attrs) == 0 else { return nil }
        return attrs.c_lflag
    }

    /// Whether the program in the pane's foreground is reading a password:
    /// the tty is in canonical mode with echo off. That is the mode
    /// `readpassphrase(3)`, `getpass(3)`, ssh, sudo, su, Python's `getpass`,
    /// Go's `term.ReadPassword` and Rust's `rpassword` all put it in, and
    /// almost nothing else holds it — shells and TUIs run raw, ordinary
    /// commands echo. It is ghostty's own rule (`termio/Exec.zig`), and
    /// iTerm2's.
    ///
    /// Read from the same tty `terminalInputIsRaw` reads, for the same reason:
    /// libghostty's own check sees the `zmx _internal connect` client's pty, which is
    /// permanently raw, so under zmx it never fires. A remote project's pane
    /// has no local zmx, so its surface pty is where its ssh asks.
    @MainActor
    static func terminalIsReadingPassword(forPane pane: Pane) -> Bool {
        terminalIsReadingPassword(ttyPath: lineDisciplineTTYPath(forPane: pane))
    }

    static func terminalIsReadingPassword(ttyPath: String?) -> Bool {
        guard let flags = localModes(ttyPath: ttyPath) else { return false }
        let canonical = flags & tcflag_t(ICANON) != 0
        let echo = flags & tcflag_t(ECHO) != 0
        return canonical && !echo
    }

    /// How the pane's tty is reading input (`TerminalLineMode`), or nil when
    /// it can't be read. Read from the tty `terminalIsReadingPassword` reads.
    @MainActor
    static func terminalLineMode(forPane pane: Pane) -> TerminalLineMode? {
        localModes(ttyPath: lineDisciplineTTYPath(forPane: pane)).map(TerminalLineMode.init(localModes:))
    }

    /// Whether the pane's tty has left line mode (`ICANON` off): the program
    /// reads keys one by one — a shell's line editor, a TUI, or ssh relaying
    /// a session once its login went through. Unlike `terminalInputIsRaw`, a
    /// password read (canonical, echo off) is not raw here. Read from the tty
    /// `terminalIsReadingPassword` reads.
    @MainActor
    static func terminalIsNonCanonical(forPane pane: Pane) -> Bool {
        terminalIsNonCanonical(ttyPath: lineDisciplineTTYPath(forPane: pane))
    }

    static func terminalIsNonCanonical(ttyPath: String?) -> Bool {
        guard let flags = localModes(ttyPath: ttyPath) else { return false }
        return flags & tcflag_t(ICANON) == 0
    }

    /// The tty whose line discipline the pane's programs read through: the
    /// session's pty for a pane that runs in a local session (nil until its
    /// channel's first `state`), the surface's own otherwise.
    @MainActor
    private static func lineDisciplineTTYPath(forPane pane: Pane) -> String? {
        if let shell = pane.sessionShell { return shell.ttyPath }
        if SurfaceRegistry.shared.view(of: pane)?.runsInLocalSession == true { return nil }
        return SurfaceRegistry.shared.view(of: pane)?.ttyName
    }

    /// The current working directory of the pane's foreground process, read
    /// straight from the kernel (`proc_pidinfo(PROC_PIDVNODEPATHINFO)`), or nil.
    ///
    /// This is the OS-truth fallback for inheriting cwd on split: unlike
    /// `GhosttyTerminalNSView.currentPwd` (populated only when the shell emits
    /// OSC 7 via shell integration), it works even when the shell reports no
    /// cwd — a prompt without shell integration, nushell, or a non-shell
    /// program (`hx`, `nvim`) holding the foreground. We read the *foreground*
    /// pid's cwd, which is what the user sees as "where they are"; for a shell
    /// at a prompt that's the shell's cwd, and for a running program it's that
    /// program's cwd (typically launched from, and matching, the shell's).
    @MainActor
    static func foregroundWorkingDirectory(forPane pane: Pane) -> String? {
        guard let pid = foregroundPID(forPane: pane) else { return nil }
        return workingDirectory(pid: pid)
    }

    /// The current working directory of `pid` via `PROC_PIDVNODEPATHINFO`, or
    /// nil. Only same-uid processes are readable (the pane's foreground is).
    static func workingDirectory(pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        let ret = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size)
        guard ret == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { raw -> String? in
            let bytes = raw.bindMemory(to: CChar.self)
            return bytes.baseAddress.map { String(cString: $0) }
        }
        guard let path, !path.isEmpty else { return nil }
        return path
    }

    /// The kernel short accounting name (`p_comm` / `pbsi_comm`) of `pid` — a
    /// basename truncated to `MAXCOMLEN`, no path or arguments — or nil. Same
    /// field tmux uses for window names.
    static func comm(pid: pid_t) -> String? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        let ret = proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size)
        guard ret == size else { return nil }
        return withUnsafeBytes(of: &info.pbsi_comm) { raw in
            let bytes = raw.bindMemory(to: CChar.self)
            return bytes.baseAddress.map { String(cString: $0) }
        }
    }

    /// The absolute path to the pane's foreground shell when it's a *non-default*
    /// shell — i.e. one the user explicitly dropped into (e.g. `zsh` launched
    /// from `nu`) — else nil. Used by layout *save* to capture `shell:`, so
    /// reopening the layout lands back in that shell. Returns nil when:
    /// - the foreground isn't a shell (it's a command — see `runningCommand`),
    /// - the foreground IS the user's login shell (the idle default — saving it
    ///   would just bake the machine's login shell into every pane), or
    /// - the surface/process can't be read.
    /// Returns the kernel's `exec_path` (absolute, launchable), not `argv[0]`
    /// (which may be a bare `-zsh` login form).
    @MainActor
    static func runningShell(forPane pane: Pane) -> String? {
        guard let pid = foregroundPID(forPane: pane) else { return nil }
        return runningShell(pid: pid)
    }

    /// `runningShell(forPane:)` for the leader of the foreground group.
    static func runningShell(pid: pid_t) -> String? {
        guard let args = argv(pid: pid), let first = args.first, isIdleShellInvocation(args) else { return nil }
        // Skip the user's default login shell — only a shell they switched to is
        // worth recording.
        let base = shellBasename(first)
        if base == loginShellBasename { return nil }
        // Prefer the absolute exec_path; fall back to argv[0] (login `-` stripped).
        if let path = execPath(pid: pid), !path.isEmpty { return path }
        return first.hasPrefix("-") ? String(first.dropFirst()) : first
    }

    /// Whether `name` names a shell according to the system user-shell database
    /// (`/etc/shells` via `getusershell`) plus the current login/environment
    /// shell. This keeps shell detection aligned with the host instead of a
    /// hardcoded list that inevitably misses user-installed shells.
    static func isShellProcessName(_ name: String?) -> Bool {
        guard let name else { return false }
        let basename = shellBasename(name)
        guard !basename.isEmpty else { return false }
        return knownShellBasenames.contains(basename)
    }

    private static let usualShells: Set<String> = ["sh", "bash", "zsh", "fish", "nu", "dash", "ksh", "tcsh", "csh"]

    /// Basename of a shell argv/path with a leading login-shell `-` stripped.
    private static func shellBasename(_ s: String) -> String {
        var name = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasPrefix("-") { name.removeFirst() }
        return (name as NSString).lastPathComponent.lowercased()
    }

    /// Basename of the user's login shell (`getpwuid`), for distinguishing a
    /// deliberately-launched shell from the idle default.
    private static let loginShellBasename: String = {
        guard let loginShell = getpwuid(getuid())?.pointee.pw_shell.map({ String(cString: $0) }) else { return "" }
        return (loginShell as NSString).lastPathComponent.lowercased()
    }()

    /// The argument vector of `pid` (argv[0…argc-1]) via KERN_PROCARGS2, or nil.
    static func argv(pid: pid_t) -> [String]? {
        procArgs(pid: pid)?.argv
    }

    /// The kernel `exec_path` of `pid` (the executable path stored ahead of
    /// argv in KERN_PROCARGS2) — an absolute path — or nil.
    static func execPath(pid: pid_t) -> String? {
        procArgs(pid: pid)?.execPath
    }

    /// Structured KERN_PROCARGS2 parse.
    ///
    /// Layout: `[int32 argc][exec_path\0][\0 padding][argv0\0 argv1\0 …][env…]`.
    /// We parse POSITIONALLY — read `exec_path`, skip its NUL padding, then take
    /// exactly `argc` NUL-terminated fields as argv. Crucially we do NOT use
    /// `split(omittingEmptySubsequences:)` (which would drop a legitimately
    /// empty argv element, sliding an env var into the argv window) and we
    /// decode losslessly with `String(decoding:as:)` (a non-UTF-8 argument
    /// yields replacement chars but keeps the field count correct — never
    /// dropped, which would also shift the window).
    private static func procArgs(pid: pid_t) -> (execPath: String, argv: [String])? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
            return nil
        }
        var buffer = [UInt8](repeating: 0, count: size)
        let ok = buffer.withUnsafeMutableBytes { raw in
            sysctl(&mib, 3, raw.baseAddress, &size, nil, 0) == 0
        }
        guard ok, size > MemoryLayout<Int32>.size else { return nil }
        buffer.removeLast(buffer.count - size)

        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        guard argc > 0 else { return nil }

        // Cursor over the bytes after the argc int.
        var i = MemoryLayout<Int32>.size
        let end = buffer.count

        // exec_path: bytes up to the first NUL.
        let execStart = i
        while i < end, buffer[i] != 0 {
            i += 1
        }
        guard i < end else { return nil } // no terminator → malformed
        let execPath = String(decoding: buffer[execStart ..< i], as: UTF8.self)
        i += 1 // consume the exec_path terminator

        // Skip the NUL padding between exec_path and argv0.
        while i < end, buffer[i] == 0 {
            i += 1
        }

        // Take exactly argc NUL-terminated fields, preserving empty ones.
        var argv: [String] = []
        argv.reserveCapacity(Int(argc))
        for _ in 0 ..< Int(argc) {
            guard i < end else { break }
            let fieldStart = i
            while i < end, buffer[i] != 0 {
                i += 1
            }
            argv.append(String(decoding: buffer[fieldStart ..< i], as: UTF8.self))
            i += 1 // consume the field terminator (past `end` is harmless)
        }
        guard argv.count == Int(argc) else { return nil }
        return (execPath, argv)
    }

    /// Whether `argv0` names a shell (so a foreground process matching it is an
    /// idle prompt, not a command worth capturing). Matches the basename with a
    /// leading login-shell `-` stripped.
    private static func isShell(_ argv0: String) -> Bool {
        isShellProcessName(argv0)
    }

    /// Whether the executable at `path` (`executablePath`, with no symlinks)
    /// is the file of a known shell. The name alone proves nothing: a program
    /// can be a file with the name `zsh`. The symlinks resolve at each call,
    /// because an update moves them (`/opt/homebrew/bin/nu`).
    static func isShellFile(_ path: String) -> Bool {
        knownShellPaths.contains { shell in
            guard let resolved = realpath(shell, nil) else { return false }
            defer { free(resolved) }
            return String(cString: resolved) == path
        }
    }

    private static let knownShellBasenames = Set(knownShellPaths.map(shellBasename).filter { !$0.isEmpty })

    /// The shells of `/etc/shells`, the login shell and `$SHELL`.
    private static let knownShellPaths: Set<String> = {
        var shells = Set<String>()
        setusershell()
        while let ptr = getusershell() {
            shells.insert(String(cString: ptr))
        }
        endusershell()

        if let loginShell = getpwuid(getuid())?.pointee.pw_shell { shells.insert(String(cString: loginShell)) }
        if let envShell = ProcessInfo.processInfo.environment["SHELL"] { shells.insert(envShell) }
        return shells
    }()

    /// Join argv into a display command, stripping a leading login-shell `-`.
    /// An earlier version wrote a `run:` line in this form.
    static func displayCommand(_ argv: [String]) -> String? {
        var args = argv
        if let first = args.first, first.hasPrefix("-") {
            args[0] = String(first.dropFirst())
        }
        let joined = args.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return joined.isEmpty ? nil : joined
    }
}
