import Foundation
@testable import Macterm
import Testing

/// Save Layout of a project that no window showed since the launch: its panes
/// have no view and no link, so the server says what runs (issue 1452).
@MainActor
struct AppStateSaveLayoutTests {
    @MainActor
    private struct Fixture {
        let state: AppState
        let files: ProjectFileStore
        let project: Project
        let session: String

        /// The one pane of the saved file.
        func saved() throws -> LayoutPane {
            let file = try #require(try files.loadFull(forProjectPath: project.path)?.layoutFile)
            guard case let .pane(pane) = try #require(file.tabs.first).layout else {
                throw LayoutFileError.noTabs
            }
            return pane
        }

        func fileText() -> String? {
            try? String(contentsOf: files.directoryURL.appendingPathComponent("test.yaml"), encoding: .utf8)
        }

        /// A layout file of the project with one tab of `tab`.
        func writeFileWithRun(tab: String = "{ run: sleep 888 }") throws {
            try FileManager.default.createDirectory(at: files.directoryURL, withIntermediateDirectories: true)
            try "name: proj\npath: \(project.path)\ntabs:\n  - \(tab)\n"
                .write(to: files.directoryURL.appendingPathComponent("test.yaml"), atomically: true, encoding: .utf8)
        }
    }

    private func fixture(path: String = "/tmp/save-layout") throws -> Fixture {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-tests-save-\(UUID().uuidString)", isDirectory: true)
        let files = ProjectFileStore(directoryURL: dir)
        let state = TestModel.appState(projectFiles: files)
        let project = TestModel.project(state, name: "proj", path: path, select: false)
        let session = try #require(state.panes(inProject: project.id).first?.sessionName)
        return Fixture(state: state, files: files, project: project, session: session)
    }

    /// The answer to `session.inspect`. With `job` false it is that of a
    /// session of an older build, which gives no job and no command line.
    private func terminal(
        busy: Bool?,
        argv: [String]? = nil,
        job: Bool = true,
        command: String? = nil,
        forked: Bool? = nil
    ) -> MactermProtocol.TerminalState {
        let words = argv?.map { ProtocolBin(Data($0.utf8)) }
        return MactermProtocol.TerminalState(
            cols: 80,
            rows: 24,
            scrollbackTotal: 24,
            scrollbackOffset: 0,
            scrollbackLen: 24,
            altScreen: false,
            foregroundArgv: words,
            busy: busy,
            command: command.map { ProtocolBin(Data($0.utf8)) },
            job: job ? words.map { [MactermProtocol.JobProcess(argv: $0, onTerminal: true)] } : nil,
            foregroundForked: forked
        )
    }

    // MARK: - Local

    @Test
    func a_pane_that_no_window_showed_saves_what_its_session_runs() async throws {
        let f = try fixture()
        let session = f.session
        f.state.sessionClient.listSessions = { [SessionInfo(name: session, shellPID: 4242)] }
        f.state.readLocalShell = { shell, _ in
            shell == 4242 ? LayoutPaneReading(command: "sleep 888", folder: "/tmp/save-layout/logs") : nil
        }

        #expect(await f.state.saveLayout(project: f.project) == nil)

        #expect(try f.saved().run == "sleep 888")
        #expect(try f.saved().cwd == "./logs")
    }

    @Test
    func a_pane_whose_shell_exited_runs_nothing() async throws {
        let f = try fixture()
        try f.writeFileWithRun()
        let session = f.session
        f.state.sessionClient.listSessions = { [SessionInfo(name: session, isRunning: false)] }

        #expect(await f.state.saveLayout(project: f.project) == nil)

        #expect(try f.saved().run == nil)
    }

    @Test(arguments: [true, false])
    func a_save_that_cannot_read_a_pane_keeps_the_file(serverAnswers: Bool) async throws {
        let f = try fixture()
        try f.writeFileWithRun()
        let before = try #require(f.fileText())
        // The server lists no session of the pane, or does not answer.
        f.state.sessionClient.listSessions = { serverAnswers ? [] : nil }

        let error = await f.state.saveLayout(project: f.project)

        guard case .unreadPanes(host: nil)? = error as? LayoutFileError else {
            Issue.record("expected unreadPanes, got \(String(describing: error))")
            return
        }
        #expect(f.fileText() == before)
    }

    @Test
    func a_save_that_cannot_read_a_pane_writes_a_file_with_nothing_to_lose() async throws {
        let f = try fixture()
        f.state.sessionClient.listSessions = { nil }

        #expect(await f.state.saveLayout(project: f.project) == nil)

        #expect(try f.saved().run == nil)
    }

    @Test(arguments: [
        "{ shell: /bin/zsh }",
        "{ split: { direction: horizontal, first: {}, second: { run: sleep 888 } } }",
    ])
    func a_program_anywhere_in_the_file_keeps_it(tab: String) async throws {
        let f = try fixture()
        try f.writeFileWithRun(tab: tab)
        let before = try #require(f.fileText())
        f.state.sessionClient.listSessions = { nil }

        #expect(await f.state.saveLayout(project: f.project) is LayoutFileError)
        #expect(f.fileText() == before)
    }

    @Test
    func a_command_whose_arguments_do_not_read_is_not_a_prompt() {
        // launchd is root's: macOS gives its arguments to no other user.
        #expect(LayoutPaneReading.local(front: 1) == LayoutPaneReading(hidden: "launchd"))
    }

    @Test
    func a_command_that_does_not_show_is_named_and_the_file_stays() async throws {
        let f = try fixture()
        try f.writeFileWithRun()
        let before = try #require(f.fileText())
        let session = f.session
        f.state.sessionClient.listSessions = { [SessionInfo(name: session, shellPID: 4242)] }
        f.state.readLocalShell = { _, _ in LayoutPaneReading(hidden: "sudo") }

        let error = await f.state.saveLayout(project: f.project)

        guard case .unreadCommand("sudo")? = error as? LayoutFileError else {
            Issue.record("expected unreadCommand, got \(String(describing: error))")
            return
        }
        #expect(f.fileText() == before)
    }

    // MARK: - Remote

    @Test
    func a_remote_pane_that_no_window_showed_saves_what_its_host_says() async throws {
        let f = try fixture(path: "devbox:~/dev/api")
        let state = terminal(busy: true, argv: ["sleep", "888"])
        f.state.sessionClient.inspectSession = { _ in state }

        #expect(await f.state.saveLayout(project: f.project) == nil)

        #expect(try f.saved().run == "sleep 888")
    }

    @Test
    func a_remote_project_with_no_connection_keeps_the_file() async throws {
        let f = try fixture(path: "devbox:~/dev/api")
        try f.writeFileWithRun()
        let before = try #require(f.fileText())
        f.state.sessionClient.inspectSession = { _ in nil }

        let error = await f.state.saveLayout(project: f.project)

        guard case .unreadPanes(host: "devbox")? = error as? LayoutFileError else {
            Issue.record("expected unreadPanes for devbox, got \(String(describing: error))")
            return
        }
        #expect(f.fileText() == before)
    }

    @Test
    func a_host_that_stops_answering_is_not_read_from_what_the_link_said() async throws {
        let f = try fixture(path: "devbox:~/dev/api")
        try f.writeFileWithRun()
        let before = try #require(f.fileText())
        let pane = try #require(f.state.panes(inProject: f.project.id).first)
        pane.applyForeground(SessionForeground(comm: "sleep", isIdle: false, isShell: false, command: "sleep 888"))
        f.state.sessionClient.inspectSession = { _ in nil }

        let error = await f.state.saveLayout(project: f.project)

        guard case .unreadPanes(host: "devbox")? = error as? LayoutFileError else {
            Issue.record("expected unreadPanes, got \(String(describing: error))")
            return
        }
        #expect(f.fileText() == before)

        #expect(await f.state.applyLayout(project: f.project) == nil)
        #expect(f.state.isLayoutApplyPending)
        #expect(f.state.layoutApplyUnread == .host("devbox"))
    }

    @Test
    func a_host_with_plain_shells_is_not_told_to_connect() async throws {
        let f = try fixture(path: "devbox:~/dev/api")
        try f.writeFileWithRun()
        f.state.sessionClient.inspectSession = { _ in nil }
        f.state.isPlainHost = { $0 == "devbox" }

        let error = await f.state.saveLayout(project: f.project)

        guard case .plainHost("devbox")? = error as? LayoutFileError else {
            Issue.record("expected plainHost, got \(String(describing: error))")
            return
        }
    }

    @Test
    func a_hosts_answer_gives_the_command_in_front() {
        let shell = terminal(busy: false, argv: ["-zsh"])
        #expect(LayoutPaneReading.remote(shell, reported: nil) == LayoutPaneReading())
        #expect(LayoutPaneReading.remote(terminal(busy: true, argv: ["zsh"]), reported: nil) == LayoutPaneReading())
        #expect(
            LayoutPaneReading.remote(terminal(busy: true, argv: ["sh", "deploy.sh"]), reported: nil)
                == LayoutPaneReading(command: "sh deploy.sh")
        )
        // A program that sets its title has its whole line as one argument.
        #expect(
            LayoutPaneReading.remote(terminal(busy: true, argv: ["npm run dev"]), reported: "npm run dev")
                == LayoutPaneReading(command: "npm run dev")
        )
        // The link's command line is what an apply matches when there is no job.
        #expect(
            LayoutPaneReading.remote(terminal(busy: true, argv: ["npm"], job: false), reported: "npm run dev")
                == LayoutPaneReading(command: "npm run dev", unwritten: "npm")
        )
        // The shell's line keeps what the arguments do not show.
        #expect(
            LayoutPaneReading.remote(terminal(busy: true, argv: ["make"], command: "nice make"), reported: nil)
                == LayoutPaneReading(command: "nice make", argumentsLine: "make")
        )
        // A session of an older build does not show a pipe, so its command is
        // not written.
        #expect(
            LayoutPaneReading.remote(terminal(busy: true, argv: ["sleep", "888"], job: false), reported: nil)
                == LayoutPaneReading(command: "sleep 888", unwritten: "sleep 888")
        )
        // Arguments that the host cut are not a command.
        let cut = terminal(busy: true, argv: ["java", String(repeating: "x", count: 1018)])
        #expect(LayoutPaneReading.remote(cut, reported: nil) == nil)
        #expect(LayoutPaneReading.remote(nil, reported: nil) == nil)
        #expect(LayoutPaneReading.remote(nil, reported: "npm run dev") == nil)
        #expect(LayoutPaneReading.remote(terminal(busy: nil), reported: nil) == nil)
        #expect(LayoutPaneReading.remote(terminal(busy: true), reported: nil) == nil)
    }

    @Test(arguments: [true, false])
    func a_command_with_no_line_is_never_written(fileHasRun: Bool) async throws {
        let f = try fixture()
        try f.writeFileWithRun(tab: fileHasRun ? "{ run: sleep 888 }" : "{}")
        let session = f.session
        f.state.sessionClient.listSessions = { [SessionInfo(name: session, shellPID: 4242)] }
        f.state.readLocalShell = { _, _ in
            LayoutPaneReading(command: "tail -f notes.md", unwritten: "tail")
        }
        var leftOut: [String] = []

        let error = await f.state.saveLayout(project: f.project) { leftOut = $0.map(\.command) }

        if fileHasRun {
            guard case let .unwritableCommands(left) = error as? LayoutFileError, left.map(\.command) == ["tail"] else {
                Issue.record("\(String(describing: error))")
                return
            }
            #expect(try f.saved().run == "sleep 888")
        } else {
            #expect(error == nil)
            #expect(leftOut == ["tail"])
            #expect(try f.saved().run == nil)
        }
    }

    /// `while true; do date; done | tee log`: the leader is a shell whose output
    /// goes into the pipe.
    @Test
    func a_loop_of_a_pipeline_is_a_command_and_not_a_prompt() {
        let line = "while true; do date; sleep 1; done | tee log"
        var state = terminal(busy: true, argv: ["zsh"], command: line)
        state.job = [
            MactermProtocol.JobProcess(argv: [ProtocolBin(Data("zsh".utf8))], onTerminal: false),
            MactermProtocol.JobProcess(argv: [ProtocolBin(Data("tee".utf8)), ProtocolBin(Data("log".utf8))], onTerminal: false),
        ]
        #expect(LayoutPaneReading.isSubshell(state))
        let reading = LayoutPaneReading.remote(state, reported: nil)
        #expect(reading?.unwritten?.hasPrefix("while true; do date;") == true)
        // The first process of another pipeline is no shell.
        var pipe = state
        pipe.job?[0].argv = [ProtocolBin(Data("tail".utf8))]
        #expect(!LayoutPaneReading.isSubshell(pipe))
        // A shell at its prompt has the terminal.
        #expect(!LayoutPaneReading.isSubshell(terminal(busy: true, argv: ["zsh"])))
        #expect(!LayoutPaneReading.isSubshell(terminal(busy: false, argv: ["zsh"])))
    }

    /// `(while …; done)`: the copy of the shell has the argv of the shell.
    @Test
    func a_subshell_is_a_command_and_not_a_prompt() throws {
        let shell = Process()
        let input = Pipe()
        let output = Pipe()
        shell.executableURL = URL(fileURLWithPath: "/bin/bash")
        shell.standardInput = input
        shell.standardOutput = output
        try shell.run()
        defer { shell.terminate() }
        try input.fileHandleForWriting.write(contentsOf: Data("(while :; do sleep 1; done) & echo $!; wait\n".utf8))
        let printed = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        let copy = try #require(pid_t(printed.trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { kill(copy, SIGKILL) }

        // The line of a function is one word, as a command is.
        for line in ["(while :; do sleep 1; done)", "watch_log"] {
            var state = terminal(busy: true, argv: ["/bin/bash"], command: line)
            state.foregroundPid = Int64(copy)
            let reading = LayoutPaneReading.local(front: copy, state: state)

            #expect(reading?.command == line)
            #expect(reading?.unwritten == line)
            #expect(reading?.shell == nil)
        }
        // A shell that did exec is at its prompt on a terminal, and runs a
        // command with no terminal.
        var nested = terminal(busy: true, argv: ["/bin/bash"], command: "bash")
        nested.foregroundPid = Int64(shell.processIdentifier)
        #expect(LayoutPaneReading.local(front: shell.processIdentifier, state: nested)?.command == nil)
        nested.job?[0].onTerminal = false
        #expect(LayoutPaneReading.local(front: shell.processIdentifier, state: nested)?.unwritten != nil)
    }

    @Test
    func a_hosts_copy_of_a_shell_is_a_command_and_a_nested_shell_is_a_prompt() {
        func reading(_ line: String?, forked: Bool, job: Bool = true, reported: String? = nil) -> LayoutPaneReading? {
            .remote(terminal(busy: true, argv: ["-bash"], job: job, command: line, forked: forked), reported: reported)
        }
        // A host with no marks.
        #expect(reading(nil, forked: true, job: false)?.unwritten == "-bash")
        #expect(reading("(while :; do date; done)", forked: true)?.unwritten == "(while :; do date; done)")
        #expect(reading("watch_log", forked: true)?.command == "watch_log")
        #expect(reading("cd a && bash", forked: false) == LayoutPaneReading())
        #expect(reading("cd a && bash", forked: false, reported: "bash") == LayoutPaneReading())
        // With a process that does not read, the shell can have no terminal.
        #expect(reading("bash < setup.sh", forked: false, job: false)?.unwritten == "bash < setup.sh")
        var piped = terminal(busy: true, argv: ["bash"], command: "bash < setup.sh", forked: false)
        piped.job?[0].onTerminal = false
        #expect(LayoutPaneReading.remote(piped, reported: nil)?.unwritten == "bash < setup.sh")
    }

    /// A host of an older build does not say that a shell is a copy, so the
    /// typed line does.
    @Test
    func a_busy_shell_of_a_host_is_a_prompt_only_when_its_name_was_typed() {
        func reading(_ line: String?, job: Bool = true) -> LayoutPaneReading? {
            .remote(terminal(busy: true, argv: ["-bash"], job: job, command: line), reported: nil)
        }
        #expect(reading("bash") == LayoutPaneReading())
        #expect(reading("/usr/bin/zsh") == LayoutPaneReading())
        // A host with no marks.
        #expect(reading(nil) == LayoutPaneReading())
        #expect(reading("(while :; do date; done)")?.unwritten == "(while :; do date; done)")
        // A function, whose line is one word as a command is.
        #expect(reading("watch_log")?.unwritten == "watch_log")
        #expect(reading("watch_log")?.command == "watch_log")
        // A process of root in a piped loop leaves no job list.
        #expect(reading("while :; do sudo ps; done | tee log", job: false)?.unwritten?.hasPrefix("while :; do sudo ps;") == true)
    }

    @Test
    func a_message_names_the_typed_line_or_the_script() {
        let sh = ["sh", "a.sh", "x"]
        #expect(LayoutPaneReading.label(typed: "sh a.sh x && echo done", argv: sh) == "sh a.sh x && echo done")
        #expect(LayoutPaneReading.label(typed: nil, argv: ["/bin/sh", "a.sh"]) == "sh a.sh")
        // The line of the outer shell does not name the job of a shell in it.
        #expect(LayoutPaneReading.label(typed: "/bin/bash", argv: ["tail", "-f", "a.log"]) == "tail -f a.log")
        #expect(LayoutPaneReading.label(typed: nil, argv: ["tail"] + Array(repeating: "a.log", count: 20)).count == 40)
    }

    @Test
    func an_apply_compares_the_quoted_form_of_a_command_that_a_save_leaves_out() {
        let reading = LayoutPaneReading.remote(terminal(busy: true, argv: ["sh", "a.sh", "two words"]), reported: nil)
        #expect(reading?.command == "sh a.sh 'two words'")
        #expect(reading?.unwritten != nil)
    }

    @Test
    func a_message_never_has_the_value_of_a_variable() {
        let argv = ["curl", "-s", "-H", "Authorization: Bearer tok_Fake123", "tok_Fake123"]
        #expect(LayoutPaneReading.label(typed: nil, argv: argv) == "curl -s -H …")
        #expect(LayoutPaneReading.label(typed: nil, argv: ["curl tok_Fake123", "", ""]) == "curl …")
        #expect(LayoutPaneReading.label(typed: nil, argv: ["curl tok_Fake123", ""]) == "curl …")
        #expect(LayoutPaneReading.label(typed: nil, argv: ["node /srv/api tok_Fake123", "", "", ""]) == "node …")
        // The line of another program does not show the arguments either.
        #expect(LayoutPaneReading.label(typed: "api $TOKEN", argv: argv) == "curl -s -H …")
    }

    @Test
    func two_left_out_commands_have_a_count_and_a_list() {
        let state = TestModel.appState()
        let left = [LeftOutCommand(command: "tail -f a", tab: "one"), LeftOutCommand(command: "sh b.sh", tab: "two")]

        state.presentLeftOut([left[0]])
        #expect(state.activeToast?.action == nil)
        #expect(state.activeToast?.subtitle == "Not written: tail -f a in the tab “one”")

        state.presentLeftOut(left)
        #expect(state.activeToast?.title == "Layout saved without 2 commands")
        state.activeToast?.action?.run()
        #expect(state.pendingDialog?.message == "tail -f a in the tab “one”\nsh b.sh in the tab “two”")
    }

    // MARK: - Apply Layout (issue 1457)

    @Test
    func apply_keeps_a_never_shown_pane_that_runs_the_declared_command() async throws {
        let f = try fixture()
        try f.writeFileWithRun()
        let session = f.session
        let pane = try #require(f.state.panes(inProject: f.project.id).first?.id)
        f.state.sessionClient.listSessions = { [SessionInfo(name: session, shellPID: 4242)] }
        f.state.readLocalShell = { _, _ in LayoutPaneReading(command: "sleep 888", folder: f.project.path) }

        #expect(await f.state.applyLayout(project: f.project) == nil)

        #expect(f.state.pendingDialog == nil)
        #expect(f.state.panes(inProject: f.project.id).map(\.id) == [pane])
    }

    @Test(arguments: [true, false])
    func apply_does_not_take_a_busy_or_unread_pane_as_idle(serverAnswers: Bool) async throws {
        let f = try fixture()
        try f.writeFileWithRun(tab: "{}")
        let session = f.session
        f.state.sessionClient.listSessions = { serverAnswers ? [SessionInfo(name: session, shellPID: 4242)] : nil }
        f.state.readLocalShell = { _, _ in LayoutPaneReading(command: "sleep 888", folder: f.project.path) }

        #expect(await f.state.applyLayout(project: f.project) == nil)

        #expect(f.state.isLayoutApplyPending)
    }

    @Test
    func apply_takes_a_pane_with_no_session_as_idle() async throws {
        let f = try fixture()
        try f.writeFileWithRun(tab: "{}")
        let pane = try #require(f.state.panes(inProject: f.project.id).first?.id)
        f.state.sessionClient.listSessions = { [] }

        #expect(await f.state.applyLayout(project: f.project) == nil)

        #expect(f.state.pendingDialog == nil)
        #expect(f.state.panes(inProject: f.project.id).map(\.id) == [pane])
    }

    @Test
    func apply_keeps_a_never_shown_remote_pane_that_runs_the_declared_command() async throws {
        let f = try fixture(path: "devbox:~/dev/api")
        try f.writeFileWithRun()
        let state = terminal(busy: true, argv: ["sleep", "888"])
        f.state.sessionClient.inspectSession = { _ in state }

        #expect(await f.state.applyLayout(project: f.project) == nil)

        #expect(f.state.pendingDialog == nil)
    }

    @Test
    func apply_with_no_connection_asks_before_it_replaces_a_remote_pane() async throws {
        let f = try fixture(path: "devbox:~/dev/api")
        try f.writeFileWithRun(tab: "{}")
        f.state.sessionClient.inspectSession = { _ in nil }

        #expect(await f.state.applyLayout(project: f.project) == nil)

        #expect(f.state.isLayoutApplyPending)
    }

    @Test
    func a_project_behind_a_symlink_matches_the_folder_the_kernel_gives() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-tests-link-\(UUID().uuidString)", isDirectory: true)
        let real = base.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: real.appendingPathComponent("logs"), withIntermediateDirectories: true)
        let link = base.appendingPathComponent("link").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real.path)
        let f = try fixture(path: link)
        try f.writeFileWithRun(tab: "{ cwd: ./logs, run: sleep 888 }")
        let session = f.session
        f.state.sessionClient.listSessions = { [SessionInfo(name: session, shellPID: 4242)] }
        f.state.readLocalShell = { _, _ in LayoutPaneReading(command: "sleep 888", folder: real.path + "/logs") }

        #expect(await f.state.applyLayout(project: f.project) == nil)
        #expect(f.state.pendingDialog == nil)

        #expect(await f.state.saveLayout(project: f.project) == nil)
        #expect(try f.saved().cwd == "./logs")
    }

    @Test
    func apply_takes_a_plain_host_pane_that_no_window_showed_as_idle() async throws {
        let f = try fixture(path: "devbox:~/dev/api")
        try f.writeFileWithRun(tab: "{}")
        f.state.isPlainHost = { _ in true }
        f.state.sessionClient.inspectSession = { _ in nil }

        #expect(await f.state.applyLayout(project: f.project) == nil)

        #expect(f.state.pendingDialog == nil)
    }

    @Test
    func a_second_apply_while_the_first_reads_asks_nothing_more() async throws {
        let f = try fixture()
        try f.writeFileWithRun(tab: "{ split: { direction: horizontal, first: {}, second: {} } }")
        f.state.sessionClient.listSessions = {
            try? await Task.sleep(for: .milliseconds(50))
            return []
        }

        async let first = f.state.applyLayout(project: f.project)
        async let second = f.state.applyLayout(project: f.project)
        #expect(await first == nil)
        #expect(await second == nil)

        #expect(f.state.pendingDialog == nil)
        #expect(f.state.panes(inProject: f.project.id).count == 2)
    }

    @Test
    func apply_asks_before_it_closes_a_command_that_does_not_show() async throws {
        let f = try fixture()
        try f.writeFileWithRun(tab: "{}")
        let session = f.session
        f.state.sessionClient.listSessions = { [SessionInfo(name: session, shellPID: 4242)] }
        f.state.readLocalShell = { _, _ in LayoutPaneReading(hidden: "sudo") }

        #expect(await f.state.applyLayout(project: f.project) == nil)

        #expect(f.state.isLayoutApplyPending)
    }

    @Test
    func the_question_names_the_project_and_what_it_could_not_read() async throws {
        let f = try fixture(path: "devbox:~/dev/api")
        try f.writeFileWithRun(tab: "{}")
        f.state.sessionClient.inspectSession = { _ in nil }

        #expect(await f.state.applyLayout(project: f.project) == nil)

        #expect(f.state.layoutApplyUnread == .host("devbox"))
        #expect(f.state.pendingDialog?.title == "Apply layout to proj?")
        #expect(f.state.pendingDialog?.message.hasSuffix("Macterm cannot read what runs on devbox.") == true)
    }

    @Test
    func a_second_cli_apply_fails_while_the_first_reads() async throws {
        let f = try fixture()
        try f.writeFileWithRun(tab: "{}")
        f.state.sessionClient.listSessions = {
            try? await Task.sleep(for: .milliseconds(200))
            return []
        }
        let actions = AppActions(appState: f.state, projectStore: TestModel.projectStore(f.state))
        let first = Task { try await actions.layoutApply(.init(project: "proj")) }
        while !f.state.isApplyingLayout(f.project.id) {
            try await Task.sleep(for: .milliseconds(5))
        }

        var refused: AppActions.Failure?
        do {
            try await actions.layoutApply(.init(project: "proj"))
        } catch let failure as AppActions.Failure {
            refused = failure
        }

        #expect(refused?.code == "busy")
        try await first.value
    }

    @Test
    func the_cli_says_why_it_refuses_an_apply() async throws {
        let f = try fixture(path: "devbox:~/dev/api")
        try f.writeFileWithRun(tab: "{}")
        f.state.sessionClient.inspectSession = { _ in nil }
        let actions = AppActions(appState: f.state, projectStore: TestModel.projectStore(f.state))

        var refused: AppActions.Failure?
        do {
            try await actions.layoutApply(.init(project: "proj"))
        } catch let failure as AppActions.Failure {
            refused = failure
        }

        #expect(refused?.message.hasSuffix("Macterm cannot read what runs on devbox.") == true)
    }
}
