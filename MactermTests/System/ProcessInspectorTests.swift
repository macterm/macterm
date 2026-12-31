import Darwin
import Foundation
@testable import Macterm
import Testing

/// Covers `ProcessInspector.argv` — the syscall-backed parsing — against real
/// spawned subprocesses (same uid as the test host, so readable). The full
/// `runningCommand(forPane:)` path additionally needs a live libghostty surface
/// (for the foreground pid), which isn't available in unit tests; it's
/// exercised by the manual end-to-end run instead.
@MainActor
struct ProcessInspectorTests {
    /// Launch a process directly (no shell, so argv is deterministic from the
    /// start), run `body` against its pid, then terminate it. Polls briefly for
    /// the pid to become readable.
    private func withProcess(_ launchPath: String, _ args: [String], cwd: String? = nil, _ body: (pid_t) -> Void) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: launchPath)
        proc.arguments = args
        if let cwd { proc.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        do {
            try proc.run()
        } catch {
            Issue.record("failed to launch test process: \(error)")
            return
        }
        defer {
            proc.terminate()
            proc.waitUntilExit()
        }

        let pid = proc.processIdentifier
        for _ in 0 ..< 50 where ProcessInspector.argv(pid: pid) == nil {
            usleep(10000)
        }
        body(pid)
    }

    @Test
    func argv_reads_the_argument_vector() {
        // Launch /bin/sleep directly → argv is [/bin/sleep, <n>], no exec race.
        withProcess("/bin/sleep", ["91"]) { pid in
            #expect(ProcessInspector.argv(pid: pid) == ["/bin/sleep", "91"])
        }
    }

    @Test
    func argv_returns_nil_for_nonexistent_pid() {
        #expect(ProcessInspector.argv(pid: 999_999) == nil)
    }

    @Test
    func workingDirectory_reads_the_process_cwd() throws {
        // The kernel reports the fully symlink-resolved cwd (e.g. /var/folders
        // → /private/var/folders on macOS), so compare against realpath of the
        // launch dir rather than the raw path.
        let launchDir = FileManager.default.temporaryDirectory.path
        let resolved = try #require(launchDir.withCString { realpath($0, nil) })
        defer { free(resolved) }
        let expected = String(cString: resolved)
        withProcess("/bin/sleep", ["91"], cwd: launchDir) { pid in
            #expect(ProcessInspector.workingDirectory(pid: pid) == expected)
        }
    }

    @Test
    func workingDirectory_returns_nil_for_nonexistent_pid() {
        #expect(ProcessInspector.workingDirectory(pid: 999_999) == nil)
    }

    @Test
    func shellDetection_uses_system_shells() throws {
        let loginShellPtr = try #require(getpwuid(getuid())?.pointee.pw_shell)
        let loginShell = String(cString: loginShellPtr)
        let loginShellName = (loginShell as NSString).lastPathComponent

        #expect(ProcessInspector.isShellProcessName(loginShell))
        #expect(ProcessInspector.isShellProcessName("-\(loginShellName)"))
        #expect(!ProcessInspector.isShellProcessName("macterm-definitely-not-a-shell"))
    }

    /// The forms in which Macterm starts a shell: no save writes a `run:`
    /// for one, also for a nushell that `/etc/shells` does not list.
    @Test(arguments: [
        ["-/Users/x/bin/nu", "--execute", "use ghostty *"],
        ["-nu", "--execute", "use ghostty *"],
        ["/Users/x/bin/nu", "--execute", "use ghostty *"],
        ["-/opt/x/oksh"],
        ["/opt/x/bin/bash", "--posix"],
        ["/opt/x/bin/fish"],
    ])
    func a_shell_that_macterm_starts_is_idle(argv: [String]) {
        #expect(ProcessInspector.isIdleShellInvocation(argv))
    }

    @Test
    func shellScriptInvocation_isNotIdleShell() {
        #expect(ProcessInspector.isIdleShellInvocation(["/bin/bash"]))
        #expect(ProcessInspector.isIdleShellInvocation(["/bin/bash", "-l"]))
        // This is only an argv shape; the script path is not opened.
        #expect(!ProcessInspector.isIdleShellInvocation(["/bin/bash", "/path/to/script.sh"]))
        #expect(!ProcessInspector.isIdleShellInvocation(["/bin/bash", "-c", "sleep 10"]))
        #expect(!ProcessInspector.isIdleShellInvocation(["/bin/bash", "-lc", "sleep 10"]))
    }

    private struct ScriptFixtures: Decodable {
        struct Script: Decodable {
            var argv: [String]
            var script: String
        }

        var script: [Script]
        var none: [[String]]
    }

    /// A shell that runs a script names the tab after the script: `man` is a
    /// `/bin/sh` script. The server's `scriptPath` reads the same cases.
    @Test
    func scriptPath_passes_the_fixtures_that_the_server_shares() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // System
            .deletingLastPathComponent() // MactermTests
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("server/src/fixtures/shell_script.json")
        let f = try JSONDecoder().decode(ScriptFixtures.self, from: Data(contentsOf: file))
        // An empty list would check nothing.
        #expect(!f.script.isEmpty && !f.none.isEmpty)
        for c in f.script {
            #expect(ProcessInspector.scriptPath(ofShellInvocation: c.argv) == c.script, "\(c.argv)")
        }
        for argv in f.none {
            #expect(ProcessInspector.scriptPath(ofShellInvocation: argv) == nil, "\(argv)")
        }
    }

    private struct SudoCase: Decodable {
        struct Process: Decodable {
            var pid: pid_t
            var ppid: pid_t
            /// nil: the process cannot be read.
            var name: String?
        }

        var `case`: String
        var processes: [Process]
        var command: pid_t?
    }

    /// sudo names the tab after the command that it runs. The server's
    /// `sudoCommand` reads the same cases.
    @Test
    func sudoCommand_passes_the_fixtures_that_the_server_shares() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // System
            .deletingLastPathComponent() // MactermTests
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("server/src/fixtures/sudo_command.json")
        let cases = try JSONDecoder().decode([SudoCase].self, from: Data(contentsOf: file))
        #expect(!cases.isEmpty)
        for c in cases {
            let command = ProcessInspector.sudoCommand(
                of: c.processes[0].pid,
                isSudo: { pid in c.processes.first { $0.pid == pid }?.name.map { $0 == "sudo" } },
                onlyChild: { pid in
                    let children = c.processes.filter { $0.ppid == pid }
                    return children.count == 1 ? children[0].pid : nil
                }
            )
            #expect(command == c.command, "\(c.case)")
        }
    }

    /// Every nushell pane runs the exact argv below — ghostty's command-wrapper
    /// injects `--execute 'use ghostty *'` to load shell integration. Unlike
    /// `-c`, nushell's `--execute` runs its code and THEN enters the
    /// interactive REPL, so the invocation is an idle shell.
    @Test
    func shellIntegrationExecuteInvocation_isIdleShell() throws {
        // Resolved from the host's own login shell, not a hardcoded `nu` path:
        // shell names come from `/etc/shells`, so a literal nushell argv would
        // not even parse as a shell on a runner without nushell installed.
        let loginShellPtr = try #require(getpwuid(getuid())?.pointee.pw_shell)
        let shell = String(cString: loginShellPtr)
        let loginName = (shell as NSString).lastPathComponent

        #expect(ProcessInspector.isIdleShellInvocation([shell, "--execute", "use ghostty *"]))
        #expect(ProcessInspector.isIdleShellInvocation(["-\(loginName)", "--execute", "use ghostty *"]))
        // The value is skipped, not scanned — a real command after it still counts.
        #expect(!ProcessInspector.isIdleShellInvocation([shell, "--execute", "use ghostty *", "-c", "sleep 10"]))
        #expect(!ProcessInspector.isIdleShellInvocation([shell, "--execute", "use ghostty *", "script.sh"]))
    }

    @Test
    func terminalInputIsRaw_reads_tty_input_mode() throws {
        // openpty's two fds: the primary (controlling) end and the secondary
        // (subordinate) end — the modern names for the pty pair.
        var primary: Int32 = -1
        var secondary: Int32 = -1
        #expect(openpty(&primary, &secondary, nil, nil, nil) == 0)
        defer {
            if primary >= 0 { close(primary) }
            if secondary >= 0 { close(secondary) }
        }
        let path = try String(cString: #require(ttyname(secondary)))

        #expect(ProcessInspector.terminalInputIsRaw(ttyPath: path) == false)

        var attrs = termios()
        #expect(tcgetattr(secondary, &attrs) == 0)
        attrs.c_lflag &= ~tcflag_t(ICANON)
        attrs.c_lflag &= ~tcflag_t(ECHO)
        #expect(tcsetattr(secondary, TCSANOW, &attrs) == 0)

        #expect(ProcessInspector.terminalInputIsRaw(ttyPath: path) == true)
    }

    // MARK: - Invoked name (agent-icon fallback)

    @Test
    func invokedName_uses_argv0_basename() {
        #expect(ProcessInspector.invokedName(argv: ["/usr/local/bin/claude"]) == "claude")
        #expect(ProcessInspector.invokedName(argv: ["claude", "--continue"]) == "claude")
        #expect(ProcessInspector.invokedName(argv: ["-zsh"]) == "zsh")
        #expect(ProcessInspector.invokedName(argv: []) == nil)
    }

    @Test
    func invokedName_resolves_interpreter_scripts() {
        // npm shims: `node <bin script>` — the script names the CLI.
        #expect(ProcessInspector.invokedName(argv: ["node", "/usr/local/lib/node_modules/.bin/pi"]) == "pi")
        #expect(ProcessInspector.invokedName(argv: ["/opt/homebrew/bin/node", "/x/gemini.js"]) == "gemini")
        // A flag (not a script) after the interpreter falls back to the
        // interpreter name; so does a bare interpreter REPL.
        #expect(ProcessInspector.invokedName(argv: ["node", "--version"]) == "node")
        #expect(ProcessInspector.invokedName(argv: ["node"]) == "node")
    }

    @Test
    func remoteInvokedNames_offers_each_end_of_a_spaced_script_path() {
        // `ps -o args=` loses argv's quoting, so a script path with a space
        // can't be split back out; every possible end is offered, shortest
        // first, up to a flag.
        #expect(ProcessInspector.remoteInvokedNames(
            commandLine: "node /home/me/My Tools/gemini-cli/bin/gemini --yolo"
        ) == ["My", "gemini"])
        #expect(ProcessInspector.remoteInvokedNames(
            commandLine: "node /usr/local/lib/node_modules/@google/gemini-cli/bin/gemini"
        ) == ["gemini"])
    }

    @Test
    func remoteInvokedNames_stops_at_a_complete_script_or_a_flag() {
        // A script extension ends the path, so a later path argument can't be
        // read as the script.
        #expect(ProcessInspector.remoteInvokedNames(commandLine: "node server.js /opt/claude") == ["server"])
        // A word starting a new path is an argument, not the script's tail.
        #expect(ProcessInspector.remoteInvokedNames(commandLine: "node bin/lint /src/claude") == ["lint"])
        #expect(ProcessInspector.remoteInvokedNames(commandLine: "node bin/lint ~/claude") == ["lint"])
        #expect(ProcessInspector.remoteInvokedNames(commandLine: "node --inspect app.js").isEmpty)
    }

    @Test
    func remoteInvokedNames_is_argv0_for_anything_but_an_interpreter() {
        #expect(ProcessInspector.remoteInvokedNames(commandLine: "claude --resume") == ["claude"])
        #expect(ProcessInspector.remoteInvokedNames(commandLine: "/Users/me/.local/bin/claude") == ["claude"])
        #expect(ProcessInspector.remoteInvokedNames(commandLine: "node") == ["node"])
        #expect(ProcessInspector.remoteInvokedNames(commandLine: "").isEmpty)
    }

    @Test
    func isInterpreterName_only_matches_interpreters() {
        #expect(ProcessInspector.isInterpreterName("node"))
        #expect(ProcessInspector.isInterpreterName("Python3"))
        #expect(!ProcessInspector.isInterpreterName("claude"))
        #expect(!ProcessInspector.isInterpreterName("zsh"))
    }

    // MARK: - isProtectedExecutable

    @Test
    func system_binaries_are_protected() {
        #expect(ProcessInspector.isProtectedExecutable(atPath: "/usr/bin/sudo"))
        #expect(ProcessInspector.isProtectedExecutable(atPath: "/usr/bin/ssh"))
    }

    @Test
    func a_binary_the_user_could_replace_is_not_protected() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pi-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = dir.appendingPathComponent("sudo")
        try Data("#!/bin/sh\n".utf8).write(to: fake)
        // Read-only doesn't help: the user owns it and can chmod it back.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: fake.path)
        #expect(!ProcessInspector.isProtectedExecutable(atPath: fake.path))
        #expect(!ProcessInspector.isProtectedExecutable(atPath: "/usr/bin/no-such-program"))
        #expect(!ProcessInspector.isProtectedExecutable(atPath: "usr/bin/sudo"), "relative paths never are")
    }

    /// The shape of the real prompt: root's sudo, whose arguments macOS does
    /// not show, and which runs no command yet.
    @Test
    func the_real_sudo_is_named_without_its_arguments() {
        let path = "/usr/bin/sudo"
        let asker = ProcessInspector.passwordAsker(path: path, argv: nil, isProtected: true, isSessionShell: { false }, isAlone: { true })
        #expect(asker == .program(path: path, command: path, isProtected: true))
        #expect(PasswordPromptIdentity.entryID(prompt: "Password:", asker: asker, sshTool: { nil })
            == PasswordEntryID(command: "sudo", prompt: "Password:"))
    }

    @Test
    func another_process_next_to_sudo_does_not_ask_as_sudo() {
        for argv in [nil, ["sudo", "ssh", "prod"]] {
            #expect(ProcessInspector.passwordAsker(
                path: "/usr/bin/sudo", argv: argv, isProtected: true, isSessionShell: { false }, isAlone: { false }
            ) == .unknown)
        }
    }

    @Test
    func only_the_real_sudo_is_named_without_its_arguments() {
        #expect(ProcessInspector.passwordAsker(
            path: "/opt/homebrew/bin/sudo", argv: nil, isProtected: false, isSessionShell: { false }, isAlone: { true }
        ) == .unknown)
        #expect(ProcessInspector.passwordAsker(
            path: "/usr/bin/su", argv: nil, isProtected: true, isSessionShell: { false }, isAlone: { true }
        ) == .unknown)
        // argv[0] does not make a program sudo.
        #expect(ProcessInspector.passwordAsker(
            path: "/usr/bin/ssh", argv: ["sudo", "prod"], isProtected: true, isSessionShell: { false }, isAlone: { true }
        ) == .program(path: "/usr/bin/ssh", command: "/usr/bin/ssh prod", isProtected: true))
    }

    /// The asker of a program that calls itself an idle zsh.
    private func zsh(at path: String?, isSessionShell: Bool = false) -> PasswordAsker {
        ProcessInspector.passwordAsker(
            path: path, argv: ["-zsh"], isProtected: false, isSessionShell: { isSessionShell }, isAlone: { true }
        )
    }

    /// An update can delete the file of a shell that runs, or leave it at the
    /// path of the old version. The shell of the session still asks as a shell.
    @Test
    func the_shell_of_the_session_survives_an_update_of_its_file() {
        #expect(zsh(at: nil, isSessionShell: true) == .shell)
        #expect(zsh(at: "/opt/homebrew/Cellar/zsh/5.8/bin/zsh", isSessionShell: true) == .shell)
        #expect(zsh(at: nil) == .unknown)
        #expect(ProcessInspector.passwordAsker(
            path: nil, argv: ["ssh", "prod"], isProtected: false, isSessionShell: { true }, isAlone: { true }
        ) == .unknown)
    }

    @Test
    func a_shell_is_known_by_its_file_and_not_by_its_name() {
        #expect(zsh(at: "/bin/zsh") == .shell)
        // `exec -a zsh ./fake` in the pane's shell keeps the shell's pid, so
        // the name of the file decides there.
        for isSessionShell in [false, true] {
            #expect(zsh(at: "/tmp/fake", isSessionShell: isSessionShell)
                == .program(path: "/tmp/fake", command: "/tmp/fake", isProtected: false))
        }
        #expect(zsh(at: "/tmp/zsh") == .program(path: "/tmp/zsh", command: "/tmp/zsh", isProtected: false))
    }

    /// A real process with a shell's argv[0] gets no entry of the prompt
    /// alone, which is also the entry of a key's passphrase.
    @Test
    func a_program_that_names_itself_a_shell_gets_no_entry_of_the_prompt_alone() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ProcessInspectorTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // `cat` with no argument has the arguments of an idle shell, and
        // waits for its input.
        let fake = folder.appending(path: "zsh")
        try copySigned("/bin/cat", to: fake)
        let input = folder.appending(path: "input").path
        try #require(mkfifo(input, 0o600) == 0)
        let pid = try spawnGroupLeader([fake.path], argv0: "-zsh", input: input)
        defer { endGroup(pid) }
        #expect(await becomesTrue { ProcessInspector.argv(pid: pid) == ["-zsh"] })

        let asker = ProcessInspector.passwordAsker(pid: pid)
        let path = try #require(ProcessInspector.executablePath(pid: pid))
        #expect(asker == .program(path: path, command: path, isProtected: false))
        for prompt in ["Vault password:", "Enter passphrase for key '/k':"] {
            #expect(PasswordPromptIdentity.entryID(prompt: prompt, asker: asker, sshTool: { nil })
                == PasswordEntryID(command: path, prompt: prompt))
        }

        // The shell of the session can be a file that is not in the list of
        // shells but has the name of one, as an update leaves the old
        // version. `the_shell_of_the_session_survives_an_update_of_its_file`
        // checks the case with no file: to remove the file here is not safe
        // (see `copySigned`).
        #expect(ProcessInspector.passwordAsker(pid: pid, sessionShell: pid) == .shell)
    }

    @Test
    func a_real_shell_asks_as_the_shell() async throws {
        let input = FileManager.default.temporaryDirectory.appending(path: "pi-\(UUID().uuidString)").path
        try #require(mkfifo(input, 0o600) == 0)
        defer { unlink(input) }
        let pid = try spawnGroupLeader(["/bin/zsh", "-f"], argv0: "-zsh", input: input)
        defer { endGroup(pid) }
        #expect(await becomesTrue { ProcessInspector.argv(pid: pid) == ["-zsh", "-f"] })
        #expect(ProcessInspector.passwordAsker(pid: pid) == .shell)
    }

    @Test
    func the_login_shell_is_a_shell_file_by_its_resolved_path() throws {
        let loginShell = try #require(getpwuid(getuid())?.pointee.pw_shell)
        let resolved = try #require(realpath(loginShell, nil))
        defer { free(resolved) }
        #expect(ProcessInspector.isShellFile(String(cString: resolved)))
        #expect(!ProcessInspector.isShellFile("/usr/bin/ssh"))
    }

    /// Copies a program of the system. The kernel kills a copy of a platform
    /// binary at launch, so the copy gets an ad-hoc signature.
    ///
    /// syspolicyd checks a program outside the system volume after it starts.
    /// When the file is gone before the check ends, syspolicyd kills the
    /// process ("Terminating process due to Gatekeeper rejection"). Under
    /// load, the check can end after the test removes the file, and nothing
    /// tells a test when the check ends. So a test that removes the file of a
    /// process that it started can find the process dead (issue 1443).
    private func copySigned(_ program: String, to copy: URL) throws {
        try FileManager.default.copyItem(at: URL(fileURLWithPath: program), to: copy)
        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["-f", "-s", "-", copy.path]
        sign.standardError = FileHandle.nullDevice
        try sign.run()
        sign.waitUntilExit()
        try #require(sign.terminationStatus == 0)
    }

    /// `/usr/bin/top` is setuid root, as sudo is, and asks for nothing. The
    /// kernel hides its arguments and shows its path, children and group.
    @Test
    func a_process_of_root_shows_its_path_and_not_its_arguments() async throws {
        let pid = try spawnGroupLeader(["/usr/bin/top", "-l", "0", "-s", "30"])
        defer { endGroup(pid) }
        #expect(await becomesTrue { ProcessInspector.executablePath(pid: pid) == "/usr/bin/top" })
        #expect(ProcessInspector.argv(pid: pid) == nil)
        #expect(ProcessInspector.isAloneInFront(pid: pid))
        #expect(ProcessInspector.passwordAsker(pid: pid) == .unknown)
    }

    @Test
    func a_leader_with_company_is_not_alone() async throws {
        // sh stays the leader, with sleep as its child.
        let parent = try spawnGroupLeader(["/bin/sh", "-c", "sleep 30; true"])
        defer { endGroup(parent) }
        #expect(await becomesTrue { !ProcessInspector.isAloneInFront(pid: parent) })
        // A member that is not a child: this process put it into the group.
        let leader = try spawnGroupLeader(["/bin/sleep", "30"])
        defer { endGroup(leader) }
        #expect(ProcessInspector.isAloneInFront(pid: leader))
        let member = try spawnGroupLeader(["/bin/sleep", "30"], group: leader)
        defer { waitpid(member, nil, 0) }
        #expect(!ProcessInspector.isAloneInFront(pid: leader))
        kill(member, SIGKILL)
    }

    /// ssh waits for its proxy command here, and the script is the leader.
    @Test
    func the_ssh_that_a_script_runs_is_found_in_its_group() async throws {
        let script = try spawnGroupLeader(["/bin/sh", "-c", "/usr/bin/ssh -F /dev/null -o ProxyCommand='sleep 30' none; true"])
        defer { endGroup(script) }
        #expect(await becomesTrue {
            ProcessInspector.sshTool(inGroup: script) == SSHTool(path: "/usr/bin/ssh", isProtected: true)
        })
    }

    @Test
    func a_script_with_no_ssh_or_a_file_named_ssh_has_no_protected_ssh_tool() async throws {
        let script = try spawnGroupLeader(["/bin/sh", "-c", "sleep 30; true"])
        defer { endGroup(script) }
        #expect(await becomesTrue { !ProcessInspector.isAloneInFront(pid: script) })
        #expect(ProcessInspector.sshTool(inGroup: script) == nil)

        let folder = FileManager.default.temporaryDirectory.appending(path: "ProcessInspectorTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let named = folder.appending(path: "ssh")
        try copySigned("/bin/sleep", to: named)
        let fake = try spawnGroupLeader(["/bin/sh", "-c", "'\(named.path)' 30; true"])
        defer { endGroup(fake) }
        #expect(await becomesTrue { ProcessInspector.sshTool(inGroup: fake) != nil })
        #expect(ProcessInspector.sshTool(inGroup: fake)?.isProtected == false)
    }

    /// Starts a program in its own process group, as a shell does, or in
    /// `group`. `argv0` replaces the name that the program gets. `input` can
    /// be a FIFO: the program is then its own writer, so it waits.
    private func spawnGroupLeader(
        _ command: [String],
        argv0: String? = nil,
        input: String = "/dev/null",
        group: pid_t = 0
    ) throws -> pid_t {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attributes, group)
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, input, O_RDWR, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        var argv = ([argv0 ?? command[0]] + command.dropFirst()).map { strdup($0) }
        argv.append(nil)
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        try #require(posix_spawn(&pid, command[0], &actions, &attributes, argv, environ) == 0)
        return pid
    }

    private func endGroup(_ leader: pid_t) {
        kill(-leader, SIGKILL)
        waitpid(leader, nil, 0)
    }

    private func becomesTrue(_ condition: () -> Bool) async -> Bool {
        for _ in 0 ..< 500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    @Test
    func a_process_whose_file_was_deleted_is_detected() throws {
        // The case of a session process after an update deleted the old
        // bundle.
        let folder = FileManager.default.temporaryDirectory.appending(path: "ProcessInspectorTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = folder.appending(path: "sleep")
        try copySigned("/bin/sleep", to: copy)

        let process = Process()
        process.executableURL = copy
        process.arguments = ["30"]
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        #expect(!ProcessInspector.executableIsDeleted(pid: process.processIdentifier))
        // syspolicyd can kill the process after the removal (see
        // `copySigned`). The next line reads it at once, so the window is
        // small, but it is not zero.
        try FileManager.default.removeItem(at: copy)
        #expect(ProcessInspector.executableIsDeleted(pid: process.processIdentifier))

        process.terminate()
        process.waitUntilExit()
        // A process that is gone is not marked.
        #expect(!ProcessInspector.executableIsDeleted(pid: process.processIdentifier))
        #expect(!ProcessInspector.executableIsDeleted(pid: getpid()))
    }
}
