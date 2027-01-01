import Foundation
@testable import Macterm
import Observation
import Testing

/// What's New as a pinned tab (design 019 §6, §7, Ethan in issue 1010): the
/// launch rule, the Help command, the close, the return to the earlier tab,
/// and End Old Sessions.
@MainActor
struct AppStateWhatsNewTests {
    private struct Fixture {
        let state: AppState
        let window: WindowState
        let projects: URL
        let tabs: URL
        let gui: URL
    }

    /// An AppState whose v1 files are in a folder of its own, with a key
    /// window on a project with one tab, and a store of its own.
    private static func fixture(seen: Int? = nil, v1Projects: Bool = false, registersWindow: Bool = true) throws -> Fixture {
        let dir = TestModel.folder("whatsnew")
        let projects = dir.appending(path: "projects.json")
        let tabs = dir.appending(path: "workspaces_v3.json")
        let gui = dir.appending(path: "gui-state.json")
        if v1Projects { try Data("[]".utf8).write(to: projects) }
        let state = AppState(
            modelConnection: TestModel.connection(),
            v1TabsStore: V1TabsStore(fileURL: tabs),
            guiStateStore: GUIStateStore(fileURL: gui),
            v1ProjectsURL: projects,
            projectFiles: ProjectFileStore(directoryURL: dir.appending(path: "projects", directoryHint: .isDirectory)),
            quickTerminal: QuickTerminalSplitState(),
            legacyPanelVisible: { false }
        )
        state.incubatePane = { _ in }
        state.pollsPanes = false
        state.whatsNewStore = WhatsNew.Store(seen: seen, endedHostSessions: false)
        let window = WindowState()
        if registersWindow {
            state.registerWindow(window)
            state.noteKeyWindow(window)
        }
        return Fixture(state: state, window: window, projects: projects, tabs: tabs, gui: gui)
    }

    private static func whatsNewTabs(_ state: AppState) -> [TerminalTab] {
        state.model.allTabs.map(\.tab).filter { $0.splitRoot.allPanes().contains(where: \.showsWhatsNew) }
    }

    private static func shownTab(_ state: AppState, in window: WindowState) -> UUID? {
        window.activeProjectID.flatMap { state.selectedTab(for: $0, in: window)?.id }
    }

    @Test
    func the_update_from_v1_opens_it_as_a_selected_pinned_tab_and_records_the_version() throws {
        let fx = try Self.fixture(v1Projects: true)
        fx.state.importV1Files()
        #expect(fx.state.importedV1Files)
        fx.state.openWhatsNewAtLaunchIfNeeded()
        let tab = try #require(Self.whatsNewTabs(fx.state).first)
        #expect(fx.window.activeProjectID == fx.state.pinnedProjectID)
        #expect(fx.state.pinnedRecord(tab.id) != nil)
        #expect(Self.shownTab(fx.state, in: fx.window) == tab.id)
        #expect(fx.state.whatsNewStore.seen == WhatsNew.seenMark)

        // The next launch opens nothing more.
        fx.state.openWhatsNewAtLaunchIfNeeded()
        #expect(Self.whatsNewTabs(fx.state).count == 1)
    }

    @Test
    func a_fresh_install_shows_nothing_and_records_the_version() throws {
        let fx = try Self.fixture()
        fx.state.importV1Files()
        #expect(!fx.state.importedV1Files)
        // The first-run seed of this launch ran.
        fx.state.seededFreshInstall = true
        #expect(fx.state.isFreshInstall)
        fx.state.openWhatsNewAtLaunchIfNeeded()
        #expect(Self.whatsNewTabs(fx.state).isEmpty)
        #expect(fx.state.whatsNewStore.seen == WhatsNew.seenMark)
    }

    /// A v2 build from before What's New recorded no version and imports
    /// nothing again (design 019 §6).
    @Test
    func a_launch_with_no_recorded_version_that_is_not_a_fresh_install_opens_it() throws {
        let fx = try Self.fixture()
        fx.state.importV1Files()
        #expect(!fx.state.isFreshInstall)
        fx.state.openWhatsNewAtLaunchIfNeeded()
        #expect(Self.whatsNewTabs(fx.state).count == 1)
        #expect(fx.state.whatsNewStore.seen == WhatsNew.seenMark)
    }

    /// A fresh install whose import found v1 files is the update.
    @Test
    func the_import_of_v1_files_is_never_a_fresh_install() throws {
        let fx = try Self.fixture(v1Projects: true)
        fx.state.importV1Files()
        fx.state.seededFreshInstall = true
        #expect(!fx.state.isFreshInstall)
    }

    @Test
    func a_failed_open_opens_it_at_the_next_launch() throws {
        let fx = try Self.fixture(seen: WhatsNew.notShownMark)
        fx.state.openWhatsNewAtLaunchIfNeeded()
        #expect(Self.whatsNewTabs(fx.state).count == 1)
        #expect(fx.state.whatsNewStore.seen == WhatsNew.seenMark)
    }

    /// A user of a v2 tip who saw it has a record, and never sees it again
    /// by itself (issue 1577).
    @Test
    func a_launch_after_it_was_seen_opens_nothing() throws {
        let fx = try Self.fixture(seen: WhatsNew.seenMark)
        fx.state.openWhatsNewAtLaunchIfNeeded()
        #expect(Self.whatsNewTabs(fx.state).isEmpty)
        #expect(fx.state.whatsNewStore.seen == WhatsNew.seenMark)
    }

    @Test
    func the_help_command_selects_the_tab_that_shows_it_already() throws {
        let fx = try Self.fixture(seen: WhatsNew.seenMark)
        let ctx = AppCommandContext(appState: fx.state, projectStore: TestModel.projectStore(fx.state))
        let open = try #require(AppCommand.whatsNew.action(in: ctx))
        open()
        let tab = try #require(Self.whatsNewTabs(fx.state).first)
        let project = TestModel.project(fx.state)
        fx.state.showLastTab(of: project)
        #expect(Self.shownTab(fx.state, in: fx.window) != tab.id)

        open()
        #expect(Self.whatsNewTabs(fx.state).count == 1)
        #expect(Self.shownTab(fx.state, in: fx.window) == tab.id)
    }

    @Test
    func closing_its_tab_goes_back_to_the_tab_that_the_window_showed() throws {
        let fx = try Self.fixture(seen: WhatsNew.seenMark)
        let project = TestModel.project(fx.state)
        fx.state.showLastTab(of: project)
        let earlier = try #require(Self.shownTab(fx.state, in: fx.window))
        #expect(fx.state.showWhatsNew())
        let tab = try #require(Self.whatsNewTabs(fx.state).first)
        let pinned = try #require(fx.state.pinnedProjectID)
        fx.state.closeTab(tab.id, projectID: pinned)
        #expect(fx.window.activeProjectID == project.id)
        #expect(Self.shownTab(fx.state, in: fx.window) == earlier)
        #expect(fx.window.tabOfItsOwn == nil)
    }

    /// A close of a pinned tab is an unload that the next launch starts
    /// again. What's New does not stay: the close removes its record.
    @Test
    func closing_it_removes_its_pinned_record_and_a_relaunch_shows_nothing() throws {
        let fx = try Self.fixture(seen: WhatsNew.seenMark)
        // The GUI state is written only after the launch restore.
        fx.state.restoreSelection(projects: [])
        #expect(fx.state.showWhatsNew())
        let tab = try #require(Self.whatsNewTabs(fx.state).first)
        #expect(Self.savedRecordIDs(fx).contains(tab.id))
        let pinned = try #require(fx.state.pinnedProjectID)
        fx.state.closeTab(tab.id, projectID: pinned)
        #expect(fx.state.pinnedRecord(tab.id) == nil)
        #expect(Self.whatsNewTabs(fx.state).isEmpty)
        #expect(Self.savedRecordIDs(fx).isEmpty)

        let relaunched = TestModel.relaunch(fx.state, guiStateStore: GUIStateStore(fileURL: fx.gui))
        relaunched.incubatePane = { _ in }
        relaunched.restorePinnedState(GUIStateStore(fileURL: fx.gui).load()?.pinned ?? [])
        relaunched.whatsNewStore = WhatsNew.Store(seen: WhatsNew.seenMark, endedHostSessions: false)
        relaunched.openWhatsNewAtLaunchIfNeeded()
        #expect(relaunched.pinnedRecords.isEmpty)
        #expect(Self.whatsNewTabs(relaunched).isEmpty)
    }

    private static func savedRecordIDs(_ fx: Fixture) -> [UUID] {
        (GUIStateStore(fileURL: fx.gui).load()?.pinned ?? []).map(\.id)
    }

    /// The CLI's `tab close` goes to the server, not through `closeTab`.
    @Test
    func a_close_from_another_client_removes_its_pinned_record() throws {
        let fx = try Self.fixture(seen: WhatsNew.seenMark)
        #expect(fx.state.showWhatsNew())
        let tab = try #require(Self.whatsNewTabs(fx.state).first)
        fx.state.writer.tabClose(tab.id)
        fx.state.persistState()
        #expect(fx.state.pinnedRecord(tab.id) == nil)
    }

    /// A split What's New tab is the user's own pinned tab, so its close
    /// is an unload. With the split closed, it is What's New again.
    @Test
    func the_live_tab_decides_if_a_close_removes_the_record() throws {
        let fx = try Self.fixture(seen: WhatsNew.seenMark)
        #expect(fx.state.showWhatsNew())
        let tab = try #require(Self.whatsNewTabs(fx.state).first)
        let pinned = try #require(fx.state.pinnedProjectID)
        let document = try #require(tab.splitRoot.allPanes().first)
        let shell = try #require(fx.state.splitPane(
            document.id,
            direction: .horizontal,
            projectID: pinned,
            projectDirectory: "/tmp",
            focus: false
        ))
        #expect(!fx.state.closesPinnedTabForGood(tab.id))
        fx.state.closePane(shell, projectID: pinned)
        #expect(fx.state.closesPinnedTabForGood(tab.id))
    }

    /// With no window at the launch, the first key window opens it. The
    /// launch records a version that the next launch opens.
    @Test
    func a_launch_with_no_window_opens_it_at_the_first_key_window() throws {
        let fx = try Self.fixture(v1Projects: true, registersWindow: false)
        fx.state.importV1Files()
        fx.state.openWhatsNewAtLaunchIfNeeded()
        #expect(Self.whatsNewTabs(fx.state).isEmpty)
        #expect(fx.state.whatsNewStore.seen == WhatsNew.notShownMark)
        #expect(WhatsNew.launchAction(seen: WhatsNew.notShownMark, freshInstall: false) == .open)

        fx.state.registerWindow(fx.window)
        fx.state.noteKeyWindow(fx.window)
        #expect(Self.whatsNewTabs(fx.state).count == 1)
        #expect(fx.state.whatsNewStore.seen == WhatsNew.seenMark)
    }

    @Test
    func the_help_command_selects_an_unloaded_pinned_row_that_declares_it() throws {
        let fx = try Self.fixture(seen: WhatsNew.seenMark)
        let declaration = LayoutTab(layout: .pane(LayoutPane(markdown: Pane.whatsNewFile)))
        let id = UUID()
        _ = fx.state.ensurePinnedProject()
        fx.state.pinnedRecords = [PinnedTabRecord(id: id, declaration: declaration, originProjectID: nil)]
        #expect(fx.state.showWhatsNew())
        #expect(Self.whatsNewTabs(fx.state).map(\.id) == [id])
    }

    @Test
    func closing_it_while_the_window_shows_another_tab_changes_nothing() throws {
        let fx = try Self.fixture(seen: WhatsNew.seenMark)
        let project = TestModel.project(fx.state)
        fx.state.showLastTab(of: project)
        #expect(fx.state.showWhatsNew())
        let tab = try #require(Self.whatsNewTabs(fx.state).first)
        let other = try #require(fx.state.createTab(projectID: project.id, projects: [project]))
        fx.state.showTab(other, of: project, in: fx.window)

        let pinned = try #require(fx.state.pinnedProjectID)
        fx.state.closeTab(tab.id, projectID: pinned)
        #expect(Self.shownTab(fx.state, in: fx.window) == other)
        #expect(fx.window.tabOfItsOwn == nil)
    }

    @Test
    func its_pane_has_the_title_and_the_file_of_the_app() throws {
        let fx = try Self.fixture(seen: WhatsNew.seenMark)
        #expect(fx.state.showWhatsNew())
        let pane = try #require(Self.whatsNewTabs(fx.state).first?.splitRoot.allPanes().first)
        #expect(pane.markdownFile == Pane.whatsNewFile)
        #expect(pane.displayTitle == "What's New")
        #expect(pane.localMarkdownURL == WhatsNew.fileURL())
    }

    @Test
    func the_bar_shows_only_while_host_sessions_run_and_a_click_hides_it_and_ends_them() async throws {
        let fx = try Self.fixture(seen: WhatsNew.seenMark)
        fx.state.v1HostSessionHosts = []
        #expect(!fx.state.showsEndOldSessionsBar)

        let ran = LockedBox<[String]>([])
        fx.state.endV1HostSessionsRun = { destination, _ in
            ran.mutate { $0.append(destination) }
            return 0
        }
        fx.state.v1HostSessionHosts = [V1HostSessions.Host(destination: "box", zmxPath: nil, names: ["macterm-api-1"])]
        #expect(fx.state.showsEndOldSessionsBar)

        let changed = LockedBox(false)
        withObservationTracking {
            _ = fx.state.showsEndOldSessionsBar
        } onChange: {
            changed.mutate { $0 = true }
        }
        let task = try #require(fx.state.endOldHostSessions())
        // The bar's view sees the change at once.
        #expect(changed.value)
        #expect(!fx.state.showsEndOldSessionsBar)
        #expect(fx.state.whatsNewStore.endedHostSessions)
        // A second click does nothing.
        let second = fx.state.endOldHostSessions()
        #expect(second == nil)
        await task.value
        #expect(ran.value == ["box"])
    }

    /// v1 files with a remote project, a tab of a project that v1 removed,
    /// and a local pane: only the remote pane of a project that v1 kept
    /// counts.
    @Test
    func the_bar_counts_only_the_hosts_of_the_panes_that_the_import_takes() throws {
        let fx = try Self.fixture(seen: WhatsNew.seenMark)
        let project = UUID()
        let rows = #"[{"id":"\#(project)","name":"api","path":"box:~/api","createdAt":0,"sortOrder":0}]"#
        try Data(rows.utf8).write(to: fx.projects)
        func tab(_ path: String, _ name: String) -> TabSnapshot {
            TabSnapshot(
                id: UUID(), customTitle: nil, focusedPaneID: nil,
                splitRoot: .pane(PaneSnapshot(id: UUID(), projectPath: path, sessionName: name))
            )
        }
        let file = V1TabsFile(
            version: 7,
            workspaces: [
                V1ProjectTabs(
                    projectID: project,
                    activeTabID: nil,
                    tabs: [tab("box:~/api", "macterm-api-1"), tab("/tmp", "macterm-tmp-1")]
                ),
                V1ProjectTabs(projectID: UUID(), activeTabID: nil, tabs: [tab("gone:~/x", "macterm-gone-1")]),
            ]
        )
        try JSONEncoder().encode(file).write(to: fx.tabs)
        let expected = [V1HostSessions.Host(destination: "box", zmxPath: nil, names: ["macterm-api-1"])]
        #expect(fx.state.v1HostSessions == expected)
    }
}
