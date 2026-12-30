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

        /// A layout file of the project with one `run:` line.
        func writeFileWithRun() throws {
            try FileManager.default.createDirectory(at: files.directoryURL, withIntermediateDirectories: true)
            try "name: proj\npath: \(project.path)\ntabs:\n  - { run: sleep 888 }\n"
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

    private func terminal(busy: Bool?, argv: [String]? = nil) -> MactermProtocol.TerminalState {
        MactermProtocol.TerminalState(
            cols: 80,
            rows: 24,
            scrollbackTotal: 24,
            scrollbackOffset: 0,
            scrollbackLen: 24,
            altScreen: false,
            foregroundArgv: argv?.map { ProtocolBin(Data($0.utf8)) },
            busy: busy
        )
    }

    // MARK: - Local

    @Test
    func a_pane_that_no_window_showed_saves_what_its_session_runs() async throws {
        let f = try fixture()
        let session = f.session
        f.state.sessionClient.listSessions = { [SessionInfo(name: session, shellPID: 4242)] }
        f.state.readLocalShell = { shell in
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
    func a_hosts_answer_gives_the_command_in_front() {
        let shell = terminal(busy: false, argv: ["-zsh"])
        #expect(LayoutPaneReading.remote(shell, reported: nil) == LayoutPaneReading())
        #expect(LayoutPaneReading.remote(terminal(busy: true, argv: ["zsh"]), reported: nil) == LayoutPaneReading())
        #expect(
            LayoutPaneReading.remote(terminal(busy: true, argv: ["sh", "deploy.sh"]), reported: nil)
                == LayoutPaneReading(command: "sh deploy.sh")
        )
        // The link's command line is not cut, so it wins.
        #expect(
            LayoutPaneReading.remote(terminal(busy: true, argv: ["npm"]), reported: "npm run dev")
                == LayoutPaneReading(command: "npm run dev")
        )
        #expect(LayoutPaneReading.remote(terminal(busy: nil), reported: nil) == nil)
        #expect(LayoutPaneReading.remote(terminal(busy: true), reported: nil) == nil)
    }
}
