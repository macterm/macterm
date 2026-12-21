import Foundation
@testable import Macterm
import Observation
import Testing

@MainActor
struct AppStateSessionRestartTests {
    private func makeState() -> AppState {
        TestModel.appState()
    }

    /// A foreground report of the pane's session, as its link gives it.
    private func report(_ pane: Pane, _ comm: String, idle: Bool) {
        pane.applyForeground(SessionForeground(comm: comm, isIdle: idle, isShell: idle, command: comm))
    }

    private func command(_ state: AppState) -> (@MainActor () -> Void)? {
        AppCommand.restartSession.action(in: AppCommandContext(appState: state, projectStore: TestModel.projectStore(state)))
    }

    @Test
    func the_badge_shows_only_for_a_tab_with_an_older_session() throws {
        let state = makeState()
        let project = TestModel.project(state, name: "p")
        let tab = try #require(state.liveTabs[project.id]?.activeTab)
        #expect(!state.tabRunsOlderSession(tab))
        state.outdatedSessions = ["another-session"]
        #expect(!state.tabRunsOlderSession(tab))
        state.outdatedSessions = try [#require(tab.splitRoot.allPanes().first).session]
        #expect(state.tabRunsOlderSession(tab))
    }

    @Test
    func the_command_is_available_only_with_an_older_session_in_the_active_tab() throws {
        let state = makeState()
        let project = TestModel.project(state, name: "p")
        #expect(command(state) == nil)
        let pane = try #require(state.liveTabs[project.id]?.activeTab?.splitRoot.allPanes().first)
        state.outdatedSessions = [pane.session]
        #expect(command(state) != nil)
    }

    @Test
    func a_restart_replaces_only_the_older_panes() throws {
        let state = makeState()
        let project = TestModel.project(state, name: "p")
        state.splitPane(direction: .horizontal, projectID: project.id, projects: [project])
        let tab = try #require(state.liveTabs[project.id]?.activeTab)
        let panes = tab.splitRoot.allPanes()
        #expect(panes.count == 2)
        let old = panes[0], kept = panes[1]
        report(old, "zsh", idle: true)
        state.writer.paneFocus(old.id)
        state.outdatedSessions = [old.session]

        state.requestRestartSessions(tabID: tab.id, projectID: project.id)

        let after = tab.splitRoot.allPanes()
        #expect(after.count == 2)
        #expect(after.contains { $0.id == kept.id })
        #expect(!after.contains { $0.id == old.id })
        #expect(!after.contains { $0.sessionName == old.sessionName })
        #expect(tab.focusedPaneID != old.id)
        #expect(tab.focusedPaneID.map { id in after.contains { $0.id == id } } == true)
        #expect(state.outdatedSessions.isEmpty)
        // The old pane left the model: the server ends its session.
        #expect(state.model.pane(old.id) == nil)
        #expect(state.pendingDialog == nil)
    }

    /// A restart asks whatever `confirm-close-surface` says: with `false`
    /// (Macterm's default), a close calls every pane idle, but a click on
    /// the Outdated pill must not end a build with no question (issue 1061).
    @Test
    func a_busy_pane_asks_before_the_restart_also_when_a_close_would_not() throws {
        let state = makeState()
        state.confirmCloseSurface = { .false }
        state.paneNeedsConfirmClose = { _ in false }
        let project = TestModel.project(state, name: "p")
        let tab = try #require(state.liveTabs[project.id]?.activeTab)
        let old = try #require(tab.splitRoot.allPanes().first)
        report(old, "make", idle: false)
        state.outdatedSessions = [old.session]

        state.requestRestartSessions(tabID: tab.id, projectID: project.id)

        #expect(state.pendingDialog?.kind == .restartSessions(tabID: tab.id, projectID: project.id, paneID: nil))
        #expect(tab.splitRoot.allPanes().first?.id == old.id)

        state.confirmPendingDialog()
        #expect(tab.splitRoot.allPanes().first?.id != old.id)
    }

    @Test
    func a_running_command_asks_before_the_restart() throws {
        let state = makeState()
        let project = TestModel.project(state, name: "p")
        let tab = try #require(state.liveTabs[project.id]?.activeTab)
        let old = try #require(tab.splitRoot.allPanes().first)
        report(old, "zsh", idle: true)
        old.receiveLinkEvent(.status(MactermProtocol.Status(state: .running)))
        #expect(old.executionState == .running)
        state.outdatedSessions = [old.session]

        state.requestRestartSessions(tabID: tab.id, projectID: project.id)

        #expect(state.pendingDialog?.kind == .restartSessions(tabID: tab.id, projectID: project.id, paneID: nil))
    }

    /// Never silently kill an unknown foreground: a pane with no report asks.
    @Test
    func a_pane_with_no_report_asks_before_the_restart() throws {
        let state = makeState()
        let project = TestModel.project(state, name: "p")
        let tab = try #require(state.liveTabs[project.id]?.activeTab)
        let old = try #require(tab.splitRoot.allPanes().first)
        #expect(old.foregroundSample == nil)
        state.outdatedSessions = [old.session]

        state.requestRestartSession(of: old)

        #expect(state.pendingDialog?.kind == .restartSessions(tabID: tab.id, projectID: project.id, paneID: old.id))
        #expect(tab.splitRoot.allPanes().first?.id == old.id)
    }

    @Test
    func a_pane_shows_the_badge_only_while_its_session_is_older() throws {
        let state = makeState()
        let project = TestModel.project(state, name: "p")
        let tab = try #require(state.liveTabs[project.id]?.activeTab)
        let pane = try #require(tab.splitRoot.allPanes().first)
        #expect(!state.showsOutdatedSessionBadge(pane))
        state.outdatedSessions = [pane.session]
        #expect(state.showsOutdatedSessionBadge(pane))
        state.outdatedSessions = []
        #expect(!state.showsOutdatedSessionBadge(pane))
    }

    /// One rule over the panes of every project of the model: a pane of the
    /// quick terminal and a pane of a desktop widget show the Outdated pill
    /// as a pane of a project tab does.
    @Test
    func a_quick_terminal_pane_and_a_widget_pane_of_an_older_build_show_the_badge() throws {
        let state = makeState()
        let quickTab = try #require(state.quickTerminal.ensureTab())
        let quickPane = try #require(quickTab.splitRoot.allPanes().first)
        let widget = state.createDesktopWidget()
        let widgetPane = try #require(widget.tab?.splitRoot.allPanes().first)
        #expect(!state.showsOutdatedSessionBadge(quickPane))
        #expect(!state.showsOutdatedSessionBadge(widgetPane))

        state.outdatedSessions = [quickPane.session, widgetPane.session]

        #expect(state.showsOutdatedSessionBadge(quickPane))
        #expect(state.showsOutdatedSessionBadge(widgetPane))
    }

    @Test
    func the_badge_click_restarts_only_that_pane() throws {
        let state = makeState()
        let project = TestModel.project(state, name: "p")
        state.splitPane(direction: .horizontal, projectID: project.id, projects: [project])
        let tab = try #require(state.liveTabs[project.id]?.activeTab)
        let panes = tab.splitRoot.allPanes()
        report(panes[0], "zsh", idle: true)
        state.outdatedSessions = Set(panes.map(\.session))

        state.requestRestartSession(of: panes[0])

        let after = tab.splitRoot.allPanes()
        #expect(!after.contains { $0.id == panes[0].id })
        #expect(after.contains { $0.id == panes[1].id })
        #expect(state.model.pane(panes[0].id) == nil)
        #expect(state.outdatedSessions == [panes[1].sessionName])
    }

    // MARK: - A kept v1 session

    /// A state with a kept set of its own, and a client that records each
    /// v1 session that it ends.
    private func makeV1State() -> (AppState, LockedBox<[[String]]>) {
        let state = makeState()
        state.keptV1Sessions = KeptV1Sessions()
        let ended = LockedBox<[[String]]>([])
        var client = SessionClient.noop
        client.endV1Sessions = { names in
            ended.mutate { $0.append(names) }
            return true
        }
        state.sessionClient = client
        return (state, ended)
    }

    @Test
    func a_pane_of_a_kept_v1_session_shows_the_badge_and_the_folder_help() throws {
        let (state, _) = makeV1State()
        let project = TestModel.project(state, name: "p")
        let tab = try #require(state.liveTabs[project.id]?.activeTab)
        let pane = try #require(tab.splitRoot.allPanes().first)
        #expect(!state.showsOutdatedSessionBadge(pane))
        #expect(command(state) == nil)

        state.keptV1Sessions.keep([pane.session])

        #expect(state.showsOutdatedSessionBadge(pane))
        #expect(state.runsKeptV1Session(pane))
        #expect(state.outdatedSessionHelp(pane).contains("protected folders"))
        #expect(state.tabRunsOlderSession(tab))
        #expect(command(state) != nil)
        // A v2 session of an older server is not a v1 session.
        state.keptV1Sessions.remove(pane.session)
        state.outdatedSessions = [pane.session]
        #expect(state.showsOutdatedSessionBadge(pane))
        #expect(!state.runsKeptV1Session(pane))
        #expect(!state.outdatedSessionHelp(pane).contains("protected folders"))
    }

    /// The server does not know a v1 session, so its end after the replace
    /// is the app's. Only the v1 session ends: a v2 session of an older
    /// server is the server's.
    @Test
    func a_restart_of_a_kept_v1_pane_ends_the_v1_session_after_the_replace() async throws {
        let (state, ended) = makeV1State()
        let project = TestModel.project(state, name: "p")
        state.splitPane(direction: .horizontal, projectID: project.id, projects: [project])
        let tab = try #require(state.liveTabs[project.id]?.activeTab)
        let panes = tab.splitRoot.allPanes()
        let v1 = panes[0], older = panes[1]
        report(v1, "zsh", idle: true)
        report(older, "zsh", idle: true)
        state.keptV1Sessions.keep([v1.session])
        state.outdatedSessions = [older.session]

        state.requestRestartSessions(tabID: tab.id, projectID: project.id)

        let after = tab.splitRoot.allPanes()
        #expect(after.count == 2)
        #expect(!after.contains { $0.id == v1.id || $0.id == older.id })
        #expect(state.keptV1Sessions.names.isEmpty)
        #expect(!after.contains(where: state.showsOutdatedSessionBadge))
        let deadline = Date().addingTimeInterval(5)
        while ended.value.isEmpty, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(ended.value == [[v1.session]])
    }

    @Test
    func a_kept_v1_pane_that_runs_a_program_asks_before_the_restart() throws {
        let (state, ended) = makeV1State()
        state.paneNeedsConfirmClose = { _ in false }
        let project = TestModel.project(state, name: "p")
        let tab = try #require(state.liveTabs[project.id]?.activeTab)
        let pane = try #require(tab.splitRoot.allPanes().first)
        // The report of the v1 shell's foreground (`ProcessInspector.foreground(ofShell:)`).
        report(pane, "cargo", idle: false)
        state.keptV1Sessions.keep([pane.session])

        state.requestRestartSession(of: pane)

        #expect(state.pendingDialog != nil)
        #expect(tab.splitRoot.allPanes().first?.id == pane.id)
        #expect(state.keptV1Sessions.names == [pane.session])
        #expect(ended.value.isEmpty)
    }

    /// The pill goes when the link finds that the v1 session is gone: a view
    /// that reads the kept set redraws.
    @Test
    func a_view_that_reads_the_kept_set_redraws_when_a_session_goes() throws {
        let (state, _) = makeV1State()
        let project = TestModel.project(state, name: "p")
        let pane = try #require(state.liveTabs[project.id]?.activeTab?.splitRoot.allPanes().first)
        state.keptV1Sessions.keep([pane.session])
        let changed = LockedBox(false)
        withObservationTracking {
            _ = state.showsOutdatedSessionBadge(pane)
        } onChange: {
            changed.mutate { $0 = true }
        }
        state.keptV1Sessions.remove(pane.session)
        #expect(changed.value)
        #expect(!state.showsOutdatedSessionBadge(pane))
    }

    /// A kept pane has a program in front. The new shell opens in the folder
    /// of the v1 shell, not in the folder of that program.
    @Test
    func a_restart_of_a_kept_v1_pane_opens_in_the_folder_of_the_v1_shell() throws {
        let (state, _) = makeV1State()
        let project = TestModel.project(state, name: "p")
        let pane = try #require(state.liveTabs[project.id]?.activeTab?.splitRoot.allPanes().first)
        // This test process stands in for the v1 shell.
        pane.receiveSessionState(MactermProtocol.State(
            pid: 0, shellPid: Int64(getpid()), pty: ProtocolBin(Data()), cols: 0, rows: 0
        ))
        let folder = try #require(ProcessInspector.workingDirectory(pid: getpid()))
        #expect(state.restartFolder(of: pane) == pane.liveLocalWorkingDirectory() ?? pane.projectPath)

        state.keptV1Sessions.keep([pane.session])

        #expect(state.restartFolder(of: pane) == folder)
    }

    /// A Markdown pane has no session: it is never outdated.
    @Test
    func a_pane_with_no_session_is_not_outdated() {
        let state = makeState()
        let pane = Pane(projectPath: "/tmp", projectID: UUID(), markdown: "/tmp/README.md")
        #expect(!state.runsOutdatedSession(pane))
        #expect(!state.runsKeptV1Session(pane))
    }
}
