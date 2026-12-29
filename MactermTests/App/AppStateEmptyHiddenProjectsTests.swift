import Foundation
@testable import Macterm
import Testing

/// A window never stays on Pinned or Scratch Tabs with no tab (issue 1362):
/// when the last tab goes, the window goes back to what it showed before.
@MainActor
struct AppStateEmptyHiddenProjectsTests {
    private struct Fixture {
        let state: AppState
        let window: WindowState
        let project: Project
    }

    /// A key window on a project of the tree with one tab.
    private static func fixture(gui: URL? = nil) -> Fixture {
        let state = Self.appState(gui: gui)
        let window = WindowState()
        state.registerWindow(window)
        state.noteKeyWindow(window)
        let project = TestModel.project(state)
        return Fixture(state: state, window: window, project: project)
    }

    /// An app past its launch: the start of the pinned tabs is over.
    private static func appState(gui: URL? = nil) -> AppState {
        let state = TestModel.appState(guiStateStore: gui.map { GUIStateStore(fileURL: $0) })
        state.sessionClient = .noop
        state.hasFinishedStartingPinnedTabs = true
        return state
    }

    private static func shownTab(_ state: AppState, in window: WindowState) -> UUID? {
        window.activeProjectID.flatMap { state.selectedTab(for: $0, in: window)?.id }
    }

    private static func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0 ..< 300 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test
    func closing_the_last_scratch_tab_shows_the_tab_that_the_window_showed_before() throws {
        let fx = Self.fixture()
        let earlier = try #require(Self.shownTab(fx.state, in: fx.window))
        let scratchTab = try #require(fx.state.createScratchTab())
        let scratch = try #require(fx.state.scratchProjectID)
        #expect(fx.window.activeProjectID == scratch)

        fx.state.closeTab(scratchTab, projectID: scratch)

        #expect(fx.window.activeProjectID == fx.project.id)
        #expect(!fx.window.showsProjectScreen)
        #expect(Self.shownTab(fx.state, in: fx.window) == earlier)
        #expect(fx.state.activeProjectID == fx.project.id)
    }

    @Test
    func closing_the_last_scratch_tab_shows_the_project_screen_that_the_window_showed_before() throws {
        let fx = Self.fixture()
        fx.state.showProjectScreen(fx.project, in: fx.window)
        #expect(fx.window.showsProjectScreen)
        let scratchTab = try #require(fx.state.createScratchTab())
        let scratch = try #require(fx.state.scratchProjectID)

        fx.state.closeTab(scratchTab, projectID: scratch)

        #expect(fx.window.activeProjectID == fx.project.id)
        #expect(fx.window.showsProjectScreen)
    }

    /// A close of one of two scratch tabs keeps the window on Scratch Tabs.
    @Test
    func a_scratch_tab_that_is_not_the_last_keeps_the_window_there() throws {
        let fx = Self.fixture()
        let first = try #require(fx.state.createScratchTab())
        let second = try #require(fx.state.createScratchTab())
        let scratch = try #require(fx.state.scratchProjectID)

        fx.state.closeTab(second, projectID: scratch)

        #expect(fx.window.activeProjectID == scratch)
        #expect(Self.shownTab(fx.state, in: fx.window) == first)
    }

    /// A pinned close is an unload: the rows stay, and the window goes back.
    @Test
    func closing_every_pinned_tab_goes_back_and_keeps_the_rows() throws {
        let fx = Self.fixture()
        let earlier = try #require(Self.shownTab(fx.state, in: fx.window))
        let first = try #require(fx.state.createPinnedTab())
        let second = try #require(fx.state.createPinnedTab())
        fx.state.persistState()
        let pinned = try #require(fx.state.pinnedProjectID)
        #expect(fx.window.activeProjectID == pinned)

        fx.state.closeTab(second, projectID: pinned)
        #expect(fx.window.activeProjectID == pinned)
        fx.state.closeTab(first, projectID: pinned)

        #expect(fx.state.pinnedRecords.map(\.id) == [first, second])
        #expect(fx.window.activeProjectID == fx.project.id)
        #expect(Self.shownTab(fx.state, in: fx.window) == earlier)
    }

    /// The Zig CLI's `tab close`, the scratch closer and a shell that ends
    /// change the model with no request of the app.
    @Test
    func a_close_by_another_client_goes_back_too() async throws {
        let fx = Self.fixture()
        let earlier = try #require(Self.shownTab(fx.state, in: fx.window))
        let scratchTab = try #require(fx.state.createScratchTab())
        let scratch = try #require(fx.state.scratchProjectID)

        let other = ModelWriter(connection: TestModel.reconnect(fx.state))
        #expect(other.tabClose(scratchTab))
        await Self.waitUntil { fx.window.activeProjectID != scratch }

        #expect(fx.window.activeProjectID == fx.project.id)
        #expect(Self.shownTab(fx.state, in: fx.window) == earlier)
    }

    /// A tab moved out is the last tab gone too.
    @Test
    func moving_the_last_scratch_tab_out_goes_back() throws {
        let fx = Self.fixture()
        let other = TestModel.project(fx.state, name: "other", path: "/tmp/other")
        let otherTab = try #require(Self.shownTab(fx.state, in: fx.window))
        let scratchTab = try #require(fx.state.createScratchTab())
        let scratch = try #require(fx.state.scratchProjectID)

        #expect(fx.state.writer.tabMove(scratchTab, to: fx.project.id))

        #expect(fx.window.activeProjectID == other.id)
        #expect(Self.shownTab(fx.state, in: fx.window) == otherTab)
        #expect(fx.state.model.tabs(of: scratch).isEmpty)
    }

    /// Each window goes back to its own earlier place.
    @Test
    func two_windows_on_scratch_tabs_each_go_back_to_their_own_place() throws {
        let fx = Self.fixture()
        let other = TestModel.project(fx.state, name: "other", path: "/tmp/other")
        let scratchTab = try #require(fx.state.createScratchTab())
        let scratch = try #require(fx.state.scratchProjectID)
        // A second window that showed the project screen of `other`.
        let second = WindowState()
        fx.state.registerWindow(second)
        fx.state.showProjectScreen(other, in: second)
        fx.state.selectProject(scratch, in: second)
        #expect(second.activeProjectID == scratch)
        #expect(fx.window.activeProjectID == scratch)

        fx.state.closeTab(scratchTab, projectID: scratch)

        #expect(fx.window.activeProjectID == other.id)
        #expect(!fx.window.showsProjectScreen)
        #expect(second.activeProjectID == other.id)
        #expect(second.showsProjectScreen)
    }

    /// With no earlier place, the window goes to the latest project of the
    /// recency, not to the first project of the sidebar.
    @Test
    func a_window_with_no_earlier_place_goes_to_the_latest_project() throws {
        let fx = Self.fixture()
        let first = Project(name: "first", path: "/tmp/first")
        #expect(fx.state.writer.projectCreate(first))
        fx.state.writer.projectReorder(parent: nil, ids: [first.id, fx.project.id])
        let scratchTab = try #require(fx.state.createScratchTab())
        let scratch = try #require(fx.state.scratchProjectID)
        let fresh = WindowState(activeProjectID: scratch)
        fx.state.registerWindow(fresh)
        #expect(fresh.earlierPlaces.map(\.projectID) == [scratch])

        fx.state.closeTab(scratchTab, projectID: scratch)

        #expect(fresh.activeProjectID == fx.project.id)
    }

    /// With no place and no recency, the first project of the sidebar, in
    /// the order of the sidebar, not of the model.
    @Test
    func with_no_recency_the_window_goes_to_the_first_project_of_the_sidebar() throws {
        let state = Self.appState()
        let window = WindowState()
        state.registerWindow(window)
        state.noteKeyWindow(window)
        let later = Project(name: "later", path: "/tmp/later")
        let first = Project(name: "first", path: "/tmp/first")
        #expect(state.writer.projectCreate(later))
        #expect(state.writer.projectCreate(first))
        // The sidebar's order changes; the model's list does not.
        state.writer.projectReorder(parent: nil, ids: [first.id, later.id])
        #expect(state.model.treeProjects.map(\.id) == [later.id, first.id])
        let scratchTab = try #require(state.createScratchTab())
        let scratch = try #require(state.scratchProjectID)
        #expect(state.recentProjects(from: state.model.projects).isEmpty)

        state.closeTab(scratchTab, projectID: scratch)

        #expect(window.activeProjectID == first.id)
    }

    @Test
    func with_no_project_of_the_tree_the_window_shows_no_project() throws {
        let state = Self.appState()
        let window = WindowState()
        state.registerWindow(window)
        state.noteKeyWindow(window)
        let scratchTab = try #require(state.createScratchTab())
        let scratch = try #require(state.scratchProjectID)
        #expect(window.activeProjectID == scratch)

        state.closeTab(scratchTab, projectID: scratch)

        #expect(window.activeProjectID == nil)
    }

    /// A selection of Pinned or Scratch Tabs with no tab does nothing: the
    /// window keeps what it shows.
    @Test
    func selecting_pinned_with_only_rows_that_do_not_run_keeps_the_window() throws {
        let fx = Self.fixture()
        let pinnedTab = try #require(fx.state.createPinnedTab())
        fx.state.persistState()
        let pinned = try #require(fx.state.pinnedProjectID)
        fx.state.closeTab(pinnedTab, projectID: pinned)
        #expect(fx.window.activeProjectID == fx.project.id)

        fx.state.selectPinnedProject()
        #expect(fx.window.activeProjectID == fx.project.id)

        // Next and Previous Project skip it as they skip an empty Scratch.
        let other = TestModel.project(fx.state, name: "other", path: "/tmp/other", select: false)
        let projects = TestModel.projectStore(fx.state).projects
        fx.state.selectNextProject(projects: projects)
        #expect(fx.window.activeProjectID == other.id)
        fx.state.selectNextProject(projects: projects)
        #expect(fx.window.activeProjectID == fx.project.id)
    }

    /// What's New opened from a scratch tab that then ended: its close does
    /// not go back to the empty Scratch Tabs.
    @Test
    func closing_whats_new_does_not_go_back_to_an_empty_scratch_tabs() throws {
        let fx = Self.fixture()
        let earlier = try #require(Self.shownTab(fx.state, in: fx.window))
        let scratchTab = try #require(fx.state.createScratchTab())
        let scratch = try #require(fx.state.scratchProjectID)
        fx.state.whatsNewStore = WhatsNew.Store(seenVersion: WhatsNew.version, endedHostSessions: false)
        #expect(fx.state.showWhatsNew())
        let pinned = try #require(fx.state.pinnedProjectID)
        let whatsNew = try #require(fx.state.model.tabs(of: pinned).first)
        fx.state.closeTab(scratchTab, projectID: scratch)
        #expect(fx.window.activeProjectID == pinned)

        fx.state.closeTab(whatsNew.id, projectID: pinned)

        #expect(fx.window.activeProjectID == fx.project.id)
        #expect(Self.shownTab(fx.state, in: fx.window) == earlier)
    }

    /// Until the launch starts the pinned tabs, Pinned with rows stays.
    @Test
    func pinned_with_rows_stays_until_the_launch_starts_its_tabs() throws {
        let fx = Self.fixture()
        let pinnedTab = try #require(fx.state.createPinnedTab())
        fx.state.persistState()
        let pinned = try #require(fx.state.pinnedProjectID)
        let project = try #require(fx.state.model.project(pinned))
        #expect(fx.state.writer.tabClose(pinnedTab))
        #expect(!fx.state.windowCanShow(project))
        fx.state.hasFinishedStartingPinnedTabs = false
        #expect(fx.state.windowCanShow(project))
    }

    /// CLI `project select` refuses a hidden project with no tab, and
    /// Shortcuts does not offer it.
    @Test
    func the_cli_and_shortcuts_refuse_a_hidden_project_with_no_tab() throws {
        let fx = Self.fixture()
        let pinnedTab = try #require(fx.state.createPinnedTab())
        fx.state.persistState()
        let pinned = try #require(fx.state.pinnedProjectID)
        fx.state.closeTab(pinnedTab, projectID: pinned)
        #expect(!fx.state.pinnedRecords.isEmpty)
        let ctx = AppCommandContext(appState: fx.state, projectStore: TestModel.projectStore(fx.state))
        let project = try #require(fx.state.model.project(pinned))
        #expect(!IntentTargets.isShortcutTarget(project, in: ctx))

        let actions = AppActions(appState: fx.state, projectStore: ctx.projectStore)
        #expect(throws: AppActions.Failure.self) { try actions.select(.init(project: pinned.uuidString)) }
        #expect(fx.window.activeProjectID == fx.project.id)
    }

    @Test
    func a_window_can_show_a_hidden_project_only_with_a_tab() throws {
        let fx = Self.fixture()
        let scratchID = try #require(fx.state.ensureScratchProject())
        let scratch = try #require(fx.state.model.project(scratchID))
        #expect(fx.state.windowCanShow(fx.project))
        #expect(!fx.state.windowCanShow(scratch))
        _ = try #require(fx.state.createScratchTab())
        #expect(fx.state.windowCanShow(scratch))
    }

    /// A relaunch whose saved window shows Scratch Tabs, whose last tab went
    /// while the app was quit, shows the latest project.
    @Test
    func a_relaunch_on_an_empty_scratch_tabs_shows_the_latest_project() throws {
        let gui = TestModel.folder("empty-hidden").appending(path: "gui-state.json")
        let fx = Self.fixture(gui: gui)
        fx.state.restoreSelection(projects: [fx.project])
        let scratchTab = try #require(fx.state.createScratchTab())
        let scratch = try #require(fx.state.scratchProjectID)
        fx.state.persistState()
        // A copy: the first app also sees the close below and saves again.
        let saved = TestModel.folder("empty-hidden-saved").appending(path: "gui-state.json")
        try FileManager.default.copyItem(at: gui, to: saved)

        let reader = TestModel.relaunch(fx.state, guiStateStore: GUIStateStore(fileURL: saved))
        reader.incubatePane = { _ in }
        reader.sessionClient = .noop
        // The tab goes before the relaunch shows its window.
        #expect(reader.writer.tabClose(scratchTab))
        #expect(reader.model.tabs(of: scratch).isEmpty)
        reader.restoreSelection(projects: [fx.project])
        let first = WindowState()
        reader.registerWindow(first)
        reader.noteKeyWindow(first)
        reader.restoreWindows(adopting: first)

        #expect(first.activeProjectID == fx.project.id)
    }
}
