import CoreGraphics
import Foundation
@testable import Macterm
import Testing

/// The selectors of the actions (`AppActions+Targets`) and the actions that
/// make projects, tabs and panes or change a window's selection
/// (`AppActions+Make`).
@MainActor
struct AppActionsMakeTests {
    private typealias Proto = MactermProtocol

    /// `markdownPane` is the setting Open Markdown files in a Markdown pane.
    private func makeActions(
        markdownPane: Bool = true,
        remoteFolder: @escaping @MainActor (String, String) async -> RemoteHosts.FolderCheck = { _, _ in .unreachable }
    ) -> (AppActions, AppState, ProjectStore) {
        let appState = TestModel.appState()
        appState.previewsMarkdownFiles = { markdownPane }
        let projectStore = TestModel.projectStore(appState)
        // As `MactermApp` connects them: an added project gets its first tab.
        projectStore.onAdd = { [weak appState] in appState?.projectAdded($0) }
        let actions = AppActions(appState: appState, projectStore: projectStore, checkRemoteFolder: remoteFolder)
        return (actions, appState, projectStore)
    }

    private func seedProject(
        _ appState: AppState,
        _ projectStore: ProjectStore,
        name: String = "demo",
        path: String = "/tmp",
        select: Bool = true
    ) -> Project {
        guard let project = projectStore.add(Project(name: name, path: path)) else {
            preconditionFailure("the test server refused the project")
        }
        if select {
            appState.selectProject(project)
        }
        return project
    }

    /// The failure that `body` throws, or nil when it does not throw.
    private func failure(_ body: () async throws -> some Any) async -> AppActions.Failure? {
        do {
            _ = try await body()
            return nil
        } catch let failure as AppActions.Failure {
            return failure
        } catch {
            Issue.record("not a Failure: \(error)")
            return nil
        }
    }

    /// The first tab of the project that `selector` names.
    private func firstTab(_ actions: AppActions, project selector: String? = nil) throws -> TerminalTab {
        let (_, tabs) = try actions.resolveProjectTabs(PaneSelectors(project: selector))
        return try actions.resolveTab("1", in: tabs)
    }

    private func temporaryFolder(_ name: String? = nil) throws -> URL {
        var dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-create-\(UUID().uuidString)", isDirectory: true)
        if let name { dir.appendPathComponent(name, isDirectory: true) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Project selectors

    /// The hidden projects of the model (design/010 §11) take no index:
    /// Pinned, Scratch Tabs, the quick terminal and each desktop widget.
    @Test
    func a_hidden_project_takes_no_index() throws {
        let (actions, appState, projectStore) = makeActions()
        appState.desktopScreens = { [DesktopScreen(name: "Test", visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875))] }
        appState.nativeDesktopWidgetFrames = { [] }
        let api = seedProject(appState, projectStore, name: "api")
        let tab = try #require(appState.liveTabs[api.id]?.tabs.first)
        appState.pinTab(tab.id, fromProject: api.id)
        _ = try #require(appState.createScratchTab(focus: false))
        _ = try #require(appState.quickTerminal.ensureTab())
        _ = appState.createDesktopWidget()
        let web = seedProject(appState, projectStore, name: "web")
        #expect(appState.model.projects.count == 6)

        #expect(try actions.resolveProject("project:2").id == web.id)
    }

    /// `pinned`, `scratch` and `quick` find the hidden project by its alias,
    /// in any case.
    @Test
    func a_hidden_project_resolves_by_its_alias() throws {
        let (actions, appState, projectStore) = makeActions()
        _ = seedProject(appState, projectStore, name: "api")
        let api = try #require(projectStore.projects.first)
        let tab = try #require(appState.liveTabs[api.id]?.tabs.first)
        appState.pinTab(tab.id, fromProject: api.id)
        let scratchTab = try #require(appState.createScratchTab(focus: false))
        let quickTab = try #require(appState.quickTerminal.ensureTab())

        #expect(try firstTab(actions, project: "pinned").id == tab.id)
        #expect(try firstTab(actions, project: "Scratch").id == scratchTab)
        #expect(try firstTab(actions, project: "quick").id == quickTab.id)
        let scratchID = try #require(appState.scratchProjectID)
        #expect(try firstTab(actions, project: scratchID.uuidString).id == scratchTab)
    }

    /// `scratch` makes the scratch project when it is not there (#665):
    /// `tab new --project scratch` makes the first scratch tab.
    @Test
    func tab_new_in_scratch_makes_the_scratch_project() throws {
        let (actions, appState, projectStore) = makeActions()
        _ = seedProject(appState, projectStore, name: "api")
        #expect(appState.scratchProjectID == nil)

        _ = try actions.createTab(.init(project: "scratch"))

        let scratchID = try #require(appState.scratchProjectID)
        #expect(appState.liveTabs[scratchID]?.tabs.count == 1)
        #expect(projectStore.projects.map(\.name) == ["api"])
    }

    /// The sidebar order: first, Work, api inside Work, handlers inside
    /// api, last. A parent takes an index too.
    @Test
    func a_project_index_follows_tree_order() throws {
        let (actions, appState, projectStore) = makeActions()
        let first = seedProject(appState, projectStore, name: "first")
        let work = seedProject(appState, projectStore, name: "Work", select: false)
        let last = seedProject(appState, projectStore, name: "last", select: false)
        let api = seedProject(appState, projectStore, name: "api", select: false)
        let handlers = seedProject(appState, projectStore, name: "handlers", select: false)
        #expect(projectStore.move(api.id, into: work.id))
        #expect(projectStore.move(handlers.id, into: api.id))

        for (index, project) in [first, work, api, handlers, last].enumerated() {
            #expect(try actions.resolveProject("project:\(index + 1)").id == project.id, "project:\(index + 1)")
        }
        #expect(try actions.resolveProject("Work").id == work.id)
    }

    @Test
    func one_name_in_two_parents_is_still_ambiguous() async throws {
        let (actions, appState, projectStore) = makeActions()
        let work = seedProject(appState, projectStore, name: "Work")
        let home = seedProject(appState, projectStore, name: "Home", select: false)
        let one = seedProject(appState, projectStore, name: "api", select: false)
        let two = seedProject(appState, projectStore, name: "api", select: false)
        #expect(projectStore.move(one.id, into: work.id))
        #expect(projectStore.move(two.id, into: home.id))
        let refused = await failure { try actions.resolveProject("api") }
        #expect(refused?.code == "invalid_args")
        #expect(refused?.message == "2 projects are named \"api\"")
        // A path of names finds each one, with or without the spaces.
        for (selector, id) in [("Work>api", one.id), ("Home > api", two.id)] {
            #expect(try actions.resolveProject(selector).id == id, "\(selector)")
        }
    }

    @Test
    func a_project_resolves_by_name_index_and_uuid() throws {
        let (actions, appState, projectStore) = makeActions()
        let first = seedProject(appState, projectStore, name: "first")
        _ = seedProject(appState, projectStore, name: "second")
        let tab = try #require(appState.liveTabs[first.id]?.tabs.first)

        for selector in ["first", "project:1", "1", first.id.uuidString] {
            #expect(try firstTab(actions, project: selector).id == tab.id, "selector \(selector)")
        }
    }

    @Test
    func an_unknown_project_and_no_active_project_are_not_found() async {
        let (actions, appState, projectStore) = makeActions()
        #expect(await failure { try firstTab(actions) }?.code == "not_found")
        _ = seedProject(appState, projectStore)
        #expect(await failure { try firstTab(actions, project: "ghost") }?.code == "not_found")
    }

    @Test
    func ambiguous_project_name_is_reported() async {
        let (actions, appState, projectStore) = makeActions()
        _ = seedProject(appState, projectStore, name: "twin")
        _ = seedProject(appState, projectStore, name: "twin", select: false)
        #expect(await failure { try firstTab(actions, project: "twin") }?.code == "invalid_args")
    }

    // MARK: - project.new

    @Test
    func project_new_adds_and_optionally_selects() async throws {
        let (actions, appState, projectStore) = makeActions()
        let dir = try temporaryFolder()

        let project = try await actions.createProject(.init(path: dir.path, name: "fresh", select: true))
        #expect(project.name == "fresh")
        #expect(appState.activeProjectID == project.id)
        #expect(appState.model.tabs(of: project.id).count == 1)
        #expect(projectStore.projects.count == 1)

        // Not idempotent: the same path adds a second project.
        let again = try await actions.createProject(.init(path: dir.path))
        #expect(again.id != project.id)
        #expect(projectStore.projects.count == 2)
    }

    /// `--parent` is New Project Inside: the new project is the last child
    /// of the parent. The pinned and the scratch tabs cannot be a parent.
    @Test
    func project_new_puts_the_project_in_a_parent() async throws {
        let (actions, appState, projectStore) = makeActions()
        let parent = seedProject(appState, projectStore, name: "Work")
        let dir = try temporaryFolder()

        for selector in ["project:1", parent.id.uuidString, "Work"] {
            let created = try await actions.createProject(.init(path: dir.path, name: "api", parent: selector))
            #expect(projectStore.row(created.id)?.parent == parent.id, "\(selector)")
        }
        for selector in ["ghost", "pinned", "scratch"] {
            #expect(await failure { try await actions.createProject(.init(path: dir.path, name: "api", parent: selector)) } != nil)
        }
        #expect(projectStore.projects.count == 4)
    }

    @Test
    func project_new_rejects_bad_paths() async {
        let (actions, _, projectStore) = makeActions()
        #expect(await failure { try await actions.createProject(.init(path: "dev/api")) }?.code == "invalid_args")
        #expect(await failure { try await actions.createProject(.init(path: "/nonexistent-\(UUID().uuidString)")) }?.code == "not_found")
        #expect(await failure { try await actions.createProject(.init(path: "")) }?.code == "invalid_args")
        #expect(projectStore.projects.isEmpty)
    }

    @Test
    func project_new_accepts_a_remote_spec_as_it_is_when_the_folder_is_on_the_host() async throws {
        // The host gets the folder and the destination as typed.
        var asked: [String] = []
        let (actions, _, projectStore) = makeActions { folder, destination in
            asked.append("\(destination) \(folder)")
            return .exists
        }
        _ = try await actions.createProject(.init(path: "dev@host:~/dev/api"))
        #expect(asked == ["dev@host ~/dev/api"])
        #expect(projectStore.projects.first?.path == "dev@host:~/dev/api")
        #expect(projectStore.projects.first?.isRemote == true)
    }

    @Test
    func project_new_refuses_a_remote_folder_that_is_missing_or_a_host_that_does_not_answer() async {
        // 0358: nothing is added when the folder is not on the host, or when
        // the host does not answer.
        for (check, code) in [
            (RemoteHosts.FolderCheck.missing, "not_found"),
            (.unreachable, "unavailable"),
            (.installFailed(.init(sentence: "s", reason: "no-home")), "unavailable"),
        ] {
            let (actions, _, projectStore) = makeActions { _, _ in check }
            #expect(await failure { try await actions.createProject(.init(path: "host:/srv/none")) }?.code == code)
            #expect(projectStore.projects.isEmpty)
        }
    }

    @Test
    func project_new_checks_no_host_for_a_bad_name() async {
        var asked = false
        let (actions, _, _) = makeActions { _, _ in
            asked = true
            return .exists
        }
        #expect(await failure { try await actions.createProject(.init(path: "host:/srv", name: " ")) } != nil)
        #expect(!asked)
    }

    /// `resolveProject` reads the pinned project's name before any project's
    /// name, so a project with that name could not be reached by name.
    @Test
    func project_new_refuses_a_reserved_name() async throws {
        let (actions, _, projectStore) = makeActions()
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }

        for name in ["Pinned", "pinned", " PINNED ", "\tpinned\n"] {
            let refused = await failure { try await actions.createProject(.init(path: dir.path, name: name)) }
            #expect(refused?.code == "invalid_args")
            #expect(refused?.message == "\"Pinned\" is a reserved name for the pinned tabs")
        }
        #expect(projectStore.projects.isEmpty)
    }

    @Test
    func project_new_refuses_a_name_with_a_separator() async throws {
        let (actions, _, projectStore) = makeActions()
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }

        for name in ["Work>api", ">", "api >"] {
            let refused = await failure { try await actions.createProject(.init(path: dir.path, name: name)) }
            #expect(refused?.code == "invalid_args")
            #expect(refused?.message == "a project name cannot contain \">\"")
        }
        #expect(projectStore.projects.isEmpty)
    }

    @Test
    func project_new_trims_a_padded_name() async throws {
        let (actions, _, projectStore) = makeActions()
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }

        let project = try await actions.createProject(.init(path: dir.path, name: "  api \t\n"))
        #expect(project.name == "api")
        #expect(projectStore.projects.map(\.name) == ["api"])
    }

    /// An empty name is an error, not "no name": an unset variable in
    /// `--name "$NAME"` gives it.
    @Test
    func project_new_refuses_an_empty_name() async throws {
        let (actions, _, projectStore) = makeActions()
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }

        for name in ["", "   ", "\n\t"] {
            let refused = await failure { try await actions.createProject(.init(path: dir.path, name: name)) }
            #expect(refused?.code == "invalid_args")
            #expect(refused?.message == "project name cannot be empty")
        }
        #expect(projectStore.projects.isEmpty)

        // With no name, the project has the name of its folder.
        let unnamed = try await actions.createProject(.init(path: dir.path))
        #expect(unnamed.name == dir.lastPathComponent)
    }

    /// Nobody typed this name: it is the folder's. It gets the number that
    /// the layout file gets (`pinned_2.yaml`), and `pinned` still means the
    /// pinned project.
    @Test
    func project_new_changes_a_reserved_folder_name() async throws {
        let (actions, appState, projectStore) = makeActions()
        let dir = try temporaryFolder("Pinned")
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

        let project = try await actions.createProject(.init(path: dir.path))
        #expect(project.name == "Pinned 2")
        #expect(projectStore.projects.map(\.id) == [project.id])
        #expect(try actions.resolveProject(project.name).id == project.id)
        #expect(try actions.resolveProject("Pinned").id == appState.pinnedProjectID)
    }

    // MARK: - window.select

    @Test
    func window_select_switches_the_active_project_and_tab() throws {
        let (actions, appState, projectStore) = makeActions()
        let one = seedProject(appState, projectStore, name: "one")
        let two = seedProject(appState, projectStore, name: "two", select: false)
        try actions.select(.init(project: two.id.uuidString))
        #expect(appState.activeProjectID == two.id)

        appState.createTab(projectID: one.id, projectPath: one.path)
        let projectTabs = try #require(appState.liveTabs[one.id])
        let firstID = try #require(projectTabs.tabs.first?.id)
        #expect(projectTabs.activeTabID != firstID)
        try actions.select(.init(project: one.id.uuidString, tab: firstID.uuidString))
        #expect(projectTabs.activeTabID == firstID)
    }

    // MARK: - tab.new and pane.new

    @Test
    func tab_new_creates_selects_and_starts_the_command() throws {
        let (actions, appState, projectStore) = makeActions()
        appState.newTabInheritsWorkingDirectory = { true }
        let project = seedProject(appState, projectStore, name: "target", path: "/target-project")
        let targetPane = try #require(appState.liveTabs[project.id]?.activeTab?.focusedPane)
        SurfaceRegistry.shared.ensureView(of: targetPane).currentPwd = "/target-project/src"
        let activeProject = seedProject(appState, projectStore, name: "active", path: "/active-project")
        let activePane = try #require(appState.liveTabs[activeProject.id]?.activeTab?.focusedPane)
        SurfaceRegistry.shared.ensureView(of: activePane).currentPwd = "/active-project/elsewhere"

        let tabID = try actions.createTab(.init(project: project.id.uuidString, run: "btop"))
        let projectTabs = try #require(appState.liveTabs[project.id])
        #expect(projectTabs.tabs.map(\.id).last == tabID)
        #expect(projectTabs.activeTabID == tabID)
        let newPane = try #require(projectTabs.tabs.last?.focusedPane)
        #expect(newPane.projectPath == "/target-project/src")
        #expect(newPane.sessionSlug == "target-project")
        // The command goes to the new pane (as initial_input when the
        // surface is made).
        #expect(newPane.start == .typed("btop"))
    }

    /// Makes a tab (`tab.new`) or a pane (`pane.new`) in `project`, or next
    /// to the pane of `session`.
    private func make(
        _ command: String,
        _ actions: AppActions,
        project: UUID? = nil,
        session: String? = nil,
        run: String? = nil,
        focus: Bool = true,
        direction: String? = nil
    ) throws -> UUID {
        if command == "tab.new" {
            return try actions.createTab(.init(project: project?.uuidString, run: run, focus: focus))
        }
        return try actions.splitPane(.init(
            project: project?.uuidString, session: session, direction: direction, run: run, focus: focus
        ))
    }

    @Test(arguments: ["tab.new", "pane.new"], [false, true])
    func remote_creation_warms_without_selecting_the_project(command: String, focus: Bool) throws {
        let (actions, appState, projectStore) = makeActions()
        _ = seedProject(appState, projectStore, name: "local")
        let selected = appState.activeProjectID
        // Added but never opened: it has its first tab, and no window shows it.
        let remote = try #require(projectStore.add(Project(name: "remote", path: "host:~/repo")))
        let projectTabs = try #require(appState.liveTabs[remote.id])
        let first = try #require(projectTabs.activeTab?.focusedPane)
        var warmed: [UUID] = []
        appState.incubatePane = { pane in warmed.append(pane.id) }

        let id = try make(command, actions, project: remote.id, focus: focus)

        let child: Pane = if command == "tab.new" {
            try #require(projectTabs.tabs.first { $0.id == id }?.focusedPane)
        } else {
            try #require(projectTabs.activeTab?.splitRoot.findPane(id: id))
        }
        #expect(child.isRemote)
        // The focus does not show the project: no window draws the pane
        // (issue 1286). A split also starts the pane beside it, which the
        // project's add left without a view (issue 1296). A new tab does not.
        #expect(warmed == (command == "tab.new" ? [child.id] : [child.id, first.id]))
        #expect(appState.activeProjectID == selected)
    }

    /// The caller's project can be on screen in another window, while the
    /// key window shows another tab or project. No window may follow the
    /// child, not even for a moment, and a hidden child still needs a shell.
    @Test(arguments: ["tab.new", "pane.new"], [false, true])
    func background_creation_preserves_all_selections_and_warms_only_the_child(
        command: String, otherProject: Bool
    ) throws {
        let (actions, appState, projectStore) = makeActions()
        let project = seedProject(appState, projectStore, name: "caller")
        let projectTabs = try #require(appState.liveTabs[project.id])
        let sourceTab = try #require(projectTabs.activeTab)
        let source = try #require(sourceTab.focusedPane)
        appState.splitPane(direction: .horizontal, projectID: project.id, projects: projectStore.projects)
        let sourceFocus = sourceTab.focusedPaneID
        appState.writer.paneZoom(tab: sourceTab.id, pane: sourceFocus)
        let selectedTabID = try #require(appState.createTab(projectID: project.id, projectPath: project.path))
        let keyProject = otherProject ? seedProject(appState, projectStore, name: "elsewhere") : project
        let background = WindowState(activeProjectID: project.id)
        let key = WindowState(activeProjectID: keyProject.id)
        appState.registerWindow(background)
        appState.registerWindow(key)
        appState.noteKeyWindow(key)
        appState.selectTab(sourceTab.id, projectID: project.id, in: background)
        let backgroundSelections = background.activeTabIDs
        let keySelections = key.activeTabIDs
        let recency = projectTabs.recencyOrder()
        let recentProjects = appState.recentProjects(from: projectStore.projects).map(\.id)
        var selections = 0
        let onSelection = appState.model.onActiveTabChanged
        appState.model.onActiveTabChanged = { projectID in
            if projectID == project.id { selections += 1 }
            onSelection?(projectID)
        }
        var warmed: [UUID] = []
        appState.incubatePane = { warmed.append($0.id) }

        let id = command == "tab.new"
            ? try make(command, actions, project: project.id, run: "echo child", focus: false)
            : try make(command, actions, session: source.sessionName, run: "echo child", focus: false, direction: "down")

        let child: Pane
        if command == "tab.new" {
            let tab = try #require(projectTabs.tabs.first { $0.id == id })
            child = try #require(tab.focusedPane)
            #expect(projectTabs.recencyOrder() == recency + [tab.id])
        } else {
            child = try #require(sourceTab.splitRoot.findPane(id: id))
            #expect(sourceTab.focusedPaneID != child.id)
            #expect(projectTabs.recencyOrder() == recency)
        }
        #expect(child.start == .typed("echo child"))
        #expect(warmed == [child.id])
        #expect(selections == 0)
        #expect(projectTabs.activeTabID == selectedTabID)
        #expect(sourceTab.focusedPaneID == sourceFocus)
        #expect(sourceTab.zoomedPaneID == sourceFocus)
        #expect(background.activeTabIDs == backgroundSelections)
        #expect(key.activeTabIDs == keySelections)
        #expect(background.activeProjectID == project.id)
        #expect(key.activeProjectID == keyProject.id)
        #expect(appState.activeProjectID == keyProject.id)
        #expect(appState.keyWindowID == key.id)
        #expect(appState.recentProjects(from: projectStore.projects).map(\.id) == recentProjects)
    }

    @Test(arguments: ["tab.new", "pane.new"], [false, true])
    func background_shell_exit_closes_the_child_without_a_visit(command: String, pinned: Bool) throws {
        let (actions, appState, projectStore) = makeActions()
        let project = seedProject(appState, projectStore)
        let activeProject = appState.activeProjectID
        appState.incubatePane = { _ = SurfaceRegistry.shared.ensureView(of: $0) }
        let projectID = try pinned ? #require(appState.ensurePinnedProject()) : project.id
        // A split needs a source: make it in the background too.
        let tabID = try make("tab.new", actions, project: projectID, focus: false)
        let projectTabs = try #require(appState.liveTabs[projectID])
        let tab = try #require(projectTabs.tabs.first { $0.id == tabID })
        let source = try #require(tab.focusedPane)
        let selected = projectTabs.activeTabID
        var child = source
        if command == "pane.new" {
            let childID = try make(command, actions, session: source.sessionName, focus: false)
            child = try #require(tab.splitRoot.findPane(id: childID))
        }
        let exit = try #require(SurfaceRegistry.shared.view(of: child)?.onProcessExit)

        exit()
        // libghostty can send the callback two times.
        exit()

        #expect(appState.activeProjectID == activeProject)
        let expectedSelection = command == "tab.new" && selected == tabID ? nil : selected
        #expect(projectTabs.activeTabID == expectedSelection)
        if command == "pane.new" {
            #expect(tab.splitRoot.allPanes().map(\.id) == [source.id])
            #expect(tab.focusedPaneID == source.id)
        } else {
            #expect(!projectTabs.tabs.contains { $0.id == tabID })
            if pinned {
                #expect(appState.pinnedRecord(tabID) != nil)
                #expect(!appState.isPinnedTabLoaded(tabID))
            }
        }
    }

    @Test
    func background_split_of_a_remote_tab_warms_every_pane_of_that_tab_only() async throws {
        let (actions, appState, projectStore) = makeActions()
        appState.sessionClient = .noop
        let remote = try #require(projectStore.add(Project(name: "remote", path: "host:~/repo")))
        let projectTabs = try #require(appState.liveTabs[remote.id])
        let tab = try #require(projectTabs.activeTab)
        appState.splitPane(direction: .horizontal, projectID: remote.id, projects: projectStore.projects)
        // A second tab that never started: the command is not for it.
        appState.createTab(projectID: remote.id, projectPath: remote.path, focus: false)
        var warmed: [UUID] = []
        appState.incubatePane = { warmed.append($0.id) }

        let new = try make("pane.new", actions, project: remote.id, focus: false)

        // The new pane starts at once, then the panes with no view, one
        // after the other (`warmStaggered`).
        #expect(warmed.first == new)
        #expect(tab.splitRoot.allPanes().count == 3)
        for _ in 0 ..< 300 where warmed.count < 3 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(warmed.count == 3)
        #expect(Set(warmed) == Set(tab.splitRoot.allPanes().map(\.id)))
        #expect(appState.activeProjectID == nil)
    }

    @Test(arguments: ["tab.new", "pane.new"])
    func foreground_creation_still_selects_without_incubation(command: String) throws {
        let (actions, appState, projectStore) = makeActions()
        let project = seedProject(appState, projectStore)
        let projectTabs = try #require(appState.liveTabs[project.id])
        let tab = try #require(projectTabs.activeTab)
        let previous = tab.focusedPaneID
        // The window on the project draws the new pane.
        appState.registerWindow(WindowState(activeProjectID: project.id))
        var warmed: [UUID] = []
        appState.incubatePane = { warmed.append($0.id) }

        let id = try make(command, actions)

        #expect(warmed.isEmpty)
        if command == "tab.new" {
            #expect(projectTabs.activeTabID == id)
        } else {
            #expect(tab.focusedPaneID == id)
            #expect(tab.focusedPaneID != previous)
        }
    }

    @Test
    func pane_new_directions_and_command() throws {
        let (actions, appState, projectStore) = makeActions()
        let project = seedProject(appState, projectStore)
        let tab = try #require(appState.liveTabs[project.id]?.activeTab)

        let newID = try make("pane.new", actions, run: "yes", direction: "right")
        #expect(tab.splitRoot.allPanes().count == 2)
        #expect(tab.splitRoot.findPane(id: newID)?.start == .typed("yes"))

        let bogus = try? make("pane.new", actions, direction: "sideways")
        #expect(bogus == nil)

        // `auto` with no view measures zero and splits horizontally.
        _ = try make("pane.new", actions, direction: "auto")
        #expect(tab.splitRoot.allPanes().count == 3)
    }

    @Test(arguments: ["left", "up"])
    func pane_new_leading_direction_places_the_new_pane_before_the_target(direction: String) throws {
        let (actions, appState, projectStore) = makeActions()
        let project = seedProject(appState, projectStore)
        let tab = try #require(appState.liveTabs[project.id]?.activeTab)
        let target = try #require(tab.splitRoot.allPanes().first)

        let newID = try make("pane.new", actions, direction: direction)
        // `left` and `up` put the new pane before the target; `right`,
        // `down` and `auto` after it.
        #expect(tab.splitRoot.allPanes().map(\.id) == [newID, target.id])
    }

    @Test
    func pane_new_targets_session_selector() async throws {
        let (actions, appState, projectStore) = makeActions()
        appState.newSplitInheritsWorkingDirectory = { true }
        let project = seedProject(appState, projectStore, path: "/project")
        let tab = try #require(appState.liveTabs[project.id]?.activeTab)
        let source = try #require(tab.splitRoot.allPanes().first)
        SurfaceRegistry.shared.ensureView(of: source).currentPwd = "/project/source"
        appState.splitPane(direction: .horizontal, projectID: project.id, projects: [project])
        let focusedPane = try #require(tab.focusedPane)
        SurfaceRegistry.shared.ensureView(of: focusedPane).currentPwd = "/project/focused"

        let newID = try make("pane.new", actions, session: source.sessionName, direction: "down")
        let newPane = try #require(tab.splitRoot.findPane(id: newID))
        #expect(newPane.projectPath == "/project/source")
        #expect(newPane.sessionSlug == source.sessionSlug)
        #expect(tab.splitRoot.allPanes().count == 3)

        let both = await failure {
            try actions.splitPane(.init(pane: "pane:1", session: source.sessionName, direction: "down"))
        }
        #expect(both?.code == "invalid_args")
        let unknown = await failure { try make("pane.new", actions, session: "macterm-nope-000000000000", direction: "down") }
        #expect(unknown?.code == "not_found")
    }

    /// A session names one pane wherever it is, so with no project it
    /// resolves in the project that holds it: an agent in a background pane
    /// (with `MACTERM_SESSION`, which comes as the same selector) after the
    /// user went to another project.
    @Test
    func session_selector_resolves_outside_the_active_project() async throws {
        let (actions, appState, projectStore) = makeActions()
        let home = seedProject(appState, projectStore, name: "home")
        let homeTab = try #require(appState.liveTabs[home.id]?.activeTab)
        let pane = try #require(homeTab.splitRoot.allPanes().first)
        _ = seedProject(appState, projectStore, name: "elsewhere")
        #expect(appState.activeProjectID != home.id)

        let newID = try make("pane.new", actions, session: pane.sessionName, direction: "down")
        #expect(homeTab.splitRoot.findPane(id: newID) != nil)
        #expect(homeTab.splitRoot.allPanes().count == 2)

        // An empty project selector names no project (`--project ""`).
        _ = try actions.splitPane(.init(project: "", session: pane.sessionName))
        #expect(homeTab.splitRoot.allPanes().count == 3)

        // A project selector still limits the search to that project.
        let scoped = await failure {
            try actions.splitPane(.init(project: "elsewhere", session: pane.sessionName))
        }
        #expect(scoped?.code == "not_found")
    }

    @Test
    func pane_new_remote_source_falls_back_to_project_directory() throws {
        let (actions, appState, projectStore) = makeActions()
        appState.newSplitInheritsWorkingDirectory = { true }
        let project = seedProject(appState, projectStore, path: "devbox:~/repo")
        let tab = try #require(appState.liveTabs[project.id]?.activeTab)
        let source = try #require(tab.focusedPane)
        SurfaceRegistry.shared.ensureView(of: source).currentPwd = "/repo/src"

        let newID = try make("pane.new", actions, direction: "right")

        let newPane = try #require(tab.splitRoot.findPane(id: newID))
        #expect(newPane.projectPath == project.path)
        #expect(newPane.sessionSlug == source.sessionSlug)
    }

    // MARK: - pane.reveal

    @Test
    func pane_reveal_selects_the_pane_across_tabs() throws {
        let (actions, appState, projectStore) = makeActions()
        let project = seedProject(appState, projectStore)
        let projectTabs = try #require(appState.liveTabs[project.id])
        let firstTab = try #require(projectTabs.tabs.first)
        let firstPane = try #require(firstTab.splitRoot.allPanes().first)
        appState.createTab(projectID: project.id, projectPath: project.path)
        #expect(projectTabs.activeTabID != firstTab.id)

        #expect(try actions.reveal(.init(id: appState.model.wire(firstPane.id))) == appState.model.wire(firstPane.id))
        #expect(projectTabs.activeTabID == firstTab.id)
        #expect(firstTab.focusedPaneID == firstPane.id)
    }

    /// With a direction, the pane is the origin. At the edge, the answer is
    /// the origin and no error: a vim-tmux-navigator keymap tells "did not
    /// move" from "failed" with it.
    @Test
    func pane_reveal_direction_moves_from_the_pane_and_stays_at_the_edge() throws {
        let (actions, appState, projectStore) = makeActions()
        let project = seedProject(appState, projectStore)
        let tab = try #require(appState.liveTabs[project.id]?.activeTab)
        let left = try #require(tab.splitRoot.allPanes().first)
        appState.splitPane(direction: .horizontal, projectID: project.id, projects: [project])
        let right = try #require(tab.splitRoot.allPanes().last)
        #expect(tab.focusedPaneID == right.id)
        let wire = appState.model.wire

        #expect(try actions.reveal(.init(id: wire(right.id), direction: .left)) == wire(left.id))
        #expect(tab.focusedPaneID == left.id)
        #expect(try actions.reveal(.init(id: wire(left.id), direction: .left)) == wire(left.id))
        #expect(tab.focusedPaneID == left.id)
        #expect(try actions.reveal(.init(id: wire(left.id), direction: .right)) == wire(right.id))
        #expect(tab.focusedPaneID == right.id)
    }

    // MARK: - grid

    @Test
    func grid_builds_cells_and_answers_the_new_panes() async throws {
        let (actions, appState, projectStore) = makeActions()
        let project = seedProject(appState, projectStore)
        let tab = try #require(appState.liveTabs[project.id]?.activeTab)

        let created = try actions.makeGrid(.init(rows: 2, columns: 2, run: "yes"))
        #expect(created.count == 3)
        #expect(tab.splitRoot.allPanes().count == 4)

        #expect(await failure { try actions.makeGrid(.init(rows: 1, columns: 1)) }?.code == "invalid_args")
        let huge = await failure { try actions.makeGrid(.init(rows: 10, columns: 10)) }
        #expect(huge?.message == "grid caps at 16 cells")
        let overflow = await failure { try actions.makeGrid(.init(rows: .max, columns: 2)) }
        #expect(overflow?.message == "grid caps at 16 cells")
        #expect(tab.splitRoot.allPanes().count == 4)
    }

    // MARK: - file.open (issue 1373)

    /// A folder with `README.md`, `notes.txt` and a folder `docs.md`.
    private func markdownFolder() throws -> URL {
        let dir = try temporaryFolder()
        try Data("# Read me\n".utf8).write(to: dir.appendingPathComponent("README.md"))
        try Data("notes\n".utf8).write(to: dir.appendingPathComponent("notes.txt"))
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("docs.md"), withIntermediateDirectories: true)
        return dir
    }

    @Test
    func open_shows_a_markdown_file_beside_the_focused_pane_once() throws {
        let (actions, appState, projectStore) = makeActions()
        let project = seedProject(appState, projectStore)
        let tab = try #require(appState.liveTabs[project.id]?.activeTab)
        let terminal = try #require(tab.splitRoot.allPanes().first)
        let file = try markdownFolder().appendingPathComponent("README.md").path

        let id = try actions.openFile(.init(file: file))
        #expect(tab.splitRoot.allPanes().map(\.id) == [terminal.id, id])
        #expect(tab.splitRoot.findPane(id: id)?.markdownFile == file)
        #expect(tab.focusedPaneID == id)

        // A second open of the file gives the same pane.
        appState.focusPane(terminal.id, projectID: project.id)
        #expect(try actions.openFile(.init(file: file)) == id)
        #expect(tab.splitRoot.allPanes().count == 2)
        #expect(tab.focusedPaneID == id)
    }

    @Test
    func open_takes_the_direction_and_no_focus_of_pane_split() throws {
        let (actions, appState, projectStore) = makeActions()
        let project = seedProject(appState, projectStore)
        let tab = try #require(appState.liveTabs[project.id]?.activeTab)
        let terminal = try #require(tab.splitRoot.allPanes().first)
        let file = try markdownFolder().appendingPathComponent("README.md").path

        let id = try actions.openFile(.init(file: file, direction: "left", focus: false))
        #expect(tab.splitRoot.allPanes().map(\.id) == [id, terminal.id])
        #expect(tab.focusedPaneID == terminal.id)
        // The pane that shows the file does not take the focus either.
        #expect(try actions.openFile(.init(file: file, focus: false)) == id)
        #expect(tab.focusedPaneID == terminal.id)
    }

    @Test
    func open_gives_an_empty_project_a_tab() async throws {
        let (actions, appState, projectStore) = makeActions()
        let project = seedProject(appState, projectStore)
        for tab in appState.model.tabs(of: project.id) {
            #expect(appState.writer.tabClose(tab.id))
        }
        let file = try markdownFolder().appendingPathComponent("README.md").path

        // `--direction` has the words of `pane split` here too.
        let sideways = await failure { try actions.openFile(.init(file: file, project: project.name, direction: "sideways")) }
        #expect(sideways?.message == "direction must be right, left, down, up, or auto")
        #expect(appState.model.tabs(of: project.id).isEmpty)

        // A session that is not in the project is an error, as for `pane split`.
        let elsewhere = await failure {
            try actions.openFile(.init(file: file, project: project.name, session: "macterm-elsewhere-000000000000"))
        }
        #expect(elsewhere?.code == "not_found")
        #expect(appState.model.tabs(of: project.id).isEmpty)

        let id = try actions.openFile(.init(file: file, project: project.name))
        let tabs = appState.model.tabs(of: project.id)
        #expect(tabs.count == 1)
        #expect(tabs.first?.splitRoot.allPanes().map(\.id) == [id])
    }

    @Test
    func open_opens_the_target_tab_and_each_markdown_name() throws {
        let (actions, appState, projectStore) = makeActions()
        let project = seedProject(appState, projectStore)
        let first = try #require(appState.liveTabs[project.id]?.activeTab)
        let secondID = try #require(appState.createTab(projectID: project.id, projectPath: "/tmp"))
        let second = try #require(appState.model.tab(secondID))
        let dir = try markdownFolder()
        for name in ["PLAN.markdown", "NOTES.MD"] {
            try Data("# \(name)\n".utf8).write(to: dir.appendingPathComponent(name))
        }
        let readme = dir.appendingPathComponent("README.md").path
        let shown = try actions.openFile(.init(file: readme, tab: "1"))

        // The same file from another tab gets a pane there.
        let there = try actions.openFile(.init(file: readme, tab: "2"))
        #expect(there != shown)
        #expect(second.splitRoot.findPane(id: there)?.markdownFile == readme)
        #expect(first.splitRoot.allPanes().count == 2)

        for name in ["PLAN.markdown", "NOTES.MD"] {
            let path = dir.appendingPathComponent(name).path
            let id = try actions.openFile(.init(file: path, tab: "2"))
            #expect(second.splitRoot.findPane(id: id)?.markdownFile == path)
        }
        #expect(second.splitRoot.allPanes().count == 4)
    }

    /// The editor gets a file that is not Markdown, and a Markdown file with
    /// the setting off. No option changes that, and each option acts as it
    /// does for a Markdown pane.
    @Test(arguments: [("notes.txt", true), ("notes.txt", false), ("README.md", false)])
    func open_uses_the_editor_beside_the_target_pane(name: String, markdownPane: Bool) throws {
        let (actions, appState, projectStore) = makeActions(markdownPane: markdownPane)
        // The placement of a file that Finder opens has no effect here.
        appState.textFilePlacement = { .tab }
        let project = seedProject(appState, projectStore)
        let first = try #require(appState.liveTabs[project.id]?.activeTab)
        let terminal = try #require(first.splitRoot.allPanes().first)
        let secondID = try #require(appState.createTab(projectID: project.id, projectPath: "/tmp", focus: false))
        let second = try #require(appState.model.tab(secondID))
        let file = try markdownFolder().appendingPathComponent(name).path

        let left = try actions.openFile(.init(file: file, direction: "left", focus: false))
        #expect(first.splitRoot.allPanes().map(\.id) == [left, terminal.id])
        #expect(first.focusedPaneID == terminal.id)
        let pane = try #require(first.splitRoot.findPane(id: left))
        #expect(pane.markdownFile == nil)
        #expect(pane.env == TextFileEditor.environment(path: file, line: nil))
        #expect(pane.start == .script(TextFileEditor.typedCommand))

        let right = try actions.openFile(.init(file: file, pane: terminal.id.uuidString, direction: "right"))
        #expect(first.splitRoot.allPanes().map(\.id) == [left, terminal.id, right])
        #expect(first.focusedPaneID == right)

        let there = try actions.openFile(.init(file: file, project: project.name, tab: "2"))
        #expect(second.splitRoot.findPane(id: there)?.env == pane.env)
        let session = try #require(terminal.sessionName)
        let beside = try actions.openFile(.init(file: file, session: session, focus: false))
        #expect(first.splitRoot.findPane(id: beside)?.env == pane.env)
        #expect(appState.model.tabs(of: project.id).count == 2)
    }

    @Test
    func open_gives_an_empty_project_a_tab_with_the_editor() async throws {
        let (actions, appState, projectStore) = makeActions(markdownPane: false)
        let project = seedProject(appState, projectStore)
        for tab in appState.model.tabs(of: project.id) {
            #expect(appState.writer.tabClose(tab.id))
        }
        let file = try markdownFolder().appendingPathComponent("README.md").path
        let sideways = await failure { try actions.openFile(.init(file: file, project: project.name, direction: "sideways")) }
        #expect(sideways?.message == "direction must be right, left, down, up, or auto")

        let id = try actions.openFile(.init(file: file, project: project.name))
        let panes = appState.model.tabs(of: project.id).flatMap { $0.splitRoot.allPanes() }
        #expect(panes.map(\.id) == [id])
        #expect(panes.first?.env == TextFileEditor.environment(path: file, line: nil))
    }

    @Test
    func open_checks_the_file_and_makes_no_pane_for_a_bad_one() async throws {
        let (actions, appState, projectStore) = makeActions()
        let project = seedProject(appState, projectStore)
        let dir = try markdownFolder()
        let fifo = dir.appendingPathComponent("pipe.md").path
        #expect(mkfifo(fifo, 0o600) == 0)
        let before = appState.model.tabs(of: project.id).flatMap { $0.splitRoot.allPanes() }.count

        let relative = await failure { try actions.openFile(.init(file: "README.md")) }
        #expect(relative?.code == "invalid_args")
        #expect(relative?.message == "the file must be an absolute path")
        #expect(relative?.hint == "use a path that starts with /")

        let missing = dir.appendingPathComponent("GONE.md").path
        let gone = await failure { try actions.openFile(.init(file: missing)) }
        #expect(gone?.code == "not_found")
        #expect(gone?.message == "no file at \(missing)")
        #expect(gone?.hint == "check the path, or create the file first")

        // The bytes decide, not the name.
        for name in ["logo.png", "tool", "fake.md"] {
            let file = dir.appendingPathComponent(name)
            try Data([0x7F, 0x45, 0x00, 0x01]).write(to: file)
            let binary = await failure { try actions.openFile(.init(file: file.path)) }
            #expect(binary?.code == "invalid_args")
            #expect(binary?.message == "\(file.path) is not a text file")
            #expect(binary?.hint == "use the macOS command `open` to open it with its default app")
        }

        // A PDF can start with no NUL.
        let pdf = dir.appendingPathComponent("paper.pdf")
        try Data("%PDF-1.7\n1 0 obj\n".utf8).write(to: pdf)
        let paper = await failure { try actions.openFile(.init(file: pdf.path)) }
        #expect(paper?.message == "\(pdf.path) is not a text file")

        let locked = dir.appendingPathComponent("locked.txt")
        try Data("secret\n".utf8).write(to: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        let unreadable = await failure { try actions.openFile(.init(file: locked.path)) }
        #expect(unreadable?.code == "unavailable")
        #expect(unreadable?.message == "cannot read \(locked.path): Permission denied")

        let docs = dir.appendingPathComponent("docs.md").path
        let folder = await failure { try actions.openFile(.init(file: docs)) }
        #expect(folder?.code == "invalid_args")
        #expect(folder?.message == "\(docs) is a folder")
        #expect(folder?.hint == "run `macterm project create` to add a folder as a project")
        let pipe = await failure { try actions.openFile(.init(file: fifo)) }
        #expect(pipe?.code == "invalid_args")
        #expect(pipe?.message == "\(fifo) is not a regular file")
        #expect(pipe?.hint == nil)
        #expect(appState.model.tabs(of: project.id).flatMap { $0.splitRoot.allPanes() }.count == before)
    }

    @Test
    func open_splits_beside_a_markdown_pane_with_the_editor() throws {
        let (actions, appState, projectStore) = makeActions()
        let project = seedProject(appState, projectStore)
        let tab = try #require(appState.liveTabs[project.id]?.activeTab)
        let terminal = try #require(tab.splitRoot.allPanes().first)
        let dir = try markdownFolder()
        let document = try actions.openFile(.init(file: dir.appendingPathComponent("README.md").path))

        let notes = dir.appendingPathComponent("notes.txt").path
        let editor = try actions.openFile(.init(file: notes, pane: document.uuidString, direction: "right"))
        #expect(tab.splitRoot.allPanes().map(\.id) == [terminal.id, document, editor])
        #expect(tab.splitRoot.findPane(id: editor)?.sessionName != nil)
    }

    /// The end of any pane of a widget starts the widget's shell again, so
    /// the end of an editor there would end the widget's own session.
    @Test(arguments: ["README.md", "notes.txt"])
    func open_refuses_a_desktop_widget(name: String) async throws {
        let (actions, appState, _) = makeActions()
        appState.desktopScreens = { [DesktopScreen(name: "Test", visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875))] }
        appState.nativeDesktopWidgetFrames = { [] }
        let widget = appState.createDesktopWidget()
        let session = try #require(widget.pane?.sessionName)
        let file = try markdownFolder().appendingPathComponent(name).path

        let refused = await failure { try actions.openFile(.init(file: file, session: session)) }
        #expect(refused?.code == "invalid_args")
        #expect(refused?.message == "a desktop widget has no place for a second pane")
        #expect(refused?.hint == "use --project to name a project of the sidebar")
        #expect(appState.model.tabs(of: widget.id).flatMap { $0.splitRoot.allPanes() }.count == 1)
    }

    @Test
    func open_splits_the_quick_terminal() throws {
        let (actions, appState, _) = makeActions()
        let tab = try #require(appState.quickTerminal.ensureTab())
        let file = try markdownFolder().appendingPathComponent("notes.txt").path

        let id = try actions.openFile(.init(file: file, project: "quick"))
        #expect(tab.splitRoot.allPanes().count == 2)
        #expect(tab.splitRoot.findPane(id: id)?.env == TextFileEditor.environment(path: file, line: nil))
    }

    /// An editor in a tab of its own there would leave a pinned row for good.
    @Test
    func open_makes_no_pinned_tab_for_the_editor() async throws {
        let (actions, appState, projectStore) = makeActions()
        let project = seedProject(appState, projectStore)
        let tab = try #require(appState.liveTabs[project.id]?.activeTab)
        appState.pinTab(tab.id, fromProject: project.id)
        let pinned = try #require(appState.pinnedProjectID)
        let notes = try markdownFolder().appendingPathComponent("notes.txt").path

        // Beside an open pinned tab, the editor is a split.
        let split = try actions.openFile(.init(file: notes, project: "pinned", tab: "1"))
        #expect(tab.splitRoot.findPane(id: split) != nil)

        appState.unloadPinnedTab(tab.id)
        #expect(appState.model.tabs(of: pinned).isEmpty)
        let refused = await failure { try actions.openFile(.init(file: notes, project: "pinned")) }
        #expect(refused?.code == "invalid_args")
        #expect(refused?.message == "no pinned tab is open, and your editor does not open in a pinned tab of its own")
        #expect(refused?.hint == "use --project to name another project")
        #expect(appState.model.tabs(of: pinned).isEmpty)
    }

    @Test
    func open_refuses_a_remote_pane_of_pinned() async throws {
        let (actions, appState, projectStore) = makeActions()
        let remote = seedProject(appState, projectStore, name: "box", path: "dev@box:/src", select: false)
        let tab = try #require(appState.liveTabs[remote.id]?.tabs.first)
        appState.pinTab(tab.id, fromProject: remote.id)
        let file = try markdownFolder().appendingPathComponent("README.md").path

        let refused = await failure { try actions.openFile(.init(file: file, project: "pinned", tab: "1")) }
        #expect(refused?.code == "invalid_args")
        #expect(refused?.message == "that pane is on a remote host, and macterm open opens files of this Mac")
        #expect(refused?.hint == "use --pane to name a local pane")
        #expect(tab.splitRoot.allPanes().count == 1)
    }

    @Test
    func open_refuses_a_remote_project() async throws {
        let (actions, appState, projectStore) = makeActions()
        let remote = seedProject(appState, projectStore, name: "box", path: "dev@box:/src", select: false)
        let file = try markdownFolder().appendingPathComponent("README.md").path

        let before = appState.model.tabs(of: remote.id).count
        let refused = await failure { try actions.openFile(.init(file: file, project: remote.name)) }
        #expect(refused?.code == "invalid_args")
        #expect(refused?.message == "box is a remote project, and macterm open opens files of this Mac")
        #expect(refused?.hint == "use --project to name a local project")
        #expect(appState.model.tabs(of: remote.id).count == before)
    }
}
