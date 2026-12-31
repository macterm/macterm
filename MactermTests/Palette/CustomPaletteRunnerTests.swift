import Foundation
@testable import Macterm
import Testing

/// How a palette's commands run (`CustomPaletteScript`): sh, or the
/// interpreter a `#!` names, started from the login shell through one fixed
/// line; and the probe `requires:` uses to name a missing program.
struct CustomPaletteRunnerTests {
    /// The trampoline run by `loginShell` as the runner would run it, minus
    /// `-l` (a test's rc files are nobody's business). stdin is `/dev/null`,
    /// as in the runner: a test never reads the terminal that started it.
    private static func run(
        _ command: String,
        loginShell: String,
        environment: [String: String] = [:]
    ) throws -> (stdout: String, status: Int32) {
        let invocation = CustomPaletteScript.invocation(of: command)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: loginShell)
        process.arguments = ["-c", invocation.line]
        process.environment = ["PATH": "/usr/bin:/bin", "TMPDIR": NSTemporaryDirectory()]
            .merging(environment) { _, new in new }
            .merging(invocation.environment) { _, new in new }
        let output = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        try process.run()
        let stdout = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (stdout, process.terminationStatus)
    }

    @Test
    func the_login_shell_is_handed_one_fixed_line_and_the_command_rides_in_the_environment() {
        let invocation = CustomPaletteScript.invocation(of: #"kubectl get pods -n "$NAMESPACE""#)
        #expect(invocation.line == CustomPaletteScript.trampoline)
        #expect(invocation.environment == [CustomPaletteScript.commandVariable: #"kubectl get pods -n "$NAMESPACE""#])
        // The only syntax the login shell sees is one single-quoted string,
        // which nu, fish, zsh and bash all read literally — so it may hold
        // neither of the two characters fish's single quotes interpret.
        #expect(CustomPaletteScript.trampoline.hasPrefix("/bin/sh -c '"))
        #expect(CustomPaletteScript.trampoline.count(where: { $0 == "'" }) == 2)
        #expect(!CustomPaletteScript.trampoline.contains("\\"))
    }

    /// Run for real by the shells every Mac has, standing in for the login
    /// shell: the command arrives intact, quotes and all, and runs in sh.
    @Test(arguments: ["/bin/zsh", "/bin/bash", "/bin/sh"])
    func a_command_without_a_shebang_runs_in_sh(loginShell: String) throws {
        let result = try Self.run(
            #"if [ -n "$NS" ]; then set -- -n "$NS"; else set -- -A; fi; printf "%s|" "$@""#,
            loginShell: loginShell,
            environment: ["NS": #"it's "prod" $HOME"#]
        )
        #expect(result.status == 0)
        #expect(result.stdout == #"-n|it's "prod" $HOME|"#)
    }

    @Test
    func a_command_stops_at_its_first_failure_and_an_indented_shebang_still_counts() throws {
        let stopped = try Self.run("printf one; false; printf two", loginShell: "/bin/zsh")
        #expect(stopped.status == 1, "errexit, as mise runs a task")
        #expect(stopped.stdout == "one")
        #expect(try Self.run("false || printf handled", loginShell: "/bin/zsh").stdout == "handled")

        #expect(CustomPaletteScript.script("\n  #!/bin/zsh\nprint hi") == "#!/bin/zsh\nprint hi")
        #expect(try Self.run("\n  #!/bin/zsh\nprint -r -- $ZSH_NAME", loginShell: "/bin/bash").stdout == "zsh\n")
    }

    @Test
    func a_command_with_a_shebang_runs_as_a_script_with_that_interpreter_and_leaves_nothing_behind() throws {
        let marker = UUID().uuidString
        let result = try Self.run(
            """
            #!/bin/zsh
            print -r -- "zsh $ZSH_VERSION[1] \(marker) ${MACTERM_PALETTE_COMMAND:-unset}"
            print -r -- "$0"
            exit 4
            """,
            loginShell: "/bin/bash"
        )
        #expect(result.status == 4, "the script's status is the command's")
        let lines = result.stdout.split(separator: "\n").map(String.init)
        #expect(lines.first == "zsh 5 \(marker) unset", "zsh ran it, and the command isn't passed on")
        // The file of the script: `mktemp -t` on macOS ignores `TMPDIR`, so
        // the test asks the script for its path and does not list a folder.
        let file = try #require(lines.dropFirst().first)
        #expect(file.contains("macterm-palette."))
        #expect(!FileManager.default.fileExists(atPath: file), "the file is removed")
    }

    /// The trampoline runs the interpreter on the file and does not exec the
    /// file (issue 1506). The kernel splits the arguments of the line at
    /// spaces and tabs, with no glob, and so does the trampoline.
    @Test
    func a_shebang_gives_its_interpreter_the_arguments_of_its_line_and_then_the_file() throws {
        let result = try Self.run("#!  /bin/echo a\tb  *\n", loginShell: "/bin/zsh")
        #expect(result.status == 0)
        let words = result.stdout.split(separator: " ")
        #expect(words.prefix(3) == ["a", "b", "*"])
        #expect(words.count == 4 && words[3].contains("macterm-palette."))
    }

    /// The kernel ends the `#!` line at a `#`, and so does the trampoline.
    @Test
    func a_hash_ends_the_shebang_line() throws {
        let result = try Self.run("#!/bin/echo a # b\n", loginShell: "/bin/zsh")
        #expect(result.status == 0)
        let words = result.stdout.split(separator: " ")
        #expect(words.first == "a")
        #expect(words.count == 2 && words[1].contains("macterm-palette."))
    }

    @Test
    func a_failing_command_keeps_its_status() throws {
        #expect(try Self.run("exit 3", loginShell: "/bin/zsh").status == 3)
        #expect(try Self.run("macterm-no-such-program", loginShell: "/bin/zsh").status == 127)
    }

    /// Whether a process whose command line contains `marker` is running.
    private static func running(_ marker: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-f", marker]
        process.standardOutput = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// `command` through the real runner the way a listing runs it: the
    /// login shell handed the trampoline, the command in the environment.
    private static func list(_ command: String, timeout: Duration) async throws -> CustomPaletteCommandResult {
        let invocation = CustomPaletteScript.invocation(of: command)
        return try await CustomPaletteRunner.runner(timeout: timeout)(invocation.line, invocation.environment, nil)
    }

    /// A unique `sleep` duration, so `pgrep` finds this test's process only.
    private static func marker() -> String {
        "3\(Int.random(in: 100 ... 999)).\(Int.random(in: 1000 ... 9999))"
    }

    /// A timeout ends the whole command — every stage of a pipeline, not
    /// just the login shell — and returns at once rather than when the
    /// pipeline's last process finally lets go of the output pipe.
    @Test
    func a_timeout_ends_the_command_and_everything_it_started() async throws {
        let marker = Self.marker()
        let started = ContinuousClock.now
        await #expect(throws: CustomPaletteRunner.TimedOut.self) {
            try await Self.list("sleep \(marker) | cat", timeout: .seconds(1))
        }
        #expect(ContinuousClock.now - started < .seconds(5))
        try await Task.sleep(for: .milliseconds(1500))
        #expect(!Self.running("sleep \(marker)"), "nothing it started is left running")
    }

    /// A listing ends when its command does: what it left running in the
    /// background is ended rather than holding the output open.
    @Test
    func a_listing_ends_when_its_command_does() async throws {
        let marker = Self.marker()
        let started = ContinuousClock.now
        let result = try await Self.list("(sleep \(marker) &); echo listed", timeout: .seconds(20))
        #expect(result.stdout.contains("listed"))
        #expect(ContinuousClock.now - started < .seconds(10))
        try await Task.sleep(for: .milliseconds(500))
        #expect(!Self.running("sleep \(marker)"))
    }

    /// Closing the palette cancels the listing's task, and that ends the
    /// command too.
    @Test
    func a_cancelled_listing_ends_its_command() async throws {
        let marker = Self.marker()
        let listing = Task { try await Self.list("sleep \(marker)", timeout: .seconds(60)) }
        try await Task.sleep(for: .milliseconds(1500))
        #expect(Self.running("sleep \(marker)"))
        listing.cancel()
        _ = try? await listing.value
        try await Task.sleep(for: .milliseconds(1500))
        #expect(!Self.running("sleep \(marker)"))
    }

    /// A command is never `sh`'s options, however it starts.
    @Test
    func a_command_starting_with_a_dash_is_a_command() throws {
        let result = try Self.run("-x", loginShell: "/bin/zsh")
        #expect(result.status == 127)
        #expect(try Self.run("#!/bin/sh", loginShell: "/bin/zsh").status == 0, "a one-line script with no newline runs")
    }

    /// A `when:` check passes on exit 0 and only then; each distinct
    /// command runs once.
    @Test
    func a_check_passes_on_exit_zero_and_each_command_runs_once() async {
        let verdicts = await CustomPaletteConditions.evaluate(
            ["true", "false", "exit 3", "macterm-no-such-program"],
            environment: [:],
            currentDirectory: nil,
            runner: CustomPaletteRunner.runner(timeout: .seconds(20))
        )
        #expect(verdicts == ["true": true, "false": false, "exit 3": false, "macterm-no-such-program": false])
    }

    @Test
    func a_program_name_is_one_word_with_nothing_a_shell_expands() {
        for name in ["kubectl", "jq", "docker-compose", "python3.12", "g++", "/usr/local/bin/helm"] {
            #expect(CustomPaletteRequirements.isProgramName(name), "\(name)")
        }
        for name in ["", "kubectl jq", "-v", "k*", "a;b", "$(x)", "ünï"] {
            #expect(!CustomPaletteRequirements.isProgramName(name), "\(name)")
        }
    }

    @Test
    func the_probe_reports_the_missing_programs_in_the_files_order() async {
        final class Calls: @unchecked Sendable {
            var seen: [(command: String, environment: [String: String])] = []
        }
        let calls = Calls()
        let missing = await CustomPaletteRequirements.missing(
            ["kubectl", "jq", "helm"],
            environment: ["PATH": "/somewhere"],
            currentDirectory: "/tmp"
        ) { command, environment, _ in
            calls.seen.append((command, environment))
            return CustomPaletteCommandResult(stdout: "helm\nkubectl\n", stderr: "", status: 0)
        }
        #expect(missing == ["kubectl", "helm"])
        #expect(calls.seen.count == 1)
        #expect(calls.seen[0].command == CustomPaletteScript.trampoline)
        #expect(calls.seen[0].environment[CustomPaletteScript.commandVariable] == CustomPaletteRequirements.probe)
        #expect(calls.seen[0].environment[CustomPaletteRequirements.variable] == "kubectl jq helm")
        #expect(calls.seen[0].environment["PATH"] == "/somewhere")

        let failedProbe = await CustomPaletteRequirements.missing(["kubectl"], environment: [:], currentDirectory: nil) { _, _, _ in
            CustomPaletteCommandResult(stdout: "kubectl\n", stderr: "", status: 1)
        }
        #expect(failedProbe.isEmpty, "a probe that fails says nothing")
        let nothingRequired = await CustomPaletteRequirements.missing([], environment: [:], currentDirectory: nil) { _, _, _ in
            Issue.record("nothing to probe for")
            return CustomPaletteCommandResult(stdout: "", stderr: "", status: 0)
        }
        #expect(nothingRequired.isEmpty)
    }

    @Test
    func the_probe_finds_what_is_on_path_for_real() async {
        let missing = await CustomPaletteRequirements.missing(
            ["sh", "macterm-no-such-program", "ls"],
            environment: [:],
            currentDirectory: nil
        ) { command, environment, _ in
            #expect(command == CustomPaletteScript.trampoline)
            let script = try #require(environment[CustomPaletteScript.commandVariable])
            let result = try Self.run(script, loginShell: "/bin/zsh", environment: environment)
            return CustomPaletteCommandResult(stdout: result.stdout, stderr: "", status: result.status)
        }
        #expect(missing == ["macterm-no-such-program"])
    }

    @Test
    func the_message_names_every_missing_program() {
        #expect(CustomPaletteRequirements.message(missing: ["kubectl"])
            == "This palette needs kubectl, which is not on your PATH.")
        #expect(CustomPaletteRequirements.message(missing: ["kubectl", "jq"])
            == "This palette needs kubectl and jq, which are not on your PATH.")
        #expect(CustomPaletteRequirements.message(missing: ["kubectl", "jq", "helm"])
            == "This palette needs kubectl, jq, and helm, which are not on your PATH.")
    }

    // MARK: - Interactive zsh and bash (issue 0937)

    /// A home whose rc files print on stdout and stderr, read stdin, set
    /// an alias of `printf`, put `bin/` on the PATH, and print at logout:
    /// what a check and a listing must look past.
    private static func noisyHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("macterm-rc-\(UUID().uuidString)")
        let bin = home.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let tool = bin.appendingPathComponent("macterm-rc-tool")
        try "#!/bin/sh\necho tool-ran\n".write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        let rc = """
        echo rc-greeting
        echo rc-warning >&2
        read -r answer
        export PATH="$HOME/bin:$PATH"
        alias printf='echo aliased'
        alias exit='echo aliased'
        alias builtin='echo aliased'
        set -a
        cd /

        """
        for (name, text) in [
            (".zshrc", rc),
            (".bashrc", rc),
            (".bash_profile", ". \"$HOME/.bashrc\"\n"),
            (".zlogout", "echo logout-text\n"),
            (".bash_logout", "echo logout-text\n"),
        ] {
            try text.write(to: home.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        return home
    }

    private static func environment(home: URL) -> [String: String] {
        ["HOME": home.path, "ZDOTDIR": home.path, "PATH": "/usr/bin:/bin"]
    }

    /// A listing in an interactive zsh or bash finds a program that only
    /// the rc puts on the PATH, keeps all the rc's text out of the result,
    /// keeps the command's status, and does not wait on an rc that reads
    /// stdin.
    @Test(arguments: ["/bin/zsh", "/bin/bash"])
    func an_interactive_listing_finds_the_rc_path_and_keeps_the_rc_text_out(shell: String) async throws {
        let home = try Self.noisyHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let invocation = CustomPaletteScript.invocation(
            of: #"macterm-rc-tool; printf 'err' >&2; echo "${MACTERM_PALETTE_MARKER:-no marker}"; "#
                + #"env | grep -c __macterm || true; pwd -P; exit 3"#
        )
        let started = ContinuousClock.now
        let result = try await CustomPaletteRunner.runner(timeout: .seconds(20), shell: shell)(
            invocation.line,
            Self.environment(home: home).merging(invocation.environment) { _, new in new },
            home.path
        )
        #expect(ContinuousClock.now - started < .seconds(10), "the rc's read got end of file")
        let resolved = try #require(realpath(home.path, nil))
        defer { free(resolved) }
        let folder = String(cString: resolved)
        #expect(result.stdout == "tool-ran\nno marker\n0\n\(folder)\n", "no marker, no variable of the line, the runner's folder")
        #expect(result.stderr == "err")
        #expect(result.status == 3)
    }

    /// A check and the `requires:` probe see the PATH of the rc too, and a
    /// check's verdict is the command's status.
    @Test(arguments: ["/bin/zsh", "/bin/bash"])
    func an_interactive_check_and_probe_see_the_rc_path(shell: String) async throws {
        let home = try Self.noisyHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = CustomPaletteRunner.runner(timeout: .seconds(20), shell: shell)
        let verdicts = await CustomPaletteConditions.evaluate(
            ["command -v macterm-rc-tool", "exit 3", "true"],
            environment: Self.environment(home: home),
            currentDirectory: nil,
            runner: runner
        )
        #expect(verdicts == ["command -v macterm-rc-tool": true, "exit 3": false, "true": true])
        let missing = await CustomPaletteRequirements.missing(
            ["macterm-rc-tool", "macterm-no-such-program"],
            environment: Self.environment(home: home),
            currentDirectory: nil,
            runner: runner
        )
        #expect(missing == ["macterm-no-such-program"])
    }

    /// With `-i`, bash puts each job in a process group of its own. The
    /// line turns job control off, so a timeout still ends everything the
    /// command started, and a listing still ends when its command does.
    @Test(arguments: ["/bin/zsh", "/bin/bash"])
    func an_interactive_listing_still_ends_everything_it_started(shell: String) async throws {
        let home = try Self.noisyHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let environment = Self.environment(home: home)
        func list(_ command: String, timeout: Duration) async throws -> CustomPaletteCommandResult {
            let invocation = CustomPaletteScript.invocation(of: command)
            return try await CustomPaletteRunner.runner(timeout: timeout, shell: shell)(
                invocation.line, environment.merging(invocation.environment) { _, new in new }, nil
            )
        }

        let hung = Self.marker()
        let started = ContinuousClock.now
        await #expect(throws: CustomPaletteRunner.TimedOut.self) {
            try await list("sleep \(hung) | cat", timeout: .seconds(2))
        }
        #expect(ContinuousClock.now - started < .seconds(6))
        try await Task.sleep(for: .milliseconds(1500))
        #expect(!Self.running("sleep \(hung)"), "the timeout ended the pipeline")

        let left = Self.marker()
        let quick = ContinuousClock.now
        let result = try await list("(sleep \(left) &); echo listed", timeout: .seconds(20))
        #expect(result.stdout == "listed\n")
        #expect(ContinuousClock.now - quick < .seconds(6), "the background sleep did not hold the output open")
        try await Task.sleep(for: .milliseconds(500))
        #expect(!Self.running("sleep \(left)"), "what it left running was ended")
    }

    /// An rc that replaces the shell (`exec`) never runs the command: a
    /// check fails and a listing fails, never a pass with no rows.
    @Test(arguments: ["/bin/zsh", "/bin/bash"])
    func an_rc_that_replaces_the_shell_fails_closed(shell: String) async throws {
        let home = try Self.noisyHome()
        defer { try? FileManager.default.removeItem(at: home) }
        for name in [".zshrc", ".bashrc"] {
            try "exec /bin/sh -c 'echo replaced'\n".write(to: home.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let runner = CustomPaletteRunner.runner(timeout: .seconds(20), shell: shell)
        let verdicts = await CustomPaletteConditions.evaluate(
            ["true"], environment: Self.environment(home: home), currentDirectory: nil, runner: runner
        )
        #expect(verdicts == ["true": false])
        let invocation = CustomPaletteScript.invocation(of: "echo row")
        let result = try await runner(
            invocation.line, Self.environment(home: home).merging(invocation.environment) { _, new in new }, nil
        )
        #expect(result.stdout.isEmpty)
        #expect(result.status != 0)
    }
}
