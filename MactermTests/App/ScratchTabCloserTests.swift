import Foundation
@testable import Macterm
import Testing

/// The close of unused scratch tabs over a test server, with a fake clock.
@MainActor
struct ScratchTabCloserTests {
    private let hour: TimeInterval = 3600

    /// The clock and the setting of one test.
    @MainActor
    private final class Fake {
        // Later than the real clock, so that each report is settled.
        var now = Date().addingTimeInterval(60)
        var lifetime: TimeInterval?
        var warmed: [UUID] = []
    }

    private func makeState(
        _ fake: Fake,
        sessions: [SessionInfo]? = [],
        store: GUIStateStore? = nil,
        relaunching old: AppState? = nil
    ) -> AppState {
        let state = if let old, let store {
            TestModel.relaunch(old, guiStateStore: store)
        } else {
            TestModel.appState(guiStateStore: store)
        }
        state.sessionClient = .noop
        state.sessionClient.listSessions = { sessions }
        state.incubatePane = { fake.warmed.append($0.id) }
        state.paneNeedsConfirmClose = { _ in false }
        state.confirmCloseSurface = { .true }
        state.scratchTabCloser.now = { fake.now }
        state.scratchTabCloser.lifetime = { fake.lifetime }
        return state
    }

    /// A state with a window on a project, and scratch tabs that no window
    /// shows, each with an idle shell.
    private func seed(_ state: AppState, tabs count: Int = 1) throws -> [UUID] {
        let project = TestModel.project(state)
        let tabs = try (0 ..< count).map { _ in try #require(state.createScratchTab(focus: false)) }
        for tab in tabs {
            try report("zsh", idle: true, in: tab, state)
        }
        open(state, on: project.id)
        return tabs
    }

    /// The launch restore, with one key window on `project`.
    private func open(_ state: AppState, on project: UUID?) {
        state.restoreSelection(projects: [])
        let window = WindowState()
        state.registerWindow(window)
        state.noteKeyWindow(window)
        state.restoreWindows(adopting: window)
        state.activeProjectID = project
    }

    private func report(_ comm: String, idle: Bool, in tab: UUID, _ state: AppState) throws {
        let pane = try #require(state.model.tab(tab)?.splitRoot.allPanes().first)
        pane.applyForeground(SessionForeground(comm: comm, isIdle: idle, isShell: idle, command: comm))
    }

    private func pass(_ time: TimeInterval, _ fake: Fake, _ state: AppState) {
        fake.now += time
        state.scratchTabCloser.evaluate()
    }

    private func tabs(_ state: AppState) -> [UUID] {
        state.scratchProjectID.map { state.model.tabs(of: $0).map(\.id) } ?? []
    }

    private func wait(for condition: () -> Bool) async {
        for _ in 0 ..< 200 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: - The setting

    @Test
    func off_closes_nothing_and_keeps_no_record() throws {
        let fake = Fake()
        let state = makeState(fake)
        let ids = try seed(state)
        pass(1000 * hour, fake, state)
        #expect(tabs(state) == ids)
        #expect(state.scratchTabCloser.saved == nil)
    }

    @Test
    func turning_it_on_closes_nothing_at_once() throws {
        let fake = Fake()
        let state = makeState(fake)
        let ids = try seed(state)
        pass(1000 * hour, fake, state)
        fake.lifetime = 3 * hour
        pass(0, fake, state)
        #expect(tabs(state) == ids)
        pass(3 * hour - 1, fake, state)
        #expect(tabs(state) == ids)
        pass(1, fake, state)
        #expect(tabs(state).isEmpty)
    }

    @Test
    func off_and_on_again_starts_the_time_again() throws {
        let fake = Fake()
        fake.lifetime = 3 * hour
        let state = makeState(fake)
        let ids = try seed(state)
        pass(2 * hour, fake, state)
        fake.lifetime = nil
        pass(0, fake, state)
        fake.lifetime = 3 * hour
        pass(2 * hour, fake, state)
        pass(2 * hour, fake, state)
        #expect(tabs(state) == ids)
        pass(hour, fake, state)
        #expect(tabs(state).isEmpty)
    }

    @Test
    func a_shorter_time_applies_to_the_time_that_passed() throws {
        let fake = Fake()
        fake.lifetime = 24 * hour
        let state = makeState(fake)
        let ids = try seed(state)
        pass(5 * hour, fake, state)
        #expect(tabs(state) == ids)
        fake.lifetime = 6 * hour
        pass(0, fake, state)
        #expect(tabs(state) == ids)
        fake.lifetime = 3 * hour
        pass(0, fake, state)
        #expect(tabs(state).isEmpty)
    }

    /// The observation, not a call of the test, sees the change.
    @Test
    func a_change_of_the_tabs_starts_an_evaluation() async throws {
        let fake = Fake()
        fake.lifetime = 3 * hour
        let state = makeState(fake)
        _ = try seed(state)
        fake.now += 4 * hour
        let new = try #require(state.createScratchTab(focus: false))
        await wait { tabs(state) == [new] }
        #expect(tabs(state) == [new])
    }

    /// The same for the report of a pane.
    @Test
    func the_end_of_a_program_starts_an_evaluation() async throws {
        let fake = Fake()
        fake.lifetime = 3 * hour
        let state = makeState(fake)
        let ids = try seed(state)
        try report("vim", idle: false, in: ids[0], state)
        await wait { state.scratchTabCloser.use.unusedSince.isEmpty }
        #expect(state.scratchTabCloser.use.unusedSince.isEmpty)
        fake.now += hour
        try report("zsh", idle: true, in: ids[0], state)
        await wait { state.scratchTabCloser.use.unusedSince[ids[0]] == fake.now }
        #expect(state.scratchTabCloser.use.unusedSince[ids[0]] == fake.now)
    }

    // MARK: - Use

    @Test
    func a_new_title_and_a_split_start_the_time_again() throws {
        let fake = Fake()
        fake.lifetime = 24 * hour
        let state = makeState(fake)
        let ids = try seed(state)
        let scratch = try #require(state.scratchProjectID)
        pass(hour, fake, state)
        #expect(state.scratchTabCloser.use.unusedSince[ids[0]] == fake.now - hour)
        state.writer.tabSet(ids[0], title: "logs")
        pass(0, fake, state)
        #expect(state.scratchTabCloser.use.unusedSince[ids[0]] == fake.now)

        pass(hour, fake, state)
        let pane = try #require(state.model.tab(ids[0])?.focusedPaneID)
        state.splitPane(pane, direction: .horizontal, projectID: scratch)
        pass(0, fake, state)
        #expect(state.scratchTabCloser.use.unusedSince[ids[0]] == fake.now)
    }

    @Test
    func a_shown_tab_stays_and_starts_its_time_when_it_hides() throws {
        let fake = Fake()
        fake.lifetime = 3 * hour
        let state = makeState(fake)
        let ids = try seed(state)
        let project = try #require(state.activeProjectID)
        state.selectScratchTab(ids[0])
        pass(100 * hour, fake, state)
        #expect(tabs(state) == ids)

        state.activeProjectID = project
        pass(0, fake, state)
        pass(2 * hour, fake, state)
        #expect(tabs(state) == ids)
        pass(hour, fake, state)
        #expect(tabs(state).isEmpty)
    }

    @Test
    func a_running_program_stays_with_no_dialog_and_its_end_starts_the_time() throws {
        let fake = Fake()
        fake.lifetime = 3 * hour
        let state = makeState(fake)
        let ids = try seed(state)
        try report("vim", idle: false, in: ids[0], state)
        pass(100 * hour, fake, state)
        #expect(tabs(state) == ids)
        #expect(state.pendingDialog == nil)

        try report("zsh", idle: true, in: ids[0], state)
        pass(0, fake, state)
        pass(2 * hour, fake, state)
        #expect(tabs(state) == ids)
        pass(hour, fake, state)
        #expect(tabs(state).isEmpty)
    }

    /// nushell runs `sleep 30sec` in its own process: only the run state
    /// says that it runs.
    @Test
    func a_run_of_the_shell_itself_holds_the_tab() throws {
        let fake = Fake()
        fake.lifetime = 3 * hour
        let state = makeState(fake)
        let ids = try seed(state)
        let pane = try #require(state.model.tab(ids[0])?.splitRoot.allPanes().first)
        pane.receiveSessionStatus(MactermProtocol.Status(state: .running))
        pass(100 * hour, fake, state)
        #expect(tabs(state) == ids)
    }

    /// `false` turns the question of a close off. It must not make a running
    /// program look idle here.
    @Test(arguments: [ConfirmCloseSurface.false, .always, .true])
    func the_confirm_close_key_never_lets_a_running_program_go(_ key: ConfirmCloseSurface) throws {
        let fake = Fake()
        fake.lifetime = 3 * hour
        let state = makeState(fake)
        state.confirmCloseSurface = { key }
        let ids = try seed(state, tabs: 2)
        try report("vim", idle: false, in: ids[0], state)
        pass(0, fake, state)
        pass(4 * hour, fake, state)
        #expect(tabs(state) == [ids[0]])
    }

    @Test
    func a_tab_with_only_a_Markdown_file_closes_and_a_running_program_beside_one_stays() throws {
        let fake = Fake()
        fake.lifetime = hour
        let state = makeState(fake)
        let ids = try seed(state, tabs: 2)
        let panes = try ids.map { try #require(state.model.tab($0)?.splitRoot.allPanes().first) }
        let alone = Pane(projectPath: "/tmp", projectID: panes[0].projectID, markdown: "/tmp/README.md")
        #expect(state.writer.paneReplace(panes[0].id, with: alone))
        let beside = Pane(projectPath: "/tmp", projectID: panes[1].projectID, markdown: "/tmp/README.md")
        _ = try #require(state.writer.paneSplit(tab: ids[1], target: panes[1].id, new: beside, direction: .horizontal))
        try report("btop", idle: false, in: ids[1], state)
        state.scratchTabCloser.evaluate()

        pass(hour + 1, fake, state)
        #expect(tabs(state) == [ids[1]])
        #expect(Set(fake.warmed).isDisjoint(with: [alone.id, beside.id]))
    }

    @Test
    func a_tab_that_the_close_question_would_hold_starts_its_time_again() throws {
        let fake = Fake()
        fake.lifetime = 3 * hour
        let state = makeState(fake)
        let ids = try seed(state)
        state.paneNeedsConfirmClose = { _ in true }
        pass(3 * hour, fake, state)
        #expect(tabs(state) == ids)
        #expect(state.pendingDialog == nil)
        state.paneNeedsConfirmClose = { _ in false }
        pass(2 * hour, fake, state)
        #expect(tabs(state) == ids)
        pass(hour, fake, state)
        #expect(tabs(state).isEmpty)
    }

    @Test
    func text_from_the_cli_starts_the_time_again() async throws {
        let fake = Fake()
        fake.lifetime = 3 * hour
        let state = makeState(fake)
        let ids = try seed(state, tabs: 2)
        pass(2 * hour, fake, state)
        let actions = AppActions(appState: state, projectStore: TestModel.projectStore(state))
        let session = try #require(state.model.tab(ids[0])?.splitRoot.allPanes().first?.sessionName)
        _ = await actions.respond(to: MactermProtocol.Request(id: 1, method: MactermProtocol.PaneSurface.self, args: .init(id: session)))
        pass(2 * hour, fake, state)
        #expect(tabs(state) == [ids[0]])
    }

    @Test
    func a_new_idle_report_waits_for_the_settle_time() throws {
        let fake = Fake()
        fake.lifetime = 3 * hour
        let state = makeState(fake)
        let ids = try seed(state)
        let sampled = try #require(state.model.tab(ids[0])?.splitRoot.allPanes().first?.foregroundSample?.sampledAt)
        state.scratchTabCloser.restore([ids[0].uuidString: sampled - 5 * hour])
        fake.now = sampled + 1
        state.scratchTabCloser.evaluate()
        #expect(tabs(state) == ids)
        pass(ScratchTabCloser.settleTime, fake, state)
        #expect(tabs(state).isEmpty)
    }

    // MARK: - Other projects

    @Test
    func a_tab_moved_out_is_safe_and_a_tab_moved_in_starts_its_time() throws {
        let fake = Fake()
        fake.lifetime = 3 * hour
        let state = makeState(fake)
        let ids = try seed(state)
        let scratch = try #require(state.scratchProjectID)
        let project = try #require(state.model.treeProjects.first)
        let own = try #require(state.model.tabs(of: project.id).first?.id)
        try report("zsh", idle: true, in: own, state)
        let other = try #require(state.createTab(projectID: project.id, projects: [], focus: false))
        try report("zsh", idle: true, in: other, state)
        pass(2 * hour, fake, state)
        #expect(state.writer.tabMove(ids[0], to: project.id, index: nil))
        #expect(state.writer.tabMove(own, to: scratch, index: nil))
        pass(0, fake, state)
        pass(2 * hour, fake, state)
        #expect(tabs(state) == [own])
        pass(hour, fake, state)
        #expect(tabs(state).isEmpty)
        #expect(Set(state.model.tabs(of: project.id).map(\.id)) == [ids[0], other])
    }

    // MARK: - Launch

    private func guiStore() -> GUIStateStore {
        GUIStateStore(fileURL: TestModel.folder("gui").appending(path: "gui-state.json"))
    }

    /// A first run with an unused scratch tab, saved, and the next launch
    /// after `away`.
    private func relaunch(
        away: TimeInterval,
        _ fake: Fake,
        sessions: (String) -> [SessionInfo]?
    ) throws -> (state: AppState, tab: UUID, pane: UUID) {
        let store = guiStore()
        fake.lifetime = 3 * hour
        let first = makeState(fake, store: store)
        let tab = try seed(first)[0]
        pass(0, fake, first)
        first.persistState()
        let pane = try #require(first.model.tab(tab)?.splitRoot.allPanes().first)
        fake.now += away
        // The first run started the shell of the new tab.
        fake.warmed = []
        let second = makeState(fake, sessions: sessions(pane.session), store: store, relaunching: first)
        open(second, on: second.model.treeProjects.first?.id)
        return (second, tab, pane.id)
    }

    @Test
    func at_launch_the_time_of_the_quit_counts_and_a_tab_with_no_session_closes() async throws {
        let fake = Fake()
        let (state, _, _) = try relaunch(away: 4 * hour, fake) { _ in [] }
        await wait { tabs(state).isEmpty }
        #expect(tabs(state).isEmpty)
        #expect(fake.warmed.isEmpty)
    }

    @Test
    func at_launch_a_tab_before_its_time_stays() throws {
        let fake = Fake()
        let (state, tab, _) = try relaunch(away: 2 * hour, fake) { _ in [] }
        #expect(tabs(state) == [tab])
        #expect(state.scratchTabCloser.use.unusedSince[tab] == fake.now - 2 * hour)
    }

    @Test
    func at_launch_a_live_session_must_report_before_its_tab_closes() async throws {
        let fake = Fake()
        let (state, tab, pane) = try relaunch(away: 4 * hour, fake) { [SessionInfo(name: $0)] }
        await wait { fake.warmed == [pane] }
        #expect(fake.warmed == [pane])
        #expect(tabs(state) == [tab])

        try report("make", idle: false, in: tab, state)
        pass(0, fake, state)
        #expect(tabs(state) == [tab])
        #expect(state.scratchTabCloser.use.unusedSince.isEmpty)

        try report("zsh", idle: true, in: tab, state)
        pass(0, fake, state)
        pass(3 * hour, fake, state)
        #expect(tabs(state).isEmpty)
    }

    /// A connection can ask for a login, so nothing connects for a close.
    @Test
    func a_remote_tab_with_no_report_stays_and_connects_to_nothing() async throws {
        let fake = Fake()
        fake.lifetime = 3 * hour
        let state = makeState(fake)
        let ids = try seed(state)
        let scratch = try #require(state.scratchProjectID)
        let remote = TestModel.project(state, name: "box", path: "devbox:~/repo", select: false)
        let tab = try #require(state.model.tabs(of: remote.id).first?.id)
        #expect(state.writer.tabMove(tab, to: scratch, index: nil))
        pass(0, fake, state)
        fake.warmed = []
        pass(4 * hour, fake, state)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!tabs(state).contains(ids[0]))
        #expect(tabs(state) == [tab])
        #expect(fake.warmed.isEmpty)
    }

    /// The server does not list a v1 session that runs on after the update.
    @Test
    func at_launch_a_kept_v1_session_holds_its_tab() async throws {
        let fake = Fake()
        var kept = ""
        let (state, tab, pane) = try relaunch(away: 4 * hour, fake) { name in
            kept = name
            KeptV1Sessions.shared.keep([name])
            return []
        }
        defer { KeptV1Sessions.shared.remove(kept) }
        await wait { fake.warmed == [pane] }
        #expect(fake.warmed == [pane])
        #expect(tabs(state) == [tab])
    }

    @Test
    func at_launch_no_answer_of_the_server_closes_nothing() async throws {
        let fake = Fake()
        let (state, tab, _) = try relaunch(away: 4 * hour, fake) { _ in nil }
        #expect(state.scratchTabCloser.use.expired(after: 3 * hour, now: fake.now) == [tab])
        try await Task.sleep(for: .milliseconds(100))
        #expect(tabs(state) == [tab])
        #expect(fake.warmed.isEmpty)
    }
}
