import AppKit
import Foundation
@testable import Macterm
import Testing

/// Per-window selection (#345).
///
/// `AppState.activeProjectID` is a MIRROR of whichever window is key, so the
/// far larger number of "the frontmost project" call sites keep working
/// unchanged while each window renders its own. These pin both directions of
/// that mirror, which is where the bugs were.
@MainActor
struct WindowStateTests {
    /// Tempdir-backed, like every other AppState test — never the developer's
    /// real Application Support.
    private func makeAppState() -> AppState {
        TestModel.appState()
    }

    /// Put `projects` in the model of `state`, with their ids, each with its
    /// first tab, as the app does when it adds a project.
    private func addToModel(_ projects: [Project], _ state: AppState) {
        for project in projects where state.model.project(project.id) == nil {
            guard state.writer.projectCreate(project), let stored = state.model.project(project.id) else {
                Issue.record("the test server refused project \(project.name)")
                continue
            }
            state.projectAdded(stored)
        }
    }

    /// A relaunch: a new AppState on the server of `writer`, with the GUI
    /// state file `gui` and the project files `files`.
    private func relaunch(
        _ writer: AppState,
        gui: URL,
        files: ProjectFileStore,
        legacyPanelVisible: @escaping () -> Bool = { false }
    ) -> AppState {
        AppState(
            modelConnection: TestModel.reconnect(writer),
            v1TabsStore: V1TabsStore(fileURL: TestModel.folder("state").appending(path: "workspaces_v3.json")),
            guiStateStore: GUIStateStore(fileURL: gui),
            projectFiles: files,
            quickTerminal: QuickTerminalSplitState(),
            legacyPanelVisible: legacyPanelVisible
        )
    }

    @Test
    func a_new_window_opens_on_the_project_the_user_was_looking_at() {
        let state = makeAppState()
        let project = UUID()
        state.activeProjectID = project

        let window = WindowState()
        state.registerWindow(window)

        #expect(window.activeProjectID == project)
    }

    @Test
    func becoming_key_points_the_app_at_that_windows_project() {
        // The mirror's outward direction: polling cadence, remote probes and
        // shell warming all read activeProjectID and mean "the window the user
        // is in".
        let state = makeAppState()
        let a = WindowState(activeProjectID: UUID())
        let b = WindowState(activeProjectID: UUID())
        state.registerWindow(a)
        state.registerWindow(b)

        state.noteKeyWindow(a)
        #expect(state.activeProjectID == a.activeProjectID)

        state.noteKeyWindow(b)
        #expect(state.activeProjectID == b.activeProjectID)
    }

    @Test
    func becoming_key_without_a_project_adopts_rather_than_wiping() {
        // A window registers from the view's window-attach, which happens
        // before the launch task restores the selection — so it can become key
        // with no project. Pushing that nil outward would erase the restored
        // project for the whole app.
        let state = makeAppState()
        let restored = UUID()
        state.activeProjectID = restored
        let window = WindowState()
        window.activeProjectID = nil

        state.noteKeyWindow(window)

        #expect(state.activeProjectID == restored)
        #expect(window.activeProjectID == restored)
    }

    @Test
    func setting_the_app_project_follows_into_the_key_window() {
        // The mirror's inward direction. Most callers still set
        // activeProjectID directly — CLI `project select`, notification
        // navigation, a cross-project tab move — and the window the user is
        // looking at has to follow, or it keeps rendering the old project.
        let state = makeAppState()
        let window = WindowState(activeProjectID: UUID())
        state.registerWindow(window)
        state.noteKeyWindow(window)

        let moved = UUID()
        state.activeProjectID = moved

        #expect(window.activeProjectID == moved)
    }

    @Test
    func selecting_in_a_background_window_leaves_the_app_project_alone() {
        // Otherwise a selection made in a window the user is NOT in would
        // repoint polling and shell warming at it.
        let state = makeAppState()
        let key = WindowState(activeProjectID: UUID())
        let background = WindowState(activeProjectID: UUID())
        state.registerWindow(key)
        state.registerWindow(background)
        state.noteKeyWindow(key)
        let appProject = state.activeProjectID

        let other = UUID()
        state.selectProject(other, in: background)

        #expect(background.activeProjectID == other)
        #expect(state.activeProjectID == appProject)
    }

    @Test
    func a_dialog_belongs_to_the_focused_window() {
        // Every window's scene carries its own copy of the confirmation
        // alerts, so an ungated binding presents in ALL of them.
        let state = makeAppState()
        let a = WindowState()
        let b = WindowState()
        state.registerWindow(a)
        state.registerWindow(b)

        state.noteKeyWindow(b)
        #expect(state.dialogWindowID == b.id)

        state.noteKeyWindow(a)
        #expect(state.dialogWindowID == a.id)
    }

    @Test
    func a_dialog_still_has_somewhere_to_go_with_no_key_window() {
        // Never nil while a window exists: a staged confirmation with nowhere
        // to appear leaves the action unfinished and unexplained.
        let state = makeAppState()
        let window = WindowState()
        state.registerWindow(window)

        #expect(state.keyWindowID == nil)
        #expect(state.dialogWindowID == window.id)
    }

    @Test
    func a_new_window_opens_at_the_app_wide_sidebar_width() {
        let previous = Preferences.shared.sidebarWidth
        defer { Preferences.shared.sidebarWidth = previous }
        Preferences.shared.sidebarWidth = 275

        #expect(WindowState().sidebarWidth == 275)
    }

    @Test
    func windows_keep_independent_sidebar_widths() {
        // Dragging one window's sidebar must not resize another's.
        let state = makeAppState()
        let a = WindowState(sidebarWidth: 200)
        let b = WindowState(sidebarWidth: 320)
        state.registerWindow(a)
        state.registerWindow(b)

        #expect(a.sidebarWidth == 200)
        #expect(b.sidebarWidth == 320)
    }

    // MARK: - Per-window presentation state

    @Test
    func presentation_flags_belong_to_the_key_window() {
        // The palette, the sidebar and the remote-project sheet used to be
        // app-wide, so every window rendered them. The AppState properties are
        // now mirrors of the key window's copy.
        let state = makeAppState()
        let a = WindowState()
        let b = WindowState()
        state.registerWindow(a)
        state.registerWindow(b)
        state.noteKeyWindow(a)

        state.isCommandPaletteVisible = true
        #expect(a.isCommandPaletteVisible)
        #expect(!b.isCommandPaletteVisible)

        state.sidebarVisible = false
        #expect(!a.sidebarVisible)
        #expect(b.sidebarVisible)

        state.noteKeyWindow(b)
        #expect(!state.isCommandPaletteVisible, "the mirror reads the new key window")
        #expect(state.sidebarVisible)
    }

    // MARK: - Windows and termination

    @Test
    func windows_are_not_unregistered_while_terminating() {
        // Quit closes every window; each teardown used to unregister and save,
        // so the termination snapshot was rewritten with one window fewer per
        // close and a relaunch brought back only one.
        let state = makeAppState()
        let a = WindowState()
        let b = WindowState()
        state.registerWindow(a)
        state.registerWindow(b)

        AppTerminationState.isTerminating = true
        defer { AppTerminationState.isTerminating = false }
        state.unregisterWindow(b)

        #expect(state.windows.count == 2)
    }

    @Test
    func the_key_window_is_recorded_in_the_snapshot() {
        let tmp = TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-\(UUID().uuidString).json")
        let projects = TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-projects-\(UUID().uuidString)", isDirectory: true)
        let store = GUIStateStore(fileURL: tmp)
        let state = TestModel.appState(guiStateStore: store, projectFiles: ProjectFileStore(directoryURL: projects))
        let project = Project(name: "p", path: "/tmp", sortOrder: 0)
        addToModel([project], state)
        state.restoreSelection(projects: [project])
        state.selectProject(project)
        let a = WindowState(activeProjectID: project.id)
        let b = WindowState(activeProjectID: project.id)
        state.registerWindow(a)
        state.registerWindow(b)
        state.noteKeyWindow(b)

        state.persistState()

        let saved = GUIStateStore(fileURL: tmp).load()?.windows ?? []
        #expect(saved.map(\.isKey) == [false, true])
    }

    @Test
    func vacating_a_project_clears_every_window_showing_it() {
        // Removal tears the shells down; a window still showing the project
        // would render a project that no longer exists.
        let state = makeAppState()
        let project = Project(name: "p", path: "/tmp", sortOrder: 0)
        addToModel([project], state)
        state.restoreSelection(projects: [project])
        state.selectProject(project)
        let a = WindowState(activeProjectID: project.id)
        let b = WindowState(activeProjectID: project.id)
        state.registerWindow(a)
        state.registerWindow(b)
        state.noteKeyWindow(a)

        state.removeProject(project.id)

        #expect(a.activeProjectID == nil)
        #expect(b.activeProjectID == nil)
        #expect(state.activeProjectID == nil)
    }

    @Test
    func revealing_a_project_prefers_the_window_already_showing_it() {
        // A notification click or CLI focus for project Q while the user is in
        // a window on P must front Q's window, not repoint P's.
        let state = makeAppState()
        let p = UUID()
        let q = UUID()
        let onP = WindowState(activeProjectID: p)
        let onQ = WindowState(activeProjectID: q)
        state.registerWindow(onP)
        state.registerWindow(onQ)
        state.noteKeyWindow(onP)

        state.revealProject(q)

        #expect(onP.activeProjectID == p, "the window the user was in keeps its project")
        #expect(state.keyWindowID == onQ.id)
        #expect(state.activeProjectID == q)
    }

    @Test
    func revealing_an_unshown_project_takes_the_key_window() {
        let state = makeAppState()
        let p = UUID()
        let q = UUID()
        let window = WindowState(activeProjectID: p)
        state.registerWindow(window)
        state.noteKeyWindow(window)

        state.revealProject(q)

        #expect(window.activeProjectID == q)
    }

    // MARK: - Per-window tab selection

    /// A project with `count` tabs, selected in `state`.
    private func seedProject(_ state: AppState, tabs count: Int, path: String = "/tmp") throws -> (Project, LiveTabs) {
        let project = Project(name: "p", path: path, sortOrder: 0)
        addToModel([project], state)
        state.restoreSelection(projects: [project])
        state.selectProject(project)
        let ws = try #require(state.liveTabs[project.id])
        for _ in 1 ..< count {
            _ = try #require(state.createTab(projectID: project.id, projectPath: "/tmp", focus: false))
        }
        return (project, ws)
    }

    @Test
    func two_windows_on_one_tab_draw_the_same_panes_with_a_surface_each() throws {
        // A surface is one window's view of a pane. Two windows that select
        // one tab draw the same pane ids, and each has its own surface, which
        // is its own client of the session.
        let state = makeAppState()
        let (project, ws) = try seedProject(state, tabs: 1)
        let tab = try #require(ws.activeTab)
        let source = try #require(tab.splitRoot.allPanes().first)
        _ = try #require(state.splitPane(
            source.id, direction: .horizontal, projectID: project.id, projectDirectory: "/tmp"
        ))
        let a = WindowState(activeProjectID: project.id)
        let b = WindowState(activeProjectID: project.id)
        state.registerWindow(a)
        state.registerWindow(b)
        state.noteKeyWindow(a)

        #expect(state.selectedTab(for: project.id, in: a) === tab)
        #expect(state.selectedTab(for: project.id, in: b) === tab)
        for pane in tab.splitRoot.allPanes() {
            let forA = SurfaceRegistry.shared.surface(for: pane, in: .window(a.id))
            let forB = SurfaceRegistry.shared.surface(for: pane, in: .window(b.id))
            #expect(forA !== forB)
            #expect(forA.pane === pane)
            #expect(forB.pane === pane)
            #expect(SurfaceRegistry.shared.surface(for: pane, in: .window(a.id)) === forA, "the same surface for the same window")
            #expect(SurfaceRegistry.shared.surface(for: pane, in: .window(b.id)) === forB)
            #expect(SurfaceRegistry.shared.surfaces(of: pane).count == 2)
        }
        #expect(!state.showsTabOfEarlierWindow(a))
        #expect(state.showsTabOfEarlierWindow(b))
    }

    @Test
    func surfaces_are_stable_across_key_window_changes() throws {
        // Cmd-tabbing between the two windows must not rebuild a surface: each
        // surface is a client of the session, with a screen of its own.
        let state = makeAppState()
        let (project, ws) = try seedProject(state, tabs: 1)
        let pane = try #require(ws.activeTab?.splitRoot.allPanes().first)
        let a = WindowState(activeProjectID: project.id)
        let b = WindowState(activeProjectID: project.id)
        state.registerWindow(a)
        state.registerWindow(b)
        state.noteKeyWindow(a)
        let forA = SurfaceRegistry.shared.surface(for: pane, in: .window(a.id))
        let forB = SurfaceRegistry.shared.surface(for: pane, in: .window(b.id))

        state.noteKeyWindow(b)
        state.noteKeyWindow(a)

        #expect(SurfaceRegistry.shared.surface(for: pane, in: .window(a.id)) === forA)
        #expect(SurfaceRegistry.shared.surface(for: pane, in: .window(b.id)) === forB)
        #expect(SurfaceRegistry.shared.surfaces(of: pane).count == 2)
    }

    @Test
    func selecting_a_tab_another_window_shows_puts_both_windows_on_it() throws {
        let state = makeAppState()
        let (project, ws) = try seedProject(state, tabs: 2)
        let a = WindowState(activeProjectID: project.id)
        let b = WindowState(activeProjectID: project.id)
        state.registerWindow(a)
        state.registerWindow(b)
        state.noteKeyWindow(a)
        let first = ws.tabs[0], second = ws.tabs[1]
        state.selectTab(first.id, projectID: project.id)
        state.selectTab(second.id, projectID: project.id, in: b)
        #expect(!state.showsTabOfEarlierWindow(b), "a shows the first tab")

        state.selectTab(second.id, projectID: project.id)

        #expect(ws.activeTabID == second.id)
        #expect(state.selectedTab(for: project.id, in: a) === second)
        #expect(state.selectedTab(for: project.id, in: b) === second)
        #expect(state.showsTabOfEarlierWindow(b))
    }

    @Test
    func a_split_gives_the_new_pane_to_every_window_on_the_tab() throws {
        // One tab, one tree: the panes that a split makes or a close leaves
        // are the panes of every window. Nothing is rebuilt per window.
        let state = makeAppState()
        let (project, ws) = try seedProject(state, tabs: 1)
        let tab = try #require(ws.activeTab)
        let a = WindowState(activeProjectID: project.id)
        let b = WindowState(activeProjectID: project.id)
        state.registerWindow(a)
        state.registerWindow(b)
        state.noteKeyWindow(a)
        let source = try #require(tab.splitRoot.allPanes().first)
        let added = try #require(state.splitPane(
            source.id, direction: .horizontal, projectID: project.id, projectDirectory: "/tmp"
        ))

        let panes = try #require(state.selectedTab(for: project.id, in: b)).splitRoot.allPanes()
        #expect(panes.map(\.id) == [source.id, added])
        let newPane = try #require(tab.splitRoot.findPane(id: added))
        #expect(SurfaceRegistry.shared.surface(for: newPane, in: .window(a.id)) !== SurfaceRegistry.shared.surface(
            for: newPane,
            in: .window(b.id)
        ))

        state.closePane(source.id, projectID: project.id)
        #expect(state.selectedTab(for: project.id, in: b)?.splitRoot.allPanes().map(\.id) == [added])
    }

    @Test
    func a_surface_is_retired_when_its_window_moves_on() throws {
        let state = makeAppState()
        let (project, ws) = try seedProject(state, tabs: 2)
        let a = WindowState(activeProjectID: project.id)
        let b = WindowState(activeProjectID: project.id)
        state.registerWindow(a)
        state.registerWindow(b)
        state.noteKeyWindow(a)
        // The key window holds the first tab, and b selects it too.
        state.selectTab(ws.tabs[0].id, projectID: project.id)
        state.selectTab(ws.tabs[0].id, projectID: project.id, in: b)
        let pane = try #require(ws.tabs[0].splitRoot.allPanes().first)
        let forA = SurfaceRegistry.shared.surface(for: pane, in: .window(a.id))
        _ = SurfaceRegistry.shared.surface(for: pane, in: .window(b.id))
        #expect(SurfaceRegistry.shared.surfaces(of: pane).count == 2)

        state.selectTab(ws.tabs[1].id, projectID: project.id, in: b)

        #expect(SurfaceRegistry.shared.surfaces(of: pane).count == 1, "b's client goes with its view of the tab")
        #expect(SurfaceRegistry.shared.surfaces(of: pane).first === forA)
    }

    @Test
    func a_closed_window_gives_its_surfaces_up() throws {
        let state = makeAppState()
        let (project, ws) = try seedProject(state, tabs: 1)
        let pane = try #require(ws.activeTab?.splitRoot.allPanes().first)
        let a = WindowState(activeProjectID: project.id)
        let b = WindowState(activeProjectID: project.id)
        state.registerWindow(a)
        state.registerWindow(b)
        state.noteKeyWindow(a)
        _ = SurfaceRegistry.shared.surface(for: pane, in: .window(a.id))
        _ = SurfaceRegistry.shared.surface(for: pane, in: .window(b.id))
        #expect(SurfaceRegistry.shared.surfaces(of: pane).count == 2)

        state.unregisterWindow(b)

        #expect(SurfaceRegistry.shared.surfaces(of: pane).count == 1)
        #expect(state.clients(of: pane.session).count == 1, "one client per session again")
    }

    /// The model makes no surface on its own for a window that never asks. A
    /// surface is a client of the session: a stray one led each new session,
    /// and zmx then dropped ⌃D in the visible pane until a Return (#657).
    @Test
    func a_window_that_does_not_draw_a_pane_gets_no_surface_for_it() throws {
        let state = makeAppState()
        let (project, ws) = try seedProject(state, tabs: 1)
        let tab = try #require(ws.activeTab)
        let a = WindowState(activeProjectID: project.id)
        let b = WindowState(activeProjectID: project.id)
        state.registerWindow(a)
        state.registerWindow(b)
        state.noteKeyWindow(a)
        state.unregisterWindow(b)

        for _ in 0 ..< 3 {
            let source = try #require(tab.splitRoot.allPanes().last)
            _ = try #require(state.splitPane(
                source.id, direction: .horizontal, projectID: project.id, projectDirectory: "/tmp"
            ))
        }

        for pane in tab.splitRoot.allPanes() {
            #expect(SurfaceRegistry.shared.surfaces(of: pane).count == 1)
            #expect(state.clients(of: pane.session).count == 1, "one client per session")
        }
    }

    @Test
    func surfaces_of_two_windows_take_part_in_leadership() throws {
        // A second window's surface is a real client of the session: the
        // window that a click makes key claims the pty and dims the other
        // window's view.
        let state = makeAppState()
        let session = FakeSessionLeads(state)
        let (project, ws) = try seedProject(state, tabs: 1)
        let tab = try #require(ws.activeTab)
        let pane = try #require(tab.splitRoot.allPanes().first)
        let a = WindowState(activeProjectID: project.id)
        let b = WindowState(activeProjectID: project.id)
        state.registerWindow(a)
        state.registerWindow(b)
        state.noteKeyWindow(a)
        let forA = SurfaceRegistry.shared.surface(for: pane, in: .window(a.id))
        let forB = SurfaceRegistry.shared.surface(for: pane, in: .window(b.id))
        session.attach([forA, forB])
        #expect(state.clients(of: pane.session).count > 1)
        #expect(forA.isLeader, "a's view leads until b's is used")

        state.noteKeyWindow(b)
        state.focusPane(pane.id, projectID: project.id, windowID: b.id)

        #expect(forB.isLeader)
        #expect(!forA.isLeader)
        #expect(state.nonLeaderPaneIDs(in: tab, window: a.id) == [pane.id])
        #expect(state.nonLeaderPaneIDs(in: tab, window: b.id).isEmpty)
    }

    /// A new window does not take the lead of its tab's sessions before its
    /// pane area settles: its sidebar first has another width, and the pty
    /// would get that width and then the real one (issue 1219). It claims
    /// when the area settles.
    @Test
    func a_new_window_claims_when_its_pane_area_settles() async throws {
        let state = makeAppState()
        let session = FakeSessionLeads(state)
        var scheduled: [DispatchWorkItem] = []
        state.paneAreas.schedule = { _, work in scheduled.append(work) }
        let (project, ws) = try seedProject(state, tabs: 1)
        let pane = try #require(ws.activeTab?.splitRoot.allPanes().first)
        let a = WindowState(activeProjectID: project.id)
        let b = WindowState(activeProjectID: project.id)
        state.registerWindow(a)
        state.noteKeyWindow(a)
        state.registerWindow(b)
        let size = CGSize(width: 800, height: 500)
        state.paneAreaChanged(size, project: project.id, in: a)
        let forA = SurfaceRegistry.shared.surface(for: pane, in: .window(a.id))
        let forB = SurfaceRegistry.shared.surface(for: pane, in: .window(b.id))
        session.attach([forA, forB])
        session.claimed = []

        // The first size of another window waits.
        state.paneAreaChanged(size, project: project.id, in: b)
        state.noteKeyWindow(b)
        state.focusPane(pane.id, projectID: project.id, windowID: b.id)
        #expect(session.claimed.isEmpty)
        #expect(forA.isLeader)

        for work in scheduled {
            work.perform()
        }
        for _ in 0 ..< 200 where session.claimed.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(session.claimed == [forB.id])
        #expect(forB.isLeader)
    }

    @Test
    func a_background_window_selects_its_own_tab() throws {
        let state = makeAppState()
        let (project, ws) = try seedProject(state, tabs: 3)
        let a = WindowState(activeProjectID: project.id)
        let b = WindowState(activeProjectID: project.id)
        state.registerWindow(a)
        state.registerWindow(b)
        state.noteKeyWindow(a)
        let before = ws.activeTabID
        let third = ws.tabs[2]

        state.selectTab(third.id, projectID: project.id, in: b)

        #expect(ws.activeTabID == before, "a background selection leaves the key window alone")
        #expect(state.selectedTab(for: project.id, in: b)?.id == third.id)
    }

    /// The launch window takes the entry of the window that was key at the
    /// quit, so the user can type in it from the start (issue 1493). The
    /// others open from the entry after it and round to the entry before it,
    /// for the order of Command-backtick. The list keeps the saved order for
    /// each place of the key window.
    @Test(arguments: 0 ..< 3)
    func the_launch_window_is_the_saved_key_window_and_the_order_stays(key: Int) {
        let tmp = TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-\(UUID().uuidString).json")
        let projects = TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-projects-\(UUID().uuidString)", isDirectory: true)
        let files = ProjectFileStore(directoryURL: projects)
        let all = ["p", "q", "r"].enumerated().map { Project(name: $1, path: "/tmp/\($1)", sortOrder: $0) }

        let writer = TestModel.appState(guiStateStore: GUIStateStore(fileURL: tmp), projectFiles: files)
        addToModel(all, writer)
        writer.restoreSelection(projects: all)
        let saved = all.enumerated().map { index, project in
            let window = WindowState(activeProjectID: project.id, sidebarWidth: 300 + Double(index))
            window.sidebarVisible = index != 1
            window.frame = "\(100 + index) 100 800 600 0 0 1440 870 "
            writer.registerWindow(window)
            return window
        }
        writer.noteKeyWindow(saved[key])
        writer.persistState()

        let reader = relaunch(writer, gui: tmp, files: files)
        #expect(reader.frameOfNextWindow == saved[key].frame)
        #expect(reader.sidebarOfNextWindow?.width == saved[key].sidebarWidth)
        reader.restoreSelection(projects: all)
        let launch = WindowState()
        reader.registerWindow(launch)
        reader.noteKeyWindow(launch)
        reader.restoreWindows(adopting: launch)
        #expect(launch.activeProjectID == all[key].id)
        #expect(reader.activeProjectID == all[key].id)
        let others = (1 ..< 3).map { _ in WindowState() }
        for window in others {
            reader.registerWindow(window)
        }
        #expect(others.map(\.activeProjectID) == [all[(key + 1) % 3].id, all[(key + 2) % 3].id])

        // From front to back: the key window, then the last entry to the first.
        for (index, window) in reader.windows.enumerated() {
            let front = index == key ? nil : index < key && key < 2 ? reader.windows[key + 1] : launch
            #expect(reader.windowInFront(of: window) === front)
        }
        #expect(reader.windows.map(\.activeProjectID) == all.map(\.id))
        #expect(reader.windows.map(\.sidebarWidth) == saved.map(\.sidebarWidth))
        #expect(reader.windows.map(\.sidebarVisible) == saved.map(\.sidebarVisible))
        #expect(reader.windows.map(\.frame) == saved.map(\.frame))
        #expect(reader.keyWindowID == launch.id)

        // A window of the user goes to the end.
        let opened = WindowState()
        reader.registerWindow(opened)
        #expect(reader.windows.last === opened)
    }

    /// The projects p, q, r and s with one saved window each, `key` in front,
    /// and a fresh `AppState` that has read them back (issue 1517).
    private func relaunchWithFourSavedWindows(key: Int) -> (state: AppState, projects: [Project], gui: URL, files: ProjectFileStore) {
        let tmp = TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-\(UUID().uuidString).json")
        let files = ProjectFileStore(directoryURL: TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-projects-\(UUID().uuidString)", isDirectory: true))
        let all = ["p", "q", "r", "s"].enumerated().map { Project(name: $1, path: "/tmp/\($1)", sortOrder: $0) }
        let writer = TestModel.appState(guiStateStore: GUIStateStore(fileURL: tmp), projectFiles: files)
        addToModel(all, writer)
        writer.restoreSelection(projects: all)
        let windows = all.enumerated().map { index, project in
            let window = WindowState(activeProjectID: project.id, sidebarWidth: 300 + Double(index))
            window.frame = "\(100 + index) 100 800 600 0 0 1440 870 "
            writer.registerWindow(window)
            return window
        }
        writer.noteKeyWindow(windows[key])
        writer.persistState()
        let reader = relaunch(writer, gui: tmp, files: files)
        reader.restoreSelection(projects: all)
        return (reader, all, tmp, files)
    }

    /// A quit, a crash or a kill at any moment of a launch keeps the windows
    /// that did not open yet, in their order (issue 1517).
    @Test(arguments: 0 ..< 4, [false, true])
    func a_save_during_a_launch_keeps_each_saved_window(key: Int, adoptedFirst: Bool) {
        let (state, all, gui, files) = relaunchWithFourSavedWindows(key: key)
        func expectAllSaved(_ state: AppState, _ moment: String) {
            state.persistState()
            let saved = GUIStateStore(fileURL: gui).load()?.windows ?? []
            #expect(saved.map(\.activeProjectID) == all.map(\.id), "\(moment)")
            #expect(saved.map(\.sidebarWidth) == [300, 301, 302, 303], "\(moment)")
            #expect(saved.map(\.frame) == (0 ..< 4).map { "\(100 + $0) 100 800 600 0 0 1440 870 " }, "\(moment)")
            #expect(saved.map { $0.isKey ?? false } == (0 ..< 4).map { $0 == key }, "\(moment)")
        }
        func open(_ state: AppState, windows count: Int) {
            expectAllSaved(state, "before the launch window")
            let launch = WindowState()
            if adoptedFirst {
                state.restoreWindows(adopting: launch)
                expectAllSaved(state, "adopted, not registered")
            }
            state.registerWindow(launch)
            state.noteKeyWindow(launch)
            expectAllSaved(state, "registered")
            if !adoptedFirst { state.restoreWindows(adopting: launch) }
            expectAllSaved(state, "restored")
            for number in 1 ..< count {
                state.registerWindow(WindowState())
                expectAllSaved(state, "window \(number)")
            }
        }

        open(state, windows: 2)
        // The next launch quits early too, and the one after it opens all.
        let second = relaunch(state, gui: gui, files: files)
        second.restoreSelection(projects: all)
        open(second, windows: 1)
        let third = relaunch(second, gui: gui, files: files)
        third.restoreSelection(projects: all)
        open(third, windows: 4)
        #expect(third.windows.map(\.activeProjectID) == all.map(\.id))
    }

    @Test
    func a_window_that_the_user_closes_during_a_launch_stays_closed() {
        let (state, all, gui, _) = relaunchWithFourSavedWindows(key: 1)
        func savedProjects() -> [UUID?] {
            state.persistState()
            return GUIStateStore(fileURL: gui).load()?.windows?.map(\.activeProjectID) ?? []
        }
        let launch = WindowState()
        state.registerWindow(launch)
        state.noteKeyWindow(launch)
        state.restoreWindows(adopting: launch)
        let second = WindowState()
        state.registerWindow(second)
        #expect(second.activeProjectID == all[2].id)

        state.unregisterWindow(second)
        #expect(savedProjects() == [all[0].id, all[1].id, all[3].id])

        // The launch window too, with no other window open.
        state.unregisterWindow(launch)
        #expect(state.windows.isEmpty)
        #expect(savedProjects() == [all[0].id, all[3].id])
        // The next window to open is in front, not the first of the list.
        #expect(GUIStateStore(fileURL: gui).load()?.windows?.map { $0.isKey ?? false } == [false, true])

        // The others open in the saved order, and a new one goes last.
        let others = (0 ..< 3).map { _ in WindowState() }
        for window in others {
            state.registerWindow(window)
        }
        #expect(state.windows.map(\.savedPlace) == [0, 3, nil])
        #expect(state.windows.last === others[2])
    }

    /// Before the restore, the launch window is the only one, so a close
    /// hides it. It closes when the other windows open.
    @Test
    func a_launch_window_that_hid_before_the_restore_closes() async throws {
        final class ClosingWindow: NSWindow {
            var closed = false
            override func close() {
                closed = true
            }
        }
        let (state, _, _, _) = relaunchWithFourSavedWindows(key: 1)
        let window = ClosingWindow()
        let launch = state.canonicalWindowState(for: window, proposed: WindowState())
        defer { state.forgetWindowState(for: window) }
        state.windowWillHide(window)
        state.restoreWindows(adopting: launch)
        let start = Date()
        while !window.closed, Date().timeIntervalSince(start) < 10 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(window.closed)
    }

    @Test
    func a_launch_window_that_the_user_brought_back_stays() async throws {
        final class ClosingWindow: NSWindow {
            var closed = false
            override func close() {
                closed = true
            }
        }
        let (state, _, _, _) = relaunchWithFourSavedWindows(key: 1)
        let window = ClosingWindow()
        let launch = state.canonicalWindowState(for: window, proposed: WindowState())
        defer { state.forgetWindowState(for: window) }
        state.windowWillHide(window)
        state.windowBecameKey(window, launch)
        state.restoreWindows(adopting: launch)
        // Past the turn in which the window would close.
        try await Task.sleep(for: .milliseconds(50))
        #expect(!window.closed)
    }

    @Test
    func a_saved_place_gives_the_place_in_the_list() {
        #expect(WindowRegistry.index(forSavedPlace: nil, among: [0, 1]) == 2)
        #expect(WindowRegistry.index(forSavedPlace: 0, among: [1, 2]) == 0)
        #expect(WindowRegistry.index(forSavedPlace: 1, among: [0, 2, nil]) == 1)
        // A window that never opened stays before the user's new window.
        #expect(WindowRegistry.index(forSavedPlace: 3, among: [0, 2, nil]) == 2)
        #expect(WindowRegistry.index(forSavedPlace: 3, among: [nil]) == 1)
        #expect(WindowRegistry.index(forSavedPlace: 3, among: []) == 0)
    }

    /// A window that AppKit does not open in time is not lost: the next
    /// launch tries again.
    @Test
    func a_saved_window_that_never_opens_stays_saved() async throws {
        let store = GUIStateStore(fileURL: TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-\(UUID().uuidString).json"))
        store.save(GUIStateFile(version: GUIStateStore.currentVersion, windows: [
            WindowSnapshot(sidebarWidth: 301, isKey: true), WindowSnapshot(sidebarWidth: 302), WindowSnapshot(sidebarWidth: 303),
        ]))
        let state = TestModel.appState(guiStateStore: store)
        // The second window never opens, and the third one does.
        var requests = 0
        state.openNewWindow = {
            requests += 1
            if requests == 2 { state.registerWindow(WindowState()) }
        }
        let launch = WindowState()
        state.registerWindow(launch)
        state.restoreSelection(projects: [])
        state.restoreWindows(adopting: launch)
        #expect(state.opensMoreRestoredWindows)
        let start = Date()
        while state.opensMoreRestoredWindows, Date().timeIntervalSince(start) < 20 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!state.opensMoreRestoredWindows)

        // A window that the user opens does not take its entry.
        let users = WindowState()
        state.registerWindow(users)
        #expect(users.sidebarWidth == Preferences.defaultSidebarWidth)
        state.unregisterWindow(users)
        state.persistState()
        let saved = try #require(store.load()?.windows)
        #expect(saved.map(\.sidebarWidth) == [301, 302, 303])
        // No window was key in this launch.
        #expect(saved.map { $0.isKey ?? false } == [true, false, false])
    }

    /// The launch window closes while the other saved windows still open. If
    /// it only hid, it would come back at the next launch.
    @Test
    func the_launch_window_hides_only_when_no_saved_window_still_opens() {
        let (state, _, _, _) = relaunchWithFourSavedWindows(key: 0)
        let delegate = AppDelegate()
        delegate.appState = state
        let window = NSWindow()
        delegate.registerTerminalWindow(window)
        let launch = WindowState()
        state.registerWindow(launch)
        #expect(delegate.hidesInsteadOfClosing(window))
        state.restoreWindows(adopting: launch)
        for _ in 1 ..< 4 {
            #expect(!delegate.hidesInsteadOfClosing(window))
            state.registerWindow(WindowState())
        }
        #expect(delegate.hidesInsteadOfClosing(window))
    }

    /// SwiftUI makes a restored window key as it opens. The app does not
    /// follow it, and a click on it later counts.
    @Test
    func a_restored_window_that_becomes_key_as_it_opens_does_not_take_the_app() async throws {
        let store = GUIStateStore(fileURL: TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-\(UUID().uuidString).json"))
        store.save(GUIStateFile(version: GUIStateStore.currentVersion, windows: [WindowSnapshot(), WindowSnapshot()]))
        let state = TestModel.appState(guiStateStore: store)
        let launchWindow = FakeKeyWindow()
        let second = FakeKeyWindow()
        launchWindow.shows = true
        defer { [launchWindow, second].forEach { state.forgetWindowState(for: $0) } }

        state.windowWillFirstShow(launchWindow)
        #expect(!state.restoredWindowKeys.isOpening(launchWindow))
        let launch = state.canonicalWindowState(for: launchWindow, proposed: WindowState())
        state.windowBecameKey(launchWindow, launch)
        #expect(state.keyWindowID == launch.id)
        state.restoreSelection(projects: [])
        state.restoreWindows(adopting: launch)

        state.windowWillFirstShow(second)
        second.shows = true
        let restored = state.canonicalWindowState(for: second, proposed: WindowState())
        state.windowBecameKey(second, restored)
        #expect(state.keyWindowID == launch.id)
        // It stays hidden until it is behind the launch window.
        #expect(state.canShow(launchWindow))
        #expect(!state.canShow(second))

        let start = Date()
        while state.restoredWindowKeys.isOpening(second), Date().timeIntervalSince(start) < 10 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!state.restoredWindowKeys.isOpening(second))
        #expect(state.canShow(second))
        #expect(second.placedBelow == 1)
        #expect(launchWindow.placedBelow == 0)
        state.windowBecameKey(second, restored)
        #expect(state.keyWindowID == restored.id)

        // A window that the user opens after the restore takes the keys at once.
        let users = FakeKeyWindow()
        state.windowWillFirstShow(users)
        #expect(!state.restoredWindowKeys.isOpening(users))
    }

    /// A window that registers after the restore gave up on it takes its own
    /// entry: no launch adds a window, and none loses one (issue 1534).
    @Test(arguments: [false, true])
    func a_saved_window_that_opens_late_takes_its_entry(whileTheNextOneOpens: Bool) async throws {
        let store = GUIStateStore(fileURL: TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-\(UUID().uuidString).json"))
        store.save(GUIStateFile(version: GUIStateStore.currentVersion, windows: [
            WindowSnapshot(sidebarWidth: 301, isKey: true), WindowSnapshot(sidebarWidth: 302), WindowSnapshot(sidebarWidth: 303),
        ]))
        let state = TestModel.appState(guiStateStore: store)
        // The second window registers late: after the third one, or while the
        // third one still opens.
        var built: [WindowState] = []
        state.openNewWindow = {
            // As `MainWindow.init` builds the state of a window.
            built.append(WindowState())
            built.last?.savedPlace = state.placeOfNextWindow
            guard built.count == 2 else { return }
            if whileTheNextOneOpens { state.registerWindow(built[0]) }
            state.registerWindow(built[1])
        }
        let launch = WindowState()
        state.registerWindow(launch)
        state.restoreSelection(projects: [])
        state.restoreWindows(adopting: launch)
        let start = Date()
        while state.opensMoreRestoredWindows, Date().timeIntervalSince(start) < 20 {
            try await Task.sleep(for: .milliseconds(20))
        }
        if !whileTheNextOneOpens { state.registerWindow(built[0]) }

        #expect(built[0].sidebarWidth == 302)
        #expect(built[1].sidebarWidth == 303)
        state.persistState()
        // No window added, none lost.
        #expect(store.load()?.windows?.map(\.sidebarWidth) == [301, 302, 303])
        (built + [launch]).forEach { state.unregisterWindow($0) }
    }

    /// A late window that the restore no longer holds stays where macOS put
    /// it: it can have the keys, so it never goes behind another window.
    @Test
    func a_late_window_after_the_restore_stays_in_front() async throws {
        let store = GUIStateStore(fileURL: TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-\(UUID().uuidString).json"))
        store.save(GUIStateFile(version: GUIStateStore.currentVersion, windows: [
            WindowSnapshot(sidebarWidth: 301, isKey: true), WindowSnapshot(sidebarWidth: 302),
        ]))
        let state = TestModel.appState(guiStateStore: store)
        let built = WindowState()
        state.openNewWindow = { built.savedPlace = state.placeOfNextWindow }
        let launchWindow = FakeKeyWindow()
        let lateWindow = FakeKeyWindow()
        launchWindow.shows = true
        lateWindow.shows = true
        defer { [launchWindow, lateWindow].forEach { state.forgetWindowState(for: $0) } }
        let launch = state.canonicalWindowState(for: launchWindow, proposed: WindowState())
        state.registerWindow(launch)
        state.restoreSelection(projects: [])
        state.restoreWindows(adopting: launch)
        let start = Date()
        while state.opensMoreRestoredWindows, Date().timeIntervalSince(start) < 20 {
            try await Task.sleep(for: .milliseconds(20))
        }

        let late = state.canonicalWindowState(for: lateWindow, proposed: built)
        state.registerWindow(late)
        // Past the turn in which the restore orders a window.
        try await Task.sleep(for: .milliseconds(100))
        #expect(late.sidebarWidth == 302)
        #expect(lateWindow.placedBelow == 0)
    }

    /// A window that the user opens during the restore does not take the
    /// entry of a restored one.
    @Test
    func a_new_window_waits_for_the_end_of_the_restore() async throws {
        let store = GUIStateStore(fileURL: TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-\(UUID().uuidString).json"))
        store.save(GUIStateFile(version: GUIStateStore.currentVersion, windows: [WindowSnapshot(), WindowSnapshot()]))
        let state = TestModel.appState(guiStateStore: store)
        var opened = 0
        state.openNewWindow = { opened += 1 }
        let launch = WindowState()
        state.registerWindow(launch)
        state.noteKeyWindow(launch)
        state.restoreSelection(projects: [])
        state.restoreWindows(adopting: launch)
        func wait(for count: Int) async throws {
            let start = Date()
            while opened < count, Date().timeIntervalSince(start) < 10 {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(opened == count)
        }

        state.requestNewWindow()
        #expect(opened == 0)
        try await wait(for: 1)
        state.registerWindow(WindowState())
        #expect(opened == 1)
        try await wait(for: 2)
        state.requestNewWindow()
        #expect(opened == 3)
    }

    @Test
    func each_window_keeps_its_own_insights_panel_across_a_restart() {
        // The panel is open or closed per window. The toggle acts on the key
        // window only, and a restore gives each window its own value back.
        let tmp = TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-\(UUID().uuidString).json")
        let projects = TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-projects-\(UUID().uuidString)", isDirectory: true)
        let files = ProjectFileStore(directoryURL: projects)
        let p = Project(name: "p", path: "/tmp", sortOrder: 0)
        let q = Project(name: "q", path: "/tmp/q", sortOrder: 1)

        let writer = TestModel.appState(guiStateStore: GUIStateStore(fileURL: tmp), projectFiles: files)
        addToModel([p, q], writer)
        writer.restoreSelection(projects: [p, q])
        writer.selectProject(p)
        writer.selectProject(q)
        let w1 = WindowState(activeProjectID: p.id)
        let w2 = WindowState(activeProjectID: q.id)
        writer.registerWindow(w1)
        writer.registerWindow(w2)
        writer.noteKeyWindow(w1)
        writer.projectMemoryPanelVisible.toggle()
        #expect(w1.projectMemoryPanelVisible)
        #expect(!w2.projectMemoryPanelVisible, "the toggle acts on the key window only")
        writer.persistState()

        let reader = relaunch(writer, gui: tmp, files: files, legacyPanelVisible: { true })
        reader.restoreSelection(projects: [p, q])
        let first = WindowState()
        reader.registerWindow(first)
        reader.noteKeyWindow(first)
        reader.restoreWindows(adopting: first)
        let second = WindowState()
        reader.registerWindow(second)

        #expect(first.projectMemoryPanelVisible)
        #expect(!second.projectMemoryPanelVisible, "a saved value wins over the retired app-wide one")
        let third = WindowState()
        reader.registerWindow(third)
        #expect(!third.projectMemoryPanelVisible, "a new window opens with the panel closed")
    }

    @Test
    func the_retired_app_wide_panel_value_opens_the_panel_in_windows_with_no_value_once() throws {
        // A file from a build where the panel was one toggle for the app has
        // no per-window value. With that toggle on, each restored window
        // shows the panel; the reader is asked once.
        let tmp = TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-\(UUID().uuidString).json")
        let projects = TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-projects-\(UUID().uuidString)", isDirectory: true)
        let files = ProjectFileStore(directoryURL: projects)
        let p = Project(name: "p", path: "/tmp", sortOrder: 0)

        let writer = TestModel.appState(guiStateStore: GUIStateStore(fileURL: tmp), projectFiles: files)
        addToModel([p], writer)
        writer.restoreSelection(projects: [p])
        writer.selectProject(p)
        let w1 = WindowState(activeProjectID: p.id)
        let w2 = WindowState(activeProjectID: p.id)
        writer.registerWindow(w1)
        writer.registerWindow(w2)
        writer.noteKeyWindow(w1)
        writer.persistState()
        // The file as the app-wide builds wrote it.
        var file = try JSONSerialization.jsonObject(with: Data(contentsOf: tmp)) as? [String: Any] ?? [:]
        var windows = file["windows"] as? [[String: Any]] ?? []
        #expect(windows.count == 2)
        #expect(windows.allSatisfy { $0["projectMemoryPanelVisible"] as? Bool == false }, "each window writes its own value")
        for index in windows.indices {
            windows[index]["projectMemoryPanelVisible"] = nil
        }
        file["windows"] = windows
        try JSONSerialization.data(withJSONObject: file).write(to: tmp)

        var reads = 0
        let reader = relaunch(writer, gui: tmp, files: files, legacyPanelVisible: {
            reads += 1
            return true
        })
        reader.restoreSelection(projects: [p])
        let first = WindowState()
        reader.registerWindow(first)
        reader.noteKeyWindow(first)
        reader.restoreWindows(adopting: first)
        let second = WindowState()
        reader.registerWindow(second)
        #expect(first.projectMemoryPanelVisible)
        #expect(second.projectMemoryPanelVisible)
        #expect(reads == 1)
    }

    @Test
    func the_retired_app_wide_panel_value_is_read_once_and_removed() {
        let preferences = Preferences.shared
        Preferences.defaults.set(true, forKey: "macterm.memory.panelVisible")
        #expect(preferences.takeLegacyProjectMemoryPanelVisible())
        #expect(Preferences.defaults.object(forKey: "macterm.memory.panelVisible") == nil)
        #expect(!preferences.takeLegacyProjectMemoryPanelVisible())
    }

    @Test
    func every_window_reopens_at_its_own_saved_frame() {
        // #496: the frame was left to SwiftUI's autosave, whose key changes
        // every launch, so windows always came back at the default size. It
        // is the window's own snapshot entry now — the first window adopts
        // entry 0's frame, and each restored window its own.
        let tmp = TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-\(UUID().uuidString).json")
        let projects = TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-projects-\(UUID().uuidString)", isDirectory: true)
        let files = ProjectFileStore(directoryURL: projects)
        let p = Project(name: "p", path: "/tmp", sortOrder: 0)
        let firstFrame = "100 200 1400 900 0 0 3008 1662 "
        let secondFrame = "1508 9 1492 1645 0 0 3008 1662 "

        let writer = TestModel.appState(guiStateStore: GUIStateStore(fileURL: tmp), projectFiles: files)
        addToModel([p], writer)
        writer.restoreSelection(projects: [p])
        writer.selectProject(p)
        let w1 = WindowState(activeProjectID: p.id)
        let w2 = WindowState(activeProjectID: p.id)
        w1.frame = firstFrame
        w2.frame = secondFrame
        writer.registerWindow(w1)
        writer.registerWindow(w2)
        writer.persistState()

        let reader = relaunch(writer, gui: tmp, files: files)
        reader.restoreSelection(projects: [p])
        let first = WindowState()
        reader.registerWindow(first)
        reader.noteKeyWindow(first)
        reader.restoreWindows(adopting: first)
        let second = WindowState()
        reader.registerWindow(second)

        #expect(first.frame == firstFrame)
        #expect(second.frame == secondFrame)

        // A window the user opens afterwards has no saved frame to adopt; it
        // opens wherever the scene puts it.
        let opened = WindowState()
        reader.registerWindow(opened)
        #expect(opened.frame == nil)
    }

    @Test
    func a_window_adopted_before_it_registers_keeps_its_saved_sidebar() {
        // #552: the launch task can run `restoreWindows` before the scene's
        // own window attaches. Its registration then looked like a window the
        // user opened, which reset the restored sidebar to the defaults, and
        // it took the pending entry meant for the second restored window.
        let tmp = TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-\(UUID().uuidString).json")
        let projects = TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-projects-\(UUID().uuidString)", isDirectory: true)
        let files = ProjectFileStore(directoryURL: projects)
        let p = Project(name: "p", path: "/tmp", sortOrder: 0)
        let q = Project(name: "q", path: "/tmp/q", sortOrder: 1)

        let writer = TestModel.appState(guiStateStore: GUIStateStore(fileURL: tmp), projectFiles: files)
        addToModel([p, q], writer)
        writer.restoreSelection(projects: [p, q])
        let w1 = WindowState(activeProjectID: p.id, sidebarWidth: 320)
        w1.sidebarVisible = false
        let w2 = WindowState(activeProjectID: q.id, sidebarWidth: 280)
        writer.registerWindow(w1)
        writer.registerWindow(w2)
        writer.persistState()

        let reader = relaunch(writer, gui: tmp, files: files)
        reader.restoreSelection(projects: [p, q])
        let first = WindowState()
        reader.restoreWindows(adopting: first)
        reader.registerWindow(first)
        let second = WindowState()
        reader.registerWindow(second)

        #expect(first.activeProjectID == p.id)
        #expect(first.sidebarWidth == 320)
        #expect(!first.sidebarVisible)
        #expect(second.activeProjectID == q.id, "the second window still gets its own entry")
        #expect(second.sidebarWidth == 280)

        // A window the user opens afterwards still comes up at the defaults.
        let opened = WindowState(sidebarWidth: 333)
        reader.registerWindow(opened)
        #expect(opened.sidebarWidth == Preferences.defaultSidebarWidth)
    }

    /// A store with one project and one saved window on it, and a fresh
    /// `AppState` that has read it back — the launch, up to `restoreWindows`.
    private func relaunchWithOneSavedWindow() -> (AppState, Project) {
        let tmp = TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-\(UUID().uuidString).json")
        let projects = TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-projects-\(UUID().uuidString)", isDirectory: true)
        let files = ProjectFileStore(directoryURL: projects)
        let p = Project(name: "p", path: "/tmp", sortOrder: 0)

        let writer = TestModel.appState(guiStateStore: GUIStateStore(fileURL: tmp), projectFiles: files)
        addToModel([p], writer)
        writer.restoreSelection(projects: [p])
        writer.selectProject(p)
        writer.registerWindow(WindowState(activeProjectID: p.id))
        writer.persistState()

        let reader = relaunch(writer, gui: tmp, files: files)
        reader.restoreSelection(projects: [p])
        return (reader, p)
    }

    @Test
    func a_window_adopted_before_it_registers_keeps_the_panes_it_draws() throws {
        // The launch task gives the scene's window its project before the
        // window attaches, and the window draws its tab in that gap.
        // Registration must keep the panes and make no second client.
        let (state, project) = relaunchWithOneSavedWindow()
        let first = WindowState()
        state.restoreWindows(adopting: first)

        let before = try #require(state.selectedTab(for: project.id, in: first))
        let pane = try #require(before.splitRoot.allPanes().first)
        let surface = SurfaceRegistry.shared.surface(for: pane, in: .window(first.id))

        state.registerWindow(first)
        let after = try #require(state.selectedTab(for: project.id, in: first))
        #expect(after === before, "registration keeps the panes the window already draws")
        #expect(SurfaceRegistry.shared.surface(for: pane, in: .window(first.id)) === surface)
        #expect(SurfaceRegistry.shared.surfaces(of: pane).count == 1)
    }

    @Test
    func a_registered_window_and_an_adopted_window_show_the_same_tab() {
        let (state, project) = relaunchWithOneSavedWindow()
        let registered = WindowState(activeProjectID: project.id)
        state.registerWindow(registered)
        let first = WindowState()
        state.restoreWindows(adopting: first)

        let tab = state.selectedTab(for: project.id, in: registered)
        #expect(tab != nil)
        #expect(state.selectedTab(for: project.id, in: first) === tab)
    }

    @Test
    func each_window_keeps_its_open_project_sections_across_a_relaunch() {
        // The sections were view state, rebuilt empty at every launch: every
        // project but the active one came back closed. A closed active
        // project must stay closed too, although activation opens it.
        let tmp = TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-\(UUID().uuidString).json")
        let projects = TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-projects-\(UUID().uuidString)", isDirectory: true)
        let files = ProjectFileStore(directoryURL: projects)
        let p = Project(name: "p", path: "/tmp", sortOrder: 0)
        let q = Project(name: "q", path: "/tmp/q", sortOrder: 1)
        let r = Project(name: "r", path: "/tmp/r", sortOrder: 2)

        let writer = TestModel.appState(guiStateStore: GUIStateStore(fileURL: tmp), projectFiles: files)
        addToModel([p, q, r], writer)
        writer.restoreSelection(projects: [p, q, r])
        let w1 = WindowState(activeProjectID: p.id)
        w1.expandedRows = [q.id, r.id]
        let w2 = WindowState(activeProjectID: q.id)
        w2.expandedRows = [q.id, p.id]
        writer.registerWindow(w1)
        writer.registerWindow(w2)
        writer.persistState()

        let reader = relaunch(writer, gui: tmp, files: files)
        reader.restoreSelection(projects: [p, q, r])
        let first = WindowState()
        reader.restoreWindows(adopting: first)
        reader.registerWindow(first)
        let second = WindowState()
        reader.registerWindow(second)

        #expect(first.activeProjectID == p.id)
        #expect(first.expandedRows == [q.id, r.id], "the closed active project stays closed")
        #expect(second.expandedRows == [q.id, p.id])

        // A window the user opens afterwards opens only its active project.
        let opened = WindowState()
        reader.registerWindow(opened)
        #expect(opened.expandedRows == Set([opened.activeProjectID].compactMap(\.self)))
    }

    @Test
    func activating_a_project_opens_its_section_and_removing_it_forgets_it() {
        let state = makeAppState()
        let p = Project(name: "p", path: "/tmp", sortOrder: 0)
        let q = Project(name: "q", path: "/tmp/q", sortOrder: 1)
        addToModel([p, q], state)
        state.restoreSelection(projects: [p, q])
        let window = WindowState(activeProjectID: p.id)
        state.registerWindow(window)
        #expect(window.expandedRows == [p.id])

        window.expandedRows.remove(p.id)
        window.activeProjectID = q.id
        #expect(window.expandedRows == [q.id], "only a change of project opens a section")

        state.removeProject(q.id)
        #expect(!window.expandedRows.contains(q.id))
    }

    @Test
    func a_snapshot_saved_before_sections_were_persisted_opens_the_active_project() throws {
        let json = #"{"activeProjectID":null,"sidebarWidth":200,"isKey":true}"#
        let snapshot = try JSONDecoder().decode(WindowSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.expandedProjectIDs == nil)
    }

    @Test
    func a_snapshot_saved_before_frames_were_persisted_still_restores() throws {
        // `frame` is optional, so a v6 file written by an older build decodes
        // and its windows open at the default size.
        let json = #"{"activeProjectID":null,"sidebarWidth":200,"isKey":true}"#
        let snapshot = try JSONDecoder().decode(WindowSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.frame == nil)
        #expect(snapshot.sidebarWidth == 200)
    }

    @Test
    func a_window_the_user_opens_comes_up_at_the_default_sidebar_state() {
        // Not at whatever was last dragged in some other (possibly since
        // closed) window, and never collapsed.
        let previous = Preferences.shared.sidebarWidth
        defer { Preferences.shared.sidebarWidth = previous }
        Preferences.shared.sidebarWidth = 333
        let state = makeAppState()
        let project = Project(name: "p", path: "/tmp", sortOrder: 0)
        addToModel([project], state)
        state.restoreSelection(projects: [project])
        let first = WindowState()
        state.registerWindow(first)
        state.noteKeyWindow(first)
        state.restoreWindows(adopting: first)
        #expect(state.hasRestoredWindows)

        let opened = WindowState()
        opened.sidebarVisible = false
        state.registerWindow(opened)

        #expect(opened.sidebarWidth == Preferences.defaultSidebarWidth)
        #expect(opened.sidebarVisible)
    }

    @Test
    func becoming_key_claims_leadership_for_every_pane_of_the_windows_tab() throws {
        // Leadership is per tab, driven by the key window: fronting the other
        // window must hand the pty to all of its panes at once, without a
        // click in each.
        let state = makeAppState()
        let session = FakeSessionLeads(state)
        let (project, ws) = try seedProject(state, tabs: 1)
        let tab = try #require(ws.activeTab)
        let source = try #require(tab.splitRoot.allPanes().first)
        _ = try #require(state.splitPane(
            source.id, direction: .horizontal, projectID: project.id, projectDirectory: "/tmp"
        ))
        let a = WindowState(activeProjectID: project.id)
        let b = WindowState(activeProjectID: project.id)
        state.registerWindow(a)
        state.registerWindow(b)
        state.noteKeyWindow(a)
        let panes = tab.splitRoot.allPanes()
        for pane in panes {
            session.attach([
                SurfaceRegistry.shared.surface(for: pane, in: .window(a.id)),
                SurfaceRegistry.shared.surface(for: pane, in: .window(b.id)),
            ])
        }
        session.claimed = []

        state.noteKeyWindow(b)
        #expect(Set(session.claimed) == Set(panes.map { SurfaceRegistry.shared.surface(for: $0, in: .window(b.id)).id }))
        #expect(state.nonLeaderPaneIDs(in: tab, window: a.id) == Set(panes.map(\.id)))
        #expect(state.nonLeaderPaneIDs(in: tab, window: b.id).isEmpty)

        session.claimed = []
        state.noteKeyWindow(a)
        #expect(Set(session.claimed) == Set(panes.map { SurfaceRegistry.shared.surface(for: $0, in: .window(a.id)).id }))
        #expect(state.nonLeaderPaneIDs(in: tab, window: a.id).isEmpty)
    }

    @Test
    func the_first_remaining_window_becomes_key_when_the_key_window_closes() {
        // AppKit reports the new key window only while the app is active; a
        // headless harness never sees it, and every window read as unfocused.
        let state = makeAppState()
        let a = WindowState()
        let b = WindowState()
        state.registerWindow(a)
        state.registerWindow(b)
        state.noteKeyWindow(b)

        state.unregisterWindow(b)

        #expect(state.keyWindowID == a.id)
    }

    @Test
    func a_window_keeps_its_tab_when_the_key_window_switches_tabs() throws {
        // A window with no record of its own used to fall back to the
        // project's active tab — the KEY window's — and so followed every
        // tab switch made in the other window, rebuilding its mirror each time.
        let state = makeAppState()
        let (project, ws) = try seedProject(state, tabs: 2)
        let a = WindowState(activeProjectID: project.id)
        let b = WindowState(activeProjectID: project.id)
        state.registerWindow(a)
        state.registerWindow(b)
        state.noteKeyWindow(a)
        let shown = try #require(state.selectedTab(for: project.id, in: b))
        let other = try #require(ws.tabs.first { $0.id != shown.id })

        state.selectTab(other.id, projectID: project.id)

        #expect(state.selectedTab(for: project.id, in: a)?.id == other.id)
        #expect(state.selectedTab(for: project.id, in: b)?.id == shown.id, "b stays where it was")
    }

    @Test
    func a_lead_for_a_client_outside_the_key_window_makes_the_key_window_claim() throws {
        // The session makes the next client lead when the leader leaves, and
        // that client can be in a window that is not key. The key window's
        // surfaces claim again, as on any key change.
        let state = makeAppState()
        let session = FakeSessionLeads(state)
        let (project, ws) = try seedProject(state, tabs: 1)
        let pane = try #require(ws.activeTab?.splitRoot.allPanes().first)
        let a = WindowState(activeProjectID: project.id)
        let b = WindowState(activeProjectID: project.id)
        state.registerWindow(a)
        state.registerWindow(b)
        state.noteKeyWindow(a)
        let forA = SurfaceRegistry.shared.surface(for: pane, in: .window(a.id))
        let forB = SurfaceRegistry.shared.surface(for: pane, in: .window(b.id))
        session.attach([forB, forA])
        session.claimed = []

        state.claimLeadershipForKeyWindow()

        #expect(session.claimed == [forA.id])
        #expect(forA.isLeader)
        #expect(!forB.isLeader)
    }

    @Test
    func a_remote_tabs_back_window_claims_when_it_becomes_key() throws {
        // Two windows on one tab of a remote project. The window that comes
        // to the front claims at once: one click, with no click in a pane.
        // The rule has no remote exception (before #830 it had one).
        let state = makeAppState()
        let session = FakeSessionLeads(state)
        let (project, ws) = try seedProject(state, tabs: 1, path: "me@devbox:~/dev/api")
        let pane = try #require(ws.activeTab?.splitRoot.allPanes().first)
        #expect(pane.isRemote)
        let a = WindowState(activeProjectID: project.id)
        let b = WindowState(activeProjectID: project.id)
        state.registerWindow(a)
        state.registerWindow(b)
        state.noteKeyWindow(a)
        let forA = SurfaceRegistry.shared.surface(for: pane, in: .window(a.id))
        let forB = SurfaceRegistry.shared.surface(for: pane, in: .window(b.id))
        session.attach([forA, forB])
        session.claimed = []

        state.noteKeyWindow(b)

        #expect(session.claimed == [forB.id])
        #expect(forB.isLeader)
        #expect(!forA.isLeader)
        #expect(state.isLedFromAnotherWindow(pane, window: a.id))
    }

    /// At a launch, the first window can show the project that was active
    /// before it gets its own. It keeps the surface of that pane.
    @Test
    func a_window_that_shows_another_tab_now_does_not_hold_the_pane() throws {
        let state = makeAppState()
        let (project, ws) = try seedProject(state, tabs: 1)
        let (own, _) = try seedProject(state, tabs: 1)
        let pane = try #require(ws.activeTab?.splitRoot.allPanes().first)
        let first = WindowState(activeProjectID: project.id)
        let second = WindowState(activeProjectID: project.id)
        state.registerWindow(first)
        state.noteKeyWindow(first)
        #expect(SurfaceRegistry.shared.surface(for: pane, in: .window(first.id)).isLeader)
        state.registerWindow(second)
        #expect(state.isLedFromAnotherWindow(pane, window: second.id))

        state.selectProject(own.id, in: first)

        #expect(SurfaceRegistry.shared.existingSurface(for: pane, in: .window(first.id)) != nil)
        #expect(!state.isLedFromAnotherWindow(pane, window: second.id))
    }

    @Test
    func the_first_lead_after_an_attach_makes_the_key_window_claim() async throws {
        // A claim that went out while the channel was down is lost. The first
        // `lead` of the new attach posts `.terminalSessionLead`, and the
        // observer lets the key window claim again.
        let state = makeAppState()
        let session = FakeSessionLeads(state)
        let (project, ws) = try seedProject(state, tabs: 1)
        let pane = try #require(ws.activeTab?.splitRoot.allPanes().first)
        let a = WindowState(activeProjectID: project.id)
        let b = WindowState(activeProjectID: project.id)
        state.registerWindow(a)
        state.registerWindow(b)
        let forA = SurfaceRegistry.shared.surface(for: pane, in: .window(a.id))
        let forB = SurfaceRegistry.shared.surface(for: pane, in: .window(b.id))
        forB.receiveLead(true)
        state.noteKeyWindow(a)
        session.claimed = []

        forA.receiveLead(nil)
        forA.receiveLead(false)

        let deadline = Date().addingTimeInterval(5)
        while session.claimed.isEmpty, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(session.claimed.contains(forA.id))
        #expect(forA.isLeader)
    }

    @Test
    func a_surface_that_gets_its_size_in_the_key_windows_tab_claims_leadership() throws {
        // The claim on key change is refused until the surface has a size;
        // the surface-sized report sends it again.
        let state = makeAppState()
        let session = FakeSessionLeads(state)
        session.deliverable = false
        let (project, ws) = try seedProject(state, tabs: 1)
        let pane = try #require(ws.activeTab?.splitRoot.allPanes().first)
        let a = WindowState(activeProjectID: project.id)
        let b = WindowState(activeProjectID: project.id)
        state.registerWindow(a)
        state.registerWindow(b)
        let forA = SurfaceRegistry.shared.surface(for: pane, in: .window(a.id))
        let forB = SurfaceRegistry.shared.surface(for: pane, in: .window(b.id))
        session.attach([forA, forB])
        state.noteKeyWindow(b)
        #expect(session.claimed.isEmpty)

        session.deliverable = true
        state.claimLeadershipForKeyWindow()

        #expect(session.claimed == [forB.id])
        #expect(forB.isLeader)
    }

    /// A client that the model does not know of (a `zmx _internal connect` from
    /// another terminal) can lead. The session says so, and the key window's
    /// pane claims on its next size or key change.
    @Test
    func the_key_windows_pane_claims_back_from_a_client_outside_the_model() throws {
        let state = makeAppState()
        let session = FakeSessionLeads(state)
        let (project, ws) = try seedProject(state, tabs: 1)
        let pane = try #require(ws.activeTab?.splitRoot.allPanes().first)
        let a = WindowState(activeProjectID: project.id)
        state.registerWindow(a)
        let surface = SurfaceRegistry.shared.surface(for: pane, in: .window(a.id))
        surface.receiveLead(false)
        #expect(state.clients(of: pane.session).count == 1)

        state.noteKeyWindow(a)

        #expect(session.claimed == [surface.id])
        #expect(state.isLeader(pane))
    }

    /// The back window of two on one tab hides its tab: the key window leads
    /// every pane, so the panes here would show at the other window's size.
    @Test
    func a_pane_that_another_window_leads_is_led_from_another_window() throws {
        let state = makeAppState()
        let session = FakeSessionLeads(state)
        let (project, ws) = try seedProject(state, tabs: 1)
        let pane = try #require(ws.activeTab?.splitRoot.allPanes().first)
        let a = WindowState(activeProjectID: project.id)
        let b = WindowState(activeProjectID: project.id)
        state.registerWindow(a)
        state.registerWindow(b)
        state.noteKeyWindow(a)
        session.attach([
            SurfaceRegistry.shared.surface(for: pane, in: .window(a.id)),
            SurfaceRegistry.shared.surface(for: pane, in: .window(b.id)),
        ])

        state.noteKeyWindow(b)

        #expect(state.isLedFromAnotherWindow(pane, window: a.id))
        #expect(!state.isLedFromAnotherWindow(pane, window: b.id))
    }

    /// One pane of a split that another window leads is enough: that pane
    /// would show at the wrong size.
    @Test
    func one_pane_led_from_another_window_is_enough() throws {
        let state = makeAppState()
        _ = FakeSessionLeads(state)
        let (project, ws) = try seedProject(state, tabs: 1)
        let tab = try #require(ws.activeTab)
        let source = try #require(tab.splitRoot.allPanes().first)
        _ = try #require(state.splitPane(
            source.id, direction: .horizontal, projectID: project.id, projectDirectory: "/tmp"
        ))
        let a = WindowState(activeProjectID: project.id)
        let b = WindowState(activeProjectID: project.id)
        state.registerWindow(a)
        state.registerWindow(b)
        let panes = tab.splitRoot.allPanes()
        SurfaceRegistry.shared.surface(for: panes[0], in: .window(a.id)).receiveLead(false)
        SurfaceRegistry.shared.surface(for: panes[0], in: .window(b.id)).receiveLead(true)

        #expect(panes.filter { state.isLedFromAnotherWindow($0, window: a.id) }.map(\.id) == [panes[0].id])
    }

    /// A client outside Macterm is not another window: the pane only blurs.
    @Test
    func a_lead_outside_the_other_windows_is_not_led_from_another_window() throws {
        let state = makeAppState()
        let (project, ws) = try seedProject(state, tabs: 1)
        let pane = try #require(ws.activeTab?.splitRoot.allPanes().first)
        let a = WindowState(activeProjectID: project.id)
        state.registerWindow(a)
        SurfaceRegistry.shared.surface(for: pane, in: .window(a.id)).receiveLead(false)
        #expect(!state.isLedFromAnotherWindow(pane, window: a.id))
    }

    /// A pane that comes up in a window that is NOT key claims nothing on
    /// its own: leadership follows the key window's tab.
    @Test
    func a_pane_in_a_background_window_does_not_claim() throws {
        let state = makeAppState()
        let session = FakeSessionLeads(state)
        let (project, ws) = try seedProject(state, tabs: 2)
        let a = WindowState(activeProjectID: project.id)
        let b = WindowState(activeProjectID: project.id)
        state.registerWindow(a)
        state.registerWindow(b)
        state.noteKeyWindow(a)
        state.selectTab(ws.tabs[0].id, projectID: project.id)
        state.selectTab(ws.tabs[1].id, projectID: project.id, in: b)
        let background = try #require(ws.tabs[1].splitRoot.allPanes().first)
        let surface = SurfaceRegistry.shared.surface(for: background, in: .window(b.id))
        surface.receiveLead(false)
        session.claimed = []

        state.claimLeadershipForKeyWindow()

        #expect(!session.claimed.contains(surface.id))
    }

    @Test
    func one_window_state_per_nswindow() {
        // SwiftUI instantiates a view — and its @State — more than once per
        // real window, so two instances each proposed their own WindowState
        // and the app grew a phantom window on every launch. The NSWindow is
        // the only thing that is genuinely one-per-window.
        let state = makeAppState()
        let nsWindow = NSWindow()
        let first = WindowState()
        let second = WindowState()

        let a = state.canonicalWindowState(for: nsWindow, proposed: first)
        let b = state.canonicalWindowState(for: nsWindow, proposed: second)

        #expect(a === first)
        #expect(b === first)
        #expect(state.windows.count == 1)

        state.forgetWindowState(for: nsWindow)
        #expect(state.windows.isEmpty)
    }

    @Test
    func distinct_nswindows_get_distinct_states() {
        let state = makeAppState()
        let one = NSWindow()
        let two = NSWindow()

        let a = state.canonicalWindowState(for: one, proposed: WindowState())
        let b = state.canonicalWindowState(for: two, proposed: WindowState())

        #expect(a !== b)
        #expect(state.windows.count == 2)
    }

    @Test
    func a_window_on_the_pinned_project_follows_its_active_tab() throws {
        // Cmd+T on a pinned tab created the tab and the sidebar selected it,
        // but the window kept rendering the old one: a per-window record for
        // the sentinel (seeded by the restore paths) was read by
        // `selectedTab` while nothing maintained it — the selection hook,
        // reconcile and align all skip the pinned project.
        let state = makeAppState()
        state.sessionClient = .noop
        state.incubatePane = { _ in }
        _ = try seedProject(state, tabs: 1)
        let pinnedID = try #require(state.ensurePinnedProject())
        // Through AppState so the tabs get pinned records (selection is
        // record-aware), as Cmd+T's `createTab` does.
        let first = try #require(state.createTab(projectID: pinnedID, projectPath: "/tmp"))
        let window = WindowState(activeProjectID: pinnedID)
        state.registerWindow(window)
        state.noteKeyWindow(window)
        window.activeTabIDs[pinnedID] = first

        let created = try #require(state.createTab(projectID: pinnedID, projectPath: "/tmp"))

        #expect(state.selectedTab(for: pinnedID, in: window)?.id == created)
        state.selectTab(first, projectID: pinnedID, in: window)
        #expect(state.selectedTab(for: pinnedID, in: window)?.id == first)
    }

    @Test
    func restoring_a_window_on_the_pinned_project_records_no_tab_for_it() async throws {
        // The pinned selection is the server's active tab of the pinned
        // project; the window snapshot's copy of it must not become a stale
        // per-window record.
        let tmp = TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-\(UUID().uuidString).json")
        let projects = TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-projects-\(UUID().uuidString)", isDirectory: true)
        let files = ProjectFileStore(directoryURL: projects)
        let p = Project(name: "p", path: "/tmp", sortOrder: 0)

        let writer = TestModel.appState(guiStateStore: GUIStateStore(fileURL: tmp), projectFiles: files)
        writer.sessionClient = .noop
        writer.incubatePane = { _ in }
        addToModel([p], writer)
        writer.restoreSelection(projects: [p])
        writer.selectProject(p)
        let pinnedID = try #require(writer.ensurePinnedProject())
        let firstPinned = try #require(writer.createTab(projectID: pinnedID, projectPath: "/tmp"))
        _ = try #require(writer.createTab(projectID: pinnedID, projectPath: "/tmp"))
        writer.selectTab(firstPinned, projectID: pinnedID)
        let w = WindowState(activeProjectID: pinnedID)
        writer.registerWindow(w)
        writer.noteKeyWindow(w)
        writer.persistState()

        let reader = relaunch(writer, gui: tmp, files: files)
        reader.sessionClient = .noop
        reader.incubatePane = { _ in }
        reader.restoreSelection(projects: [p])
        await reader.materializeRestoredPinnedTabs()
        let restored = WindowState()
        reader.registerWindow(restored)
        reader.noteKeyWindow(restored)
        reader.restoreWindows(adopting: restored)

        #expect(restored.activeProjectID == pinnedID)
        #expect(restored.activeTabIDs[pinnedID] == nil)
        let pinned = try #require(reader.liveTabs[pinnedID])
        #expect(pinned.tabs.count == 2)
        #expect(reader.selectedTab(for: pinnedID, in: restored)?.id == pinned.activeTabID)

        let created = try #require(reader.createTab(projectID: pinnedID, projectPath: "/tmp"))
        #expect(reader.selectedTab(for: pinnedID, in: restored)?.id == created)
    }

    // MARK: - Project screen (0362)

    /// A project with two tabs in a key window, the second tab shown. A
    /// project selection warms the other tab, so no real surface is made in
    /// the test host.
    private func keyWindowOnTwoTabs(_ state: AppState) throws -> (Project, LiveTabs, WindowState) {
        state.incubatePane = { _ in }
        let (project, ws) = try seedProject(state, tabs: 2)
        let window = WindowState(activeProjectID: project.id)
        state.registerWindow(window)
        state.noteKeyWindow(window)
        state.selectTab(ws.tabs[1].id, projectID: project.id, in: window)
        return (project, ws, window)
    }

    @Test
    func a_project_row_shows_the_project_screen_also_when_the_project_has_tabs() throws {
        let state = makeAppState()
        let (project, ws, window) = try keyWindowOnTwoTabs(state)

        state.showProjectScreen(project, in: window)

        #expect(window.showsProjectScreen)
        #expect(state.selectedTab(for: project.id, in: window) == nil, "the window shows no tab")
        #expect(state.keyWindowShowsProjectScreen)
        #expect(ws.activeTabID == ws.tabs[1].id, "the project keeps the tab that the screen replaced")
        #expect(ws.tabs.count == 2, "the tabs stay")
    }

    /// The palette row of `project`, run as the palette runs it.
    private func runPaletteRow(of project: Project, in state: AppState) throws {
        let store = TestModel.projectStore(state)
        let item = try #require(ProjectSource().items(
            query: project.name,
            context: PaletteContext(appState: state, projectStore: store)
        ).first)
        item.action()
    }

    @Test
    func a_palette_project_row_shows_the_last_tab_of_the_project() throws {
        let state = makeAppState()
        let (project, ws, window) = try keyWindowOnTwoTabs(state)
        let other = TestModel.project(state, name: "q", select: false)
        state.selectProject(other, in: window)
        // The project's active tab moves while the window is away, so the
        // window's own record and the project disagree.
        state.writer.tabSelect(ws.tabs[0].id, in: project.id)

        try runPaletteRow(of: project, in: state)

        #expect(window.activeProjectID == project.id)
        #expect(!window.showsProjectScreen)
        #expect(state.selectedTab(for: project.id, in: window) === ws.tabs[1], "the tab the window last showed")
    }

    @Test
    func a_palette_project_row_ends_the_project_screen_of_the_same_project() throws {
        let state = makeAppState()
        let (project, ws, window) = try keyWindowOnTwoTabs(state)
        state.showProjectScreen(project, in: window)

        try runPaletteRow(of: project, in: state)

        #expect(!window.showsProjectScreen)
        #expect(state.selectedTab(for: project.id, in: window) === ws.tabs[1])
    }

    @Test
    func a_palette_project_row_shows_the_project_screen_of_a_project_with_no_tabs() throws {
        let state = makeAppState()
        let (project, ws, window) = try keyWindowOnTwoTabs(state)
        for tab in ws.tabs {
            state.closeTab(tab.id, projectID: project.id)
        }
        #expect(ws.tabs.isEmpty)
        let other = TestModel.project(state, name: "q", select: false)
        state.selectProject(other, in: window)

        try runPaletteRow(of: project, in: state)

        #expect(window.activeProjectID == project.id)
        #expect(state.selectedTab(for: project.id, in: window) == nil, "the window shows EmptyProjectView")
        #expect(ws.tabs.isEmpty, "the palette makes no tab")
    }

    @Test
    func a_sidebar_project_row_still_shows_the_project_screen_after_a_palette_switch() throws {
        let state = makeAppState()
        let (project, _, window) = try keyWindowOnTwoTabs(state)
        try runPaletteRow(of: project, in: state)

        state.showProjectScreen(project, in: window)

        #expect(window.showsProjectScreen)
        #expect(state.selectedTab(for: project.id, in: window) == nil)
    }

    @Test
    func tab_and_pane_commands_do_nothing_on_the_project_screen() throws {
        let state = makeAppState()
        let (project, _, window) = try keyWindowOnTwoTabs(state)
        let ctx = AppCommandContext(
            appState: state,
            projectStore: TestModel.projectStore(state)
        )
        #expect(AppCommand.closeTab.action(in: ctx) != nil)

        state.showProjectScreen(project, in: window)

        #expect(AppCommand.closeTab.action(in: ctx) == nil, "no hidden tab closes")
        #expect(AppCommand.closePane.action(in: ctx) == nil)
        #expect(AppCommand.splitRight.action(in: ctx) == nil)
        #expect(AppCommand.newTab.action(in: ctx) != nil, "New Tab still works")
        #expect(AppCommand.recentTab.action(in: ctx) != nil)
    }

    @Test
    func selecting_a_tab_ends_the_project_screen() throws {
        let state = makeAppState()
        let (project, ws, window) = try keyWindowOnTwoTabs(state)
        state.showProjectScreen(project, in: window)

        state.selectTab(ws.tabs[0].id, projectID: project.id)

        #expect(!window.showsProjectScreen)
        #expect(state.selectedTab(for: project.id, in: window) === ws.tabs[0])
    }

    @Test
    func selecting_the_tab_that_the_screen_replaced_ends_the_project_screen() throws {
        let state = makeAppState()
        let (project, ws, window) = try keyWindowOnTwoTabs(state)
        state.showProjectScreen(project, in: window)

        state.selectTab(ws.tabs[1].id, projectID: project.id, in: window)

        #expect(!window.showsProjectScreen)
        #expect(state.selectedTab(for: project.id, in: window) === ws.tabs[1])
    }

    @Test
    func a_new_tab_ends_the_project_screen_and_a_background_new_tab_does_not() throws {
        let state = makeAppState()
        let (project, ws, window) = try keyWindowOnTwoTabs(state)
        state.showProjectScreen(project, in: window)

        _ = try #require(state.createTab(projectID: project.id, projectPath: "/tmp", focus: false))
        #expect(window.showsProjectScreen, "tab new --no-focus leaves the screen")

        let id = try #require(state.createTab(projectID: project.id, projectPath: "/tmp"))
        #expect(!window.showsProjectScreen)
        #expect(state.selectedTab(for: project.id, in: window)?.id == id)
        #expect(ws.activeTabID == id)
    }

    @Test
    func another_project_clears_the_project_screen() throws {
        let state = makeAppState()
        let (project, _, window) = try keyWindowOnTwoTabs(state)
        state.showProjectScreen(project, in: window)
        let other = TestModel.project(state, name: "q", select: false)

        state.selectProject(other, in: window)

        #expect(window.activeProjectID == other.id)
        #expect(!window.showsProjectScreen, "a window that moves to a project for another reason shows a tab")
    }

    @Test
    func next_project_back_to_a_project_shows_the_tab_the_screen_replaced() throws {
        let state = makeAppState()
        let (project, ws, window) = try keyWindowOnTwoTabs(state)
        state.showProjectScreen(project, in: window)
        let other = TestModel.project(state, name: "q", select: false)
        state.selectProject(other, in: window)

        state.selectProject(project, in: window)

        #expect(!window.showsProjectScreen)
        #expect(state.selectedTab(for: project.id, in: window) === ws.tabs[1])
        #expect(ws.activeTabID == ws.tabs[1].id)
    }

    @Test
    func the_project_screen_of_a_background_window_leaves_the_key_windows_tab() throws {
        let state = makeAppState()
        let (project, ws, key) = try keyWindowOnTwoTabs(state)
        let other = WindowState(activeProjectID: project.id)
        state.registerWindow(other)

        state.showProjectScreen(project, in: other)

        #expect(other.showsProjectScreen)
        #expect(!state.keyWindowShowsProjectScreen)
        #expect(state.selectedTab(for: project.id, in: other) == nil)
        #expect(state.selectedTab(for: project.id, in: key) === ws.tabs[1])

        state.selectTab(ws.tabs[0].id, projectID: project.id, in: other)
        #expect(!other.showsProjectScreen)
        #expect(state.selectedTab(for: project.id, in: other) === ws.tabs[0])
    }

    @Test
    func recent_tab_from_the_project_screen_shows_the_tab_the_screen_replaced() throws {
        let state = makeAppState()
        let (project, ws, window) = try keyWindowOnTwoTabs(state)
        state.showProjectScreen(project, in: window)

        state.cycleRecentTab(projectID: project.id)

        #expect(!window.showsProjectScreen)
        #expect(state.selectedTab(for: project.id, in: window) === ws.tabs[1])
    }

    @Test
    func a_new_window_opens_on_the_project_screen_the_key_window_shows() throws {
        let state = makeAppState()
        let (project, _, window) = try keyWindowOnTwoTabs(state)
        state.showProjectScreen(project, in: window)

        let other = WindowState()
        state.registerWindow(other)

        #expect(other.activeProjectID == project.id)
        #expect(other.showsProjectScreen)
    }

    @Test
    func the_project_screen_and_the_tab_behind_it_survive_a_relaunch() throws {
        let tmp = TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-\(UUID().uuidString).json")
        let projects = TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-projects-\(UUID().uuidString)", isDirectory: true)
        let files = ProjectFileStore(directoryURL: projects)
        let writer = TestModel.appState(guiStateStore: GUIStateStore(fileURL: tmp), projectFiles: files)
        let (project, ws, window) = try keyWindowOnTwoTabs(writer)
        let behind = ws.tabs[1].id
        writer.showProjectScreen(project, in: window)
        writer.persistState()

        let reader = relaunch(writer, gui: tmp, files: files)
        reader.incubatePane = { _ in }
        reader.restoreSelection(projects: [project])
        let first = WindowState()
        reader.restoreWindows(adopting: first)
        reader.registerWindow(first)
        reader.noteKeyWindow(first)

        #expect(first.activeProjectID == project.id)
        #expect(first.showsProjectScreen)
        #expect(reader.selectedTab(for: project.id, in: first) == nil)
        #expect(reader.liveTabs[project.id]?.activeTabID == behind)

        reader.cycleRecentTab(projectID: project.id)
        #expect(reader.selectedTab(for: project.id, in: first)?.id == behind)
    }

    /// The tab behind the project screen gets its view off-screen, as the
    /// project's other tabs do, so its row has a hover card (issue 1296).
    @Test(arguments: [false, true])
    func the_tab_behind_the_project_screen_gets_its_view_off_screen(fromAnotherProject: Bool) throws {
        let state = makeAppState()
        state.incubatePane = { _ in }
        let (project, ws, window) = try keyWindowOnTwoTabs(state)
        let behind = try #require(ws.tabs[1].focusedPane)
        if fromAnotherProject {
            let other = Project(name: "other", path: "/tmp/other", sortOrder: 1)
            addToModel([other], state)
            state.selectProject(other, in: window)
        }
        var warmed: [UUID] = []
        state.incubatePane = { warmed.append($0.id) }

        state.showProjectScreen(project, in: window)
        #expect(warmed.contains(behind.id))
    }

    /// The first tab of a project that was only added starts when a window
    /// shows the project screen, not before.
    @Test(arguments: ["/tmp", "host:~/repo"])
    func the_project_screen_starts_the_one_tab_of_a_project_that_was_only_added(path: String) throws {
        let state = makeAppState()
        let (_, _, window) = try keyWindowOnTwoTabs(state)
        var warmed: [UUID] = []
        state.incubatePane = { warmed.append($0.id) }
        let added = Project(name: "added", path: path, sortOrder: 1)
        addToModel([added], state)
        #expect(warmed.isEmpty)

        state.showProjectScreen(added, in: window)
        #expect(warmed == state.model.tabs(of: added.id).flatMap { $0.splitRoot.allPanes().map(\.id) })
        #expect(warmed.count == 1)
    }

    /// A later window that comes with the project screen (a restore) warms
    /// its tab when it becomes key. A pane that has its view is left alone.
    @Test
    func a_window_that_becomes_key_on_the_project_screen_warms_its_tab_once() throws {
        let state = makeAppState()
        let (_, _, window) = try keyWindowOnTwoTabs(state)
        let other = Project(name: "other", path: "/tmp/other", sortOrder: 1)
        addToModel([other], state)
        let pane = try #require(state.model.activeTab(of: other.id)?.focusedPane)
        var warmed: [UUID] = []
        state.incubatePane = {
            warmed.append($0.id)
            _ = SurfaceRegistry.shared.ensureView(of: $0)
        }
        let second = WindowState(activeProjectID: other.id)
        second.showsProjectScreen = true
        state.registerWindow(second)
        #expect(warmed.isEmpty)

        state.noteKeyWindow(second)
        #expect(warmed == [pane.id])
        state.noteKeyWindow(window)
        state.noteKeyWindow(second)
        #expect(warmed == [pane.id])
    }

    /// A tab that a window draws starts there at its real size, never in the
    /// incubator: no project screen, or another window that shows the tab.
    @Test
    func a_tab_that_a_window_draws_is_not_warmed_for_the_project_screen() throws {
        let state = makeAppState()
        state.incubatePane = { _ in }
        let (project, ws, window) = try keyWindowOnTwoTabs(state)
        let shown = try #require(ws.tabs[1].focusedPane)
        var warmed: [UUID] = []
        state.incubatePane = { warmed.append($0.id) }

        state.selectProject(project, in: window)
        #expect(!warmed.contains(shown.id))

        let other = WindowState(activeProjectID: project.id)
        state.registerWindow(other)
        #expect(state.selectedTab(for: project.id, in: other) === ws.tabs[1])
        state.showProjectScreen(project, in: window)
        #expect(!warmed.contains(shown.id))
    }

    /// The restore learns of the project screen only with the window, after
    /// `restoreSelection` warmed the other tabs.
    @Test(arguments: [false, true])
    func a_relaunch_warms_the_active_tab_only_behind_the_project_screen(onProjectScreen: Bool) throws {
        let tmp = TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-\(UUID().uuidString).json")
        let projects = TestRunFolder.url
            .appendingPathComponent("macterm-window-tests-projects-\(UUID().uuidString)", isDirectory: true)
        let files = ProjectFileStore(directoryURL: projects)
        let writer = TestModel.appState(guiStateStore: GUIStateStore(fileURL: tmp), projectFiles: files)
        writer.incubatePane = { _ in }
        let (project, ws, window) = try keyWindowOnTwoTabs(writer)
        let active = try #require(ws.tabs[1].focusedPane)
        if onProjectScreen { writer.showProjectScreen(project, in: window) }
        writer.persistState()

        let reader = relaunch(writer, gui: tmp, files: files)
        var warmed: [UUID] = []
        reader.incubatePane = { warmed.append($0.id) }
        reader.restoreSelection(projects: [project])
        #expect(!warmed.contains(active.id))
        let first = WindowState()
        reader.restoreWindows(adopting: first)

        #expect(first.showsProjectScreen == onProjectScreen)
        #expect(warmed.contains(active.id) == onProjectScreen)
    }

    /// Another client of the server: the Zig CLI sends its requests
    /// straight to the model. Its batches come to the app in a main-queue
    /// turn of their own.
    private func otherClient(_ state: AppState) -> ModelWriter {
        ModelWriter(connection: TestModel.reconnect(state))
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0 ..< 300 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test
    func a_project_that_another_client_removes_leaves_every_window_as_the_apps_own_removal_does() async {
        let state = makeAppState()
        let p = Project(name: "p", path: "/tmp", sortOrder: 0)
        let q = Project(name: "q", path: "/tmp/q", sortOrder: 1)
        addToModel([p, q], state)
        state.restoreSelection(projects: [p, q])
        let a = WindowState(activeProjectID: q.id)
        let b = WindowState(activeProjectID: q.id)
        let other = WindowState(activeProjectID: p.id)
        state.registerWindow(a)
        state.registerWindow(b)
        state.registerWindow(other)
        state.noteKeyWindow(a)
        other.expandedRows.insert(q.id)

        #expect(otherClient(state).projectRemove(q.id))
        await waitUntil { state.model.project(q.id) == nil && a.activeProjectID == nil }

        #expect(a.activeProjectID == nil)
        #expect(b.activeProjectID == nil)
        #expect(state.activeProjectID == nil)
        #expect(other.activeProjectID == p.id, "a window on another project keeps it")
        #expect(!other.expandedRows.contains(q.id))
        #expect(!a.expandedRows.contains(q.id))
    }

    @Test
    func a_tab_that_another_client_moves_shows_in_the_key_window_as_move_to_project_does() async throws {
        let state = makeAppState()
        let source = TestModel.project(state, name: "source", path: "/tmp")
        let parent = TestModel.project(state, name: "parent", path: "/tmp/a", select: false)
        let dest = TestModel.project(state, name: "dest", path: "/tmp/b", parent: parent.id, select: false)
        let window = WindowState(activeProjectID: source.id)
        state.registerWindow(window)
        state.noteKeyWindow(window)
        window.expandedRows = [source.id]
        let tab = try #require(state.liveTabs[source.id]?.activeTab)

        #expect(otherClient(state).tabMove(tab.id, to: dest.id))
        await waitUntil { window.activeProjectID == dest.id }

        #expect(state.model.projectID(ofTab: tab.id) == dest.id)
        #expect(window.activeProjectID == dest.id)
        #expect(state.activeProjectID == dest.id)
        #expect(state.selectedTab(for: dest.id, in: window)?.id == tab.id)
        #expect(window.expandedRows.isSuperset(of: [dest.id, parent.id]))
    }

    @Test
    func a_project_that_another_client_moves_shows_in_the_key_window_as_the_sidebar_drop_does() async {
        let state = makeAppState()
        let source = TestModel.project(state, name: "source", path: "/tmp")
        let top = TestModel.project(state, name: "top", path: "/tmp/a", select: false)
        let dest = TestModel.project(state, name: "dest", path: "/tmp/b", parent: top.id, select: false)
        let moved = TestModel.project(state, name: "moved", path: "/tmp/c", select: false)
        let window = WindowState(activeProjectID: source.id)
        let other = WindowState(activeProjectID: source.id)
        state.registerWindow(window)
        state.registerWindow(other)
        state.noteKeyWindow(window)
        window.expandedRows = [source.id]
        other.expandedRows = [source.id]

        #expect(otherClient(state).projectSet(moved.id, parent: .some(dest.id)))
        await waitUntil { window.expandedRows.contains(dest.id) }

        #expect(state.model.project(moved.id)?.parent == dest.id)
        #expect(window.expandedRows == [source.id, dest.id, top.id])
        #expect(window.activeProjectID == source.id, "the key window keeps its project")
        #expect(other.expandedRows == [source.id], "only the key window opens rows")

        // A move to the top level opens nothing.
        #expect(otherClient(state).projectSet(moved.id, parent: .some(nil)))
        await waitUntil { state.model.project(moved.id)?.parent == nil }
        #expect(window.expandedRows == [source.id, dest.id, top.id])
    }

    @Test
    func the_apps_own_project_move_opens_rows_only_in_the_window_of_its_command() {
        let state = makeAppState()
        let source = TestModel.project(state, name: "source", path: "/tmp")
        let dest = TestModel.project(state, name: "dest", path: "/tmp/b", select: false)
        let moved = TestModel.project(state, name: "moved", path: "/tmp/c", select: false)
        let key = WindowState(activeProjectID: source.id)
        let commandWindow = WindowState(activeProjectID: source.id)
        state.registerWindow(key)
        state.registerWindow(commandWindow)
        state.noteKeyWindow(key)

        #expect(state.moveProject(moved.id, into: dest.id, store: TestModel.projectStore(state), in: commandWindow))

        #expect(state.model.project(moved.id)?.parent == dest.id)
        #expect(commandWindow.expandedRows.contains(dest.id))
        #expect(!key.expandedRows.contains(dest.id), "the app's own move is not foreign")
    }
}

/// The palette's screens (`PaletteScope`) on the window the user is in.
@MainActor
struct PaletteScopeWindowTests {
    private func makeAppState() -> AppState {
        TestModel.appState()
    }

    @Test
    func a_screens_chord_opens_it_switches_to_it_and_closes_it() {
        let state = makeAppState()
        let window = WindowState()
        state.registerWindow(window)
        state.noteKeyWindow(window)

        state.toggleCommandPalette(scope: .passwords)
        #expect(window.isCommandPaletteVisible)
        #expect(window.paletteScope == .passwords)

        state.toggleCommandPalette(scope: .passwords)
        #expect(!window.isCommandPaletteVisible, "pressed again on its own screen, it closes")

        // Up on the root with a search typed: the chord switches screens and
        // starts that screen's search empty.
        window.resetPaletteStack()
        state.commandPaletteQuery = "split"
        state.isCommandPaletteVisible = true
        state.toggleCommandPalette(scope: .passwords)
        #expect(window.isCommandPaletteVisible)
        #expect(window.paletteScope == .passwords)
        #expect(state.commandPaletteQuery.isEmpty)
    }

    /// A path opens as if each screen was entered from the one before it:
    /// every screen has its pill, and Back goes up one screen at a time.
    @Test
    func a_path_opens_each_screen_and_back_goes_up_through_them() {
        let window = WindowState()
        window.pushPaletteFrame(PaletteFrame(.passwords))
        window.showPalettePath([.files, .remoteHosts, .files])
        #expect(window.paletteStack.map(\.scopeID) == [.files, .remoteHosts, .files], "the path replaces what showed")
        #expect(window.paletteScope == .files)

        window.popPaletteFrame()
        #expect(window.paletteScope == .remoteHosts)
        window.popPaletteFrame()
        #expect(window.paletteScope == .files)
        window.popPaletteFrame()
        #expect(window.paletteScope == nil)
    }

    @Test
    func screens_stack_and_pop_back_through_their_frames() {
        let window = WindowState()
        #expect(window.paletteScope == nil)

        window.pushPaletteFrame(PaletteFrame(.passwords))
        window.pushPaletteFrame(PaletteFrame(.files))
        window.pushPaletteFrame(PaletteFrame(.files, pill: PalettePill(title: "feature", icon: "tag")))
        #expect(window.paletteStack.map(\.scopeID) == [.passwords, .files, .files])
        #expect(
            window.paletteStack.map(\.pill.title) == ["Password Manager", "Files", "feature"],
            "a frame is named by its own pill unless the row that opened it says otherwise"
        )
        #expect(window.paletteScope == .files)
        #expect(window.paletteStack[1] != window.paletteStack[2], "two frames of one scope are two frames")

        window.popPaletteFrame()
        #expect(window.paletteStack.count == 2)

        window.popPaletteFrames(above: 2)
        #expect(window.paletteStack.count == 2, "an index past the top pops nothing")
        window.popPaletteFrames(above: 0)
        #expect(window.paletteStack.map(\.scopeID) == [.passwords], "a pill click keeps its own frame")

        window.popPaletteFrame()
        window.popPaletteFrame()
        #expect(window.paletteStack.isEmpty, "popping the root is nothing")
    }

    @Test
    func a_screens_chord_replaces_a_nested_stack_with_that_screen_alone() {
        let state = makeAppState()
        let window = WindowState()
        state.registerWindow(window)
        state.noteKeyWindow(window)

        window.pushPaletteFrame(PaletteFrame(.files))
        window.pushPaletteFrame(PaletteFrame(.passwords))
        state.commandPaletteQuery = "prod"
        state.openCommandPalette(scope: .passwords)
        #expect(window.paletteStack.map(\.scopeID) == [.passwords], "the screen asked for, from the root")
        #expect(state.commandPaletteQuery.isEmpty, "a different stack is a different search")

        // Already alone on that screen: the chord leaves the search typed.
        state.commandPaletteQuery = "prod"
        state.openCommandPalette(scope: .passwords)
        #expect(state.commandPaletteQuery == "prod")

        window.resetPaletteStack()
        #expect(window.paletteStack.isEmpty)
    }

    @Test
    func a_close_keeps_the_screens_the_text_and_the_row_with_new_scopes() {
        let window = WindowState()
        let lower = PaletteScopeTests.ListingScope()
        let upper = PaletteScopeTests.ListingScope()
        window.pushPaletteFrame(PaletteFrame(.passwords, scope: lower))
        window.pushPaletteFrame(PaletteFrame(.files, pill: PalettePill(title: "feature"), scope: upper))
        window.paletteQuery = "read"
        window.paletteSelection = "README.md"

        window.keepPaletteForNextOpen()
        #expect(window.paletteStack.map(\.scopeID) == [.passwords, .files])
        #expect(window.paletteStack.map(\.pill.title) == ["Password Manager", "feature"], "each frame keeps its pill")
        #expect(window.paletteQuery == "read")
        #expect(window.paletteSelection == "README.md")
        #expect(window.paletteStack[0].scope !== lower && window.paletteStack[1].scope !== upper, "a new scope lists again")
        #expect(lower.deactivations == 1 && upper.deactivations == 1, "the old scopes stop")
    }

    @Test
    func a_close_on_the_root_keeps_its_text() {
        let window = WindowState()
        window.paletteQuery = "split"
        window.paletteSelection = "command.splitRight"
        window.keepPaletteForNextOpen()
        #expect(window.paletteStack.isEmpty)
        #expect(window.paletteQuery == "split")
        #expect(window.paletteSelection == "command.splitRight")
    }

    @Test
    func a_close_drops_a_screen_about_a_target_and_every_screen_above_it() {
        let window = WindowState()
        window.pushPaletteFrame(PaletteFrame(.remoteHosts))
        window.pushPaletteFrame(PaletteFrame(.input(.newProject)))
        window.pushPaletteFrame(PaletteFrame(.files))
        window.paletteQuery = "src"
        window.paletteSelection = "src"

        window.keepPaletteForNextOpen()
        #expect(window.paletteStack.map(\.scopeID) == [.remoteHosts], "the palette opens on the screen under it")
        #expect(window.paletteQuery.isEmpty, "with that screen's own text")
        #expect(window.paletteSelection == nil)

        let moves = WindowState()
        moves.pushPaletteFrame(PaletteFrame(.moveToProject([])))
        moves.paletteQuery = "api"
        moves.keepPaletteForNextOpen()
        #expect(moves.paletteStack.isEmpty, "a move of rows fails closed to the root")
        #expect(moves.paletteQuery.isEmpty)
    }

    @Test
    func only_screens_with_no_target_are_kept() {
        #expect(PaletteScopeID.passwords.keepsAcrossClose)
        #expect(PaletteScopeID.files.keepsAcrossClose)
        #expect(PaletteScopeID.remoteHosts.keepsAcrossClose)
        #expect(!PaletteScopeID.input(.newProject).keepsAcrossClose)
        #expect(!PaletteScopeID.moveToProject([]).keepsAcrossClose)
    }

    @Test
    func a_run_ends_the_task_and_the_next_open_is_the_root() {
        let window = WindowState()
        window.pushPaletteFrame(PaletteFrame(.files))
        window.paletteQuery = "read"
        window.paletteSelection = "README.md"
        window.endPaletteTask()
        window.keepPaletteForNextOpen()
        #expect(window.paletteStack.isEmpty)
        #expect(window.paletteQuery.isEmpty)
        #expect(window.paletteSelection == nil)
    }

    @Test
    func the_root_chord_opens_what_the_close_kept_and_a_screens_chord_shows_it_alone() {
        let state = makeAppState()
        let window = WindowState()
        state.registerWindow(window)
        state.noteKeyWindow(window)
        window.pushPaletteFrame(PaletteFrame(.passwords))
        window.pushPaletteFrame(PaletteFrame(.files))
        window.paletteQuery = "read"
        window.keepPaletteForNextOpen()

        state.isCommandPaletteVisible = true
        #expect(window.paletteStack.map(\.scopeID) == [.passwords, .files])
        #expect(state.commandPaletteQuery == "read")

        state.isCommandPaletteVisible = false
        state.toggleCommandPalette(scope: .passwords)
        #expect(window.isCommandPaletteVisible)
        #expect(window.paletteStack.map(\.scopeID) == [.passwords])
        #expect(state.commandPaletteQuery.isEmpty)
    }

    @Test
    func each_window_keeps_its_own_palette() {
        let state = makeAppState()
        let a = WindowState()
        let b = WindowState()
        state.registerWindow(a)
        state.registerWindow(b)
        state.noteKeyWindow(a)
        state.commandPaletteQuery = "split"
        a.pushPaletteFrame(PaletteFrame(.files))

        state.noteKeyWindow(b)
        #expect(state.commandPaletteQuery.isEmpty)
        #expect(b.paletteStack.isEmpty)
        #expect(a.paletteQuery == "split")
    }

    @Test
    func a_window_that_closes_or_hides_keeps_no_palette() {
        let state = makeAppState()
        let closing = NSWindow()
        let hiding = NSWindow()
        let closed = state.canonicalWindowState(for: closing, proposed: WindowState())
        let hidden = state.canonicalWindowState(for: hiding, proposed: WindowState())
        for window in [closed, hidden] {
            let scope = PaletteScopeTests.ListingScope()
            window.pushPaletteFrame(PaletteFrame(.files, scope: scope))
            window.paletteQuery = "read"
            window.paletteSelection = "README.md"
            window.isCommandPaletteVisible = true
        }

        state.windowWillHide(hiding)
        state.windowDidClose(closing)
        for window in [closed, hidden] {
            #expect(!window.isCommandPaletteVisible)
            #expect(window.paletteStack.isEmpty)
            #expect(window.paletteQuery.isEmpty)
            #expect(window.paletteSelection == nil)
        }
    }

    @Test
    func password_manager_is_a_bindable_command_that_is_a_palette_screen() {
        #expect(AppCommand.passwordManager.hotkeyAction == .passwordManager)
        #expect(HotkeyAction.passwordManager.appCommand == .passwordManager)
        #expect(HotkeyAction.passwordManager.defaultShortcut == "none")
    }
}
