import Foundation
@testable import Macterm
import Testing

@MainActor
struct ControlHandlerTests {
    // MARK: - Setup helpers (a model of its own on a test server)

    private func makeAppState() -> AppState {
        TestModel.appState()
    }

    private func makeHandler(
        state: AppState? = nil,
        store: ProjectStore? = nil,
        remoteFolder: RemoteHosts.FolderCheck = .unreachable
    ) -> (ControlHandler, AppState, ProjectStore) {
        let appState = state ?? makeAppState()
        let projectStore = store ?? TestModel.projectStore(appState)
        // As `MactermApp` connects them: an added project gets its first tab.
        projectStore.onAdd = { [weak appState] in appState?.projectAdded($0) }
        let handler = ControlHandler(appState: appState, projectStore: projectStore) { _, _ in remoteFolder }
        return (handler, appState, projectStore)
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

    private func request(_ command: String, args: ControlArgs? = nil) -> ControlRequest {
        ControlRequest(command: command, args: args)
    }

    // MARK: - Envelope behavior

    @Test
    func unknown_command_yields_typed_error_with_hint() async {
        let (handler, _, _) = makeHandler()
        let response = await handler.handle(request("frobnicate"))
        #expect(!response.ok)
        #expect(response.error?.code == .unknownCommand)
        #expect(response.error?.action?.contains("--help") == true)
    }

    @Test
    func undecodable_data_yields_bad_request() async {
        let (handler, _, _) = makeHandler()
        let raw = await handler.handle(Data("not json\n".utf8))
        let response = try? ControlProtocol.decodeResponse(raw)
        #expect(response?.ok == false)
        #expect(response?.error?.code == .badRequest)
    }

    @Test
    func response_echoes_request_id() async {
        let (handler, _, _) = makeHandler()
        var req = request("status")
        req.id = "custom-id-123"
        let response = await handler.handle(req)
        #expect(response.id == "custom-id-123")
    }

    /// The version gate runs before dispatch: a client that needs a newer
    /// protocol gets a hard error, and a command with a side effect never
    /// executes (an older app would otherwise silently drop the field it
    /// can't honor — e.g. `--no-focus` selecting what the caller asked not to
    /// select).
    @Test
    func a_request_requiring_a_newer_protocol_fails_before_any_side_effect() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore, name: "target")
        let projectTabs = try #require(appState.liveTabs[project.id])
        let tabsBefore = projectTabs.tabs.count

        var req = request("tab.new", args: ControlArgs(project: project.name))
        req.v = ControlProtocol.version + 1
        let response = await handler.handle(req)

        #expect(!response.ok)
        #expect(response.error?.code == .unsupportedVersion)
        #expect(response.error?.action?.contains("upgrade") == true)
        #expect(projectTabs.tabs.count == tabsBefore, "the gate must run before dispatch")
    }

    // MARK: - status

    @Test
    func status_reports_pid_and_active_project() async {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore, name: "alpha")
        let response = await handler.handle(request("status"))
        #expect(response.ok)
        #expect(response.data?.status?.pid == getpid())
        #expect(response.data?.status?.activeProject == "alpha")
        #expect(response.data?.status?.activeProjectID == project.id.uuidString)
    }

    @Test
    func status_with_no_active_project_omits_it() async {
        let (handler, _, _) = makeHandler()
        let response = await handler.handle(request("status"))
        #expect(response.ok)
        #expect(response.data?.status?.activeProject == nil)
    }

    // MARK: - project.list

    @Test
    func project_list_marks_active_and_counts_tabs_of_a_project_never_selected() async {
        let (handler, appState, projectStore) = makeHandler()
        let selected = seedProject(appState, projectStore, name: "one")
        _ = seedProject(appState, projectStore, name: "two", select: false)
        let response = await handler.handle(request("project.list"))
        let projects = response.data?.projects
        #expect(projects?.count == 2)
        #expect(projects?.map(\.index) == [1, 2])
        let one = projects?.first { $0.name == "one" }
        let two = projects?.first { $0.name == "two" }
        #expect(one?.active == true)
        #expect(one?.id == selected.id.uuidString)
        #expect(one?.tabCount == 1)
        #expect(two?.active == false)
        #expect(two?.tabCount == 1)
    }

    /// The hidden projects of the model (design/010 §11) are not rows of
    /// `project list`: Pinned, Scratch Tabs, the quick terminal and each
    /// desktop widget. Their tabs do not move the indexes of the rows.
    @Test
    func project_list_has_no_hidden_project() async throws {
        let (handler, appState, projectStore) = makeHandler()
        appState.desktopScreens = { [DesktopScreen(name: "Test", visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875))] }
        appState.nativeDesktopWidgetFrames = { [] }
        let api = seedProject(appState, projectStore, name: "api")
        let tab = try #require(appState.liveTabs[api.id]?.tabs.first)
        appState.pinTab(tab.id, fromProject: api.id)
        _ = try #require(appState.createScratchTab(focus: false))
        _ = try #require(appState.quickTerminal.ensureTab())
        let widget = appState.createDesktopWidget()
        _ = seedProject(appState, projectStore, name: "web")
        #expect(appState.model.projects.count == 6)

        let response = await handler.handle(request("project.list"))

        let projects = try #require(response.data?.projects)
        #expect(projects.map(\.name) == ["api", "web"])
        #expect(projects.map(\.index) == [1, 2])
        let hidden = try [
            #require(appState.pinnedProjectID),
            #require(appState.scratchProjectID),
            #require(appState.model.project(alias: QuickTerminalService.alias)?.id),
            widget.id,
        ].map(\.uuidString)
        #expect(!projects.contains { hidden.contains($0.id) })
    }

    /// `--project pinned`, `--project scratch` and `--project quick` find
    /// the hidden project by its alias, in any case.
    @Test
    func a_hidden_project_resolves_by_its_alias() async throws {
        let (handler, appState, projectStore) = makeHandler()
        _ = seedProject(appState, projectStore, name: "api")
        let api = try #require(projectStore.projects.first)
        let tab = try #require(appState.liveTabs[api.id]?.tabs.first)
        appState.pinTab(tab.id, fromProject: api.id)
        _ = try #require(appState.createScratchTab(focus: false))
        let quickTab = try #require(appState.quickTerminal.ensureTab())

        let pinned = await handler.handle(request("tab.list", args: ControlArgs(project: "pinned")))
        #expect(pinned.data?.tabs?.map(\.id) == [tab.id.uuidString])
        let scratch = await handler.handle(request("tab.list", args: ControlArgs(project: "Scratch")))
        #expect(scratch.ok)
        #expect(scratch.data?.tabs?.count == 1)
        let quick = await handler.handle(request("tab.list", args: ControlArgs(project: "quick")))
        #expect(quick.data?.tabs?.map(\.id) == [quickTab.id.uuidString])
        let scratchID = try #require(appState.scratchProjectID)
        let byID = await handler.handle(request("tab.list", args: ControlArgs(project: scratchID.uuidString)))
        #expect(byID.data?.tabs?.count == 1)
    }

    /// `--project scratch` makes the scratch project when it is not there
    /// (#665): `tab new --project scratch` makes the first scratch tab.
    @Test
    func tab_new_in_scratch_makes_the_scratch_project() async throws {
        let (handler, appState, projectStore) = makeHandler()
        _ = seedProject(appState, projectStore, name: "api")
        #expect(appState.scratchProjectID == nil)

        let response = await handler.handle(request("tab.new", args: ControlArgs(project: "scratch")))

        #expect(response.ok)
        let scratchID = try #require(appState.scratchProjectID)
        #expect(appState.liveTabs[scratchID]?.tabs.count == 1)
        #expect(projectStore.projects.map(\.name) == ["api"])
    }

    @Test
    func project_list_indexes_every_project_in_tree_order_and_names_its_parent() async {
        let (handler, appState, projectStore) = makeHandler()
        _ = seedProject(appState, projectStore, name: "first")
        let work = seedProject(appState, projectStore, name: "Work", select: false)
        _ = seedProject(appState, projectStore, name: "last", select: false)
        let api = seedProject(appState, projectStore, name: "api", select: false)
        let handlers = seedProject(appState, projectStore, name: "handlers", select: false)
        #expect(projectStore.move(api.id, into: work.id))
        #expect(projectStore.move(handlers.id, into: api.id))

        let projects = await handler.handle(request("project.list")).data?.projects
        // The sidebar order: first, Work, api inside Work, handlers inside
        // api, last. A parent takes an index too.
        #expect(projects?.map(\.name) == ["first", "Work", "api", "handlers", "last"])
        #expect(projects?.map(\.index) == [1, 2, 3, 4, 5])
        // The parent is its path of names (`SidebarTree.pathName`).
        #expect(projects?.map(\.parent) == ["", "", "Work", "Work > api", ""])
        #expect(projects?.map(\.parentID) == ["", "", work.id.uuidString, api.id.uuidString, ""])

        let selected = await handler.handle(request("project.select", args: ControlArgs(project: "project:3")))
        #expect(selected.data?.projects?.first?.id == api.id.uuidString)
        #expect(selected.data?.projects?.first?.parent == "Work")
        let parent = await handler.handle(request("project.select", args: ControlArgs(project: "Work")))
        #expect(parent.data?.projects?.first?.id == work.id.uuidString)
    }

    @Test
    func one_name_in_two_parents_is_still_ambiguous() async {
        let (handler, appState, projectStore) = makeHandler()
        let work = seedProject(appState, projectStore, name: "Work")
        let home = seedProject(appState, projectStore, name: "Home", select: false)
        let one = seedProject(appState, projectStore, name: "api", select: false)
        let two = seedProject(appState, projectStore, name: "api", select: false)
        #expect(projectStore.move(one.id, into: work.id))
        #expect(projectStore.move(two.id, into: home.id))
        let response = await handler.handle(request("tab.list", args: ControlArgs(project: "api")))
        #expect(response.error?.code == .ambiguous)
        // A path of names finds each one, with or without the spaces, and a
        // tab names its project by the path.
        for (selector, id) in [("Work>api", one.id), ("Home > api", two.id)] {
            let tabs = await handler.handle(request("tab.list", args: ControlArgs(project: selector)))
            #expect(tabs.data?.tabs?.first?.parentID == id.uuidString, "\(selector)")
        }
        let tabs = await handler.handle(request("tab.list", args: ControlArgs(project: "Work>api")))
        #expect(tabs.data?.tabs?.first?.parent == "Work > api")
    }

    // MARK: - tab.list

    @Test
    func tab_list_defaults_to_active_project() async {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        appState.createTab(projectID: project.id, projectPath: project.path)
        let response = await handler.handle(request("tab.list"))
        let tabs = response.data?.tabs
        #expect(tabs?.count == 2)
        #expect(tabs?.map(\.index) == [1, 2])
        // createTab selects the new tab.
        #expect(tabs?.last?.active == true)
        #expect(tabs?.allSatisfy { $0.paneCount == 1 } == true)
    }

    @Test
    func tab_list_resolves_project_by_name_index_and_uuid() async {
        let (handler, appState, projectStore) = makeHandler()
        let first = seedProject(appState, projectStore, name: "first")
        let second = seedProject(appState, projectStore, name: "second")
        appState.createTab(projectID: second.id, projectPath: second.path)

        for selector in ["first", "project:1", "1", first.id.uuidString] {
            let response = await handler.handle(request("tab.list", args: ControlArgs(project: selector)))
            #expect(response.data?.tabs?.count == 1, "selector \(selector)")
        }
        let response = await handler.handle(request("tab.list", args: ControlArgs(project: "second")))
        #expect(response.data?.tabs?.count == 2)
    }

    @Test
    func tab_list_unknown_project_is_not_found() async {
        let (handler, appState, projectStore) = makeHandler()
        _ = seedProject(appState, projectStore)
        let response = await handler.handle(request("tab.list", args: ControlArgs(project: "ghost")))
        #expect(response.error?.code == .notFound)
    }

    @Test
    func tab_list_lists_the_first_tab_of_a_project_never_selected() async {
        let (handler, appState, projectStore) = makeHandler()
        _ = seedProject(appState, projectStore, name: "open")
        _ = seedProject(appState, projectStore, name: "cold", select: false)
        let response = await handler.handle(request("tab.list", args: ControlArgs(project: "cold")))
        #expect(response.ok)
        #expect(response.data?.tabs?.count == 1)
    }

    @Test
    func tab_list_of_a_project_with_no_folder_lists_no_tabs() async {
        // A project with no folder holds tabs as any project does
        // (design/010 §11): it has none until one is made, in home.
        let (handler, _, projectStore) = makeHandler()
        _ = projectStore.add(Project(name: "Work", path: ""))
        let response = await handler.handle(request("tab.list", args: ControlArgs(project: "Work")))
        #expect(response.error == nil)
        #expect(response.data?.tabs?.isEmpty == true)
    }

    @Test
    func no_active_project_is_not_found() async {
        let (handler, _, _) = makeHandler()
        let response = await handler.handle(request("tab.list"))
        #expect(response.error?.code == .notFound)
    }

    @Test
    func ambiguous_project_name_is_reported() async {
        let (handler, appState, projectStore) = makeHandler()
        _ = seedProject(appState, projectStore, name: "twin")
        _ = seedProject(appState, projectStore, name: "twin", select: false)
        let response = await handler.handle(request("tab.list", args: ControlArgs(project: "twin")))
        #expect(response.error?.code == .ambiguous)
    }

    // MARK: - pane.list

    @Test
    func pane_list_walks_splits_and_marks_focus() async {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        appState.splitPane(direction: .horizontal, projectID: project.id, projects: [project])
        let response = await handler.handle(request("pane.list"))
        let panes = response.data?.panes
        #expect(panes?.count == 2)
        #expect(panes?.map(\.index) == [1, 2])
        #expect(panes?.allSatisfy { $0.tabIndex == 1 } == true)
        // splitPane focuses the new (second) pane.
        #expect(panes?.filter(\.focused).count == 1)
        #expect(panes?.last?.focused == true)
        #expect(panes?.allSatisfy { $0.session.hasPrefix("macterm-") } == true)
        #expect(panes?.allSatisfy { $0.cwd == project.path } == true)
        #expect(panes?.allSatisfy { $0.state == "idle" } == true)
    }

    @Test
    func pane_list_reports_running_and_done_states() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        appState.isAppActive = { false }
        let pane = try #require(appState.liveTabs[project.id]?.activeTab?.splitRoot.allPanes().first)

        pane.receiveSessionStatus(MactermProtocol.Status(state: .running))
        var response = await handler.handle(request("pane.list"))
        #expect(response.data?.panes?.first?.state == "running")

        pane.receiveSessionStatus(MactermProtocol.Status(state: .done))
        pane.receiveAttention(MactermProtocol.Attention(unseen: true))
        response = await handler.handle(request("pane.list"))
        #expect(response.data?.panes?.first?.state == "done")
    }

    @Test
    func pane_list_scopes_to_a_tab_selector() async {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        appState.createTab(projectID: project.id, projectPath: project.path)
        appState.splitPane(direction: .vertical, projectID: project.id, projects: [project])

        let all = await handler.handle(request("pane.list"))
        #expect(all.data?.panes?.count == 3)

        let scoped = await handler.handle(request("pane.list", args: ControlArgs(tab: "tab:2")))
        #expect(scoped.data?.panes?.count == 2)

        let first = await handler.handle(request("pane.list", args: ControlArgs(tab: "1")))
        #expect(first.data?.panes?.count == 1)

        let missing = await handler.handle(request("pane.list", args: ControlArgs(tab: "9")))
        #expect(missing.error?.code == .notFound)
    }

    // MARK: - session.list / session.info

    private func stubZmx(
        _ appState: AppState,
        sessions: [SessionInfo]?
    ) {
        appState.sessionClient = SessionClient(
            runsSessions: { false },
            isBundled: { true },
            killSession: { _ in },
            killRemoteSession: { _, _ in },
            listSessions: { sessions },
            endV1Sessions: { _ in true }
        )
    }

    @Test
    func session_list_maps_entries_and_live_panes() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        let pane = try #require(appState.liveTabs[project.id]?.activeTab?.splitRoot.allPanes().first)
        stubZmx(
            appState,
            sessions: [
                SessionInfo(name: pane.sessionName, shellPID: 4242, clients: 1),
                SessionInfo(name: "macterm-orphan-aaaabbbbcccc"),
                SessionInfo(name: "macterm-exited-aaaabbbbcccc", isRunning: false),
            ]
        )
        let response = await handler.handle(request("session.list"))
        let sessions = response.data?.sessions
        #expect(sessions?.count == 2)
        let live = sessions?.first { $0.name == pane.sessionName }
        #expect(live?.paneID == pane.id.uuidString)
        #expect(live?.leaderPID == 4242)
        #expect(live?.clients == 1)
        let orphan = sessions?.first { $0.name == "macterm-orphan-aaaabbbbcccc" }
        #expect(orphan?.paneID == nil)
    }

    @Test
    func session_list_probe_failure_is_internal_error() async {
        let (handler, appState, _) = makeHandler()
        stubZmx(appState, sessions: nil)
        let response = await handler.handle(request("session.list"))
        #expect(response.error?.code == .internalError)
    }

    @Test
    func session_info_finds_by_name_or_404s() async {
        let (handler, appState, _) = makeHandler()
        stubZmx(appState, sessions: [SessionInfo(name: "macterm-x-000011112222")])

        let hit = await handler.handle(request("session.info", args: ControlArgs(session: "macterm-x-000011112222")))
        #expect(hit.ok)
        #expect(hit.data?.sessions?.count == 1)

        let miss = await handler.handle(request("session.info", args: ControlArgs(session: "macterm-y-000011112222")))
        #expect(miss.error?.code == .notFound)

        let empty = await handler.handle(request("session.info"))
        #expect(empty.error?.code == .badRequest)
    }

    // MARK: - project.create / project.select

    @Test
    func project_create_adds_and_optionally_selects() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-create-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let created = await handler.handle(request(
            "project.create", args: ControlArgs(path: dir.path, name: "fresh", select: true)
        ))
        #expect(created.ok)
        let info = created.data?.projects?.first
        #expect(info?.name == "fresh")
        #expect(info?.active == true)
        #expect(info?.tabCount == 1)
        #expect(projectStore.projects.count == 1)
        #expect(appState.activeProjectID?.uuidString == info?.id)

        // Not idempotent (one-project-per-directory removed): the same path
        // adds a distinct project rather than returning the existing one.
        let again = await handler.handle(request("project.create", args: ControlArgs(path: dir.path)))
        #expect(again.data?.projects?.first?.id != info?.id)
        #expect(projectStore.projects.count == 2)
    }

    /// `--parent` is New Project Inside: the new project is the last child
    /// of the parent. The pinned and the scratch tabs cannot be a parent.
    @Test
    func project_create_puts_the_project_in_a_parent() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let parent = seedProject(appState, projectStore, name: "Work")
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-create-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func create(parent: String) async -> ControlResponse {
            var args = ControlArgs(path: dir.path, name: "api")
            args.parent = parent
            return await handler.handle(request("project.create", args: args))
        }

        for selector in ["project:1", parent.id.uuidString] {
            let created = await create(parent: selector)
            #expect(created.data?.projects?.first?.parentID == parent.id.uuidString, "\(selector)")
        }
        let created = await create(parent: "Work")
        #expect(created.ok, "\(String(describing: created.error))")
        let info = try #require(created.data?.projects?.first)
        #expect(info.parentID == parent.id.uuidString)
        #expect(info.parent == "Work")
        #expect(try projectStore.row(#require(UUID(uuidString: info.id)))?.parent == parent.id)

        for selector in ["ghost", "pinned", "scratch"] {
            #expect(await !create(parent: selector).ok, "\(selector)")
        }
        #expect(projectStore.projects.count == 4)
    }

    @Test
    func project_create_rejects_bad_paths() async {
        let (handler, _, projectStore) = makeHandler()
        let relative = await handler.handle(request("project.create", args: ControlArgs(path: "dev/api")))
        #expect(relative.error?.code == .badRequest)
        let missing = await handler.handle(request(
            "project.create", args: ControlArgs(path: "/nonexistent-\(UUID().uuidString)")
        ))
        #expect(missing.error?.code == .notFound)
        let empty = await handler.handle(request("project.create"))
        #expect(empty.error?.code == .badRequest)
        #expect(projectStore.projects.isEmpty)
    }

    @Test
    func project_create_accepts_a_remote_spec_verbatim_when_the_folder_is_on_the_host() async {
        // A remote spec is stored verbatim, with no local canonicalization.
        // The host gets the folder and the destination as typed.
        var asked: [String] = []
        let appState = makeAppState()
        let projectStore = TestModel.projectStore(appState)
        let handler = ControlHandler(appState: appState, projectStore: projectStore) { folder, destination in
            asked.append("\(destination) \(folder)")
            return .exists
        }
        let response = await handler.handle(request(
            "project.create", args: ControlArgs(path: "dev@host:~/dev/api")
        ))
        #expect(response.ok)
        #expect(asked == ["dev@host ~/dev/api"])
        #expect(projectStore.projects.first?.path == "dev@host:~/dev/api")
        #expect(projectStore.projects.first?.isRemote == true)
    }

    @Test
    func project_create_refuses_a_remote_folder_that_is_missing_or_a_host_that_does_not_answer() async {
        // 0358: nothing is added when the folder is not on the host, or when
        // the host cannot be reached.
        for (check, code) in [(RemoteHosts.FolderCheck.missing, ControlErrorCode.notFound), (.unreachable, .internalError)] {
            let (handler, _, projectStore) = makeHandler(remoteFolder: check)
            let response = await handler.handle(request(
                "project.create", args: ControlArgs(path: "host:/srv/none")
            ))
            #expect(!response.ok)
            #expect(response.error?.code == code)
            #expect(projectStore.projects.isEmpty)
        }
    }

    @Test
    func project_create_checks_no_host_for_a_bad_name() async {
        var asked = false
        let appState = makeAppState()
        let projectStore = TestModel.projectStore(appState)
        let handler = ControlHandler(appState: appState, projectStore: projectStore) { _, _ in
            asked = true
            return .exists
        }
        let response = await handler.handle(request(
            "project.create", args: ControlArgs(path: "host:/srv", name: " ")
        ))
        #expect(!response.ok)
        #expect(!asked)
    }

    @Test
    func project_create_refuses_a_reserved_name() async throws {
        // `resolveProject` matches the pinned project's name before any
        // project's, so a project created under it could never be targeted by
        // name — the state `project.rename` refuses. A typed `--name` gets the
        // same refusal, in every spelling the resolver would match.
        let (handler, _, projectStore) = makeHandler()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-create-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        for name in ["Pinned", "pinned", " PINNED ", "\tpinned\n"] {
            let response = await handler.handle(request(
                "project.create", args: ControlArgs(path: dir.path, name: name)
            ))
            #expect(response.error?.code == .badRequest)
            #expect(response.error?.message == "\"Pinned\" is a reserved name for the pinned tabs")
        }
        #expect(projectStore.projects.isEmpty)
    }

    @Test
    func project_create_refuses_a_name_with_a_separator() async throws {
        let (handler, _, projectStore) = makeHandler()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-create-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        for name in ["Work>api", ">", "api >"] {
            let response = await handler.handle(request(
                "project.create", args: ControlArgs(path: dir.path, name: name)
            ))
            #expect(response.error?.code == .badRequest)
            #expect(response.error?.message == "a project name cannot contain \">\"")
        }
        #expect(projectStore.projects.isEmpty)
    }

    @Test
    func project_create_trims_a_padded_name() async throws {
        // The trim `project.rename` applies: padding doesn't show in the
        // sidebar or `project list`, so it must not be part of the name.
        let (handler, _, projectStore) = makeHandler()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-create-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let response = await handler.handle(request(
            "project.create", args: ControlArgs(path: dir.path, name: "  api \t\n")
        ))
        #expect(response.ok)
        #expect(response.data?.projects?.first?.name == "api")
        #expect(projectStore.projects.map(\.name) == ["api"])
    }

    @Test
    func project_create_refuses_an_empty_name() async throws {
        // Refused as `project.rename` refuses it, not read as "no name":
        // leaving `--name` out already means that, so an empty value is a
        // mistake — typically `--name "$NAME"` with the variable unset.
        let (handler, _, projectStore) = makeHandler()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-create-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        for name in ["", "   ", "\n\t"] {
            let response = await handler.handle(request(
                "project.create", args: ControlArgs(path: dir.path, name: name)
            ))
            #expect(response.error?.code == .badRequest)
            #expect(response.error?.message == "project name cannot be empty")
        }
        #expect(projectStore.projects.isEmpty)

        // Leaving the flag out still names the project after its directory.
        let unnamed = await handler.handle(request("project.create", args: ControlArgs(path: dir.path)))
        #expect(unnamed.data?.projects?.first?.name == dir.lastPathComponent)
    }

    @Test
    func project_create_disambiguates_a_reserved_directory_name() async throws {
        // Nobody typed this name — it is the folder's — so refusing it would
        // make a folder called Pinned impossible to add. It takes the numeric
        // suffix the layout file already gets (`pinned_2.yaml`) instead.
        let (handler, appState, projectStore) = makeHandler()
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-create-\(UUID().uuidString)", isDirectory: true)
        let dir = parent.appendingPathComponent("Pinned", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }

        let created = await handler.handle(request("project.create", args: ControlArgs(path: dir.path)))
        #expect(created.ok)
        #expect(created.data?.projects?.first?.name == "Pinned 2")
        let project = try #require(projectStore.projects.first)

        // Reachable by the name it was given…
        let byName = await handler.handle(request("project.select", args: ControlArgs(project: project.name)))
        #expect(byName.data?.projects?.first?.id == project.id.uuidString)
        #expect(appState.activeProjectID == project.id)
        // …while `pinned` still means the pinned project, first.
        let pinned = await handler.handle(request("project.select", args: ControlArgs(project: "Pinned")))
        #expect(pinned.data?.projects?.first?.id == appState.pinnedProjectID?.uuidString)
    }

    @Test
    func project_select_switches_active() async {
        let (handler, appState, projectStore) = makeHandler()
        _ = seedProject(appState, projectStore, name: "one")
        let two = seedProject(appState, projectStore, name: "two", select: false)
        let response = await handler.handle(request("project.select", args: ControlArgs(project: "two")))
        #expect(response.ok)
        #expect(appState.activeProjectID == two.id)

        let empty = await handler.handle(request("project.select"))
        #expect(empty.error?.code == .badRequest)
    }

    // MARK: - project:N refs

    // A single-project reply carries its project's `project list` position,
    // which the CLI prints as the `project:N` ref. Each project under test
    // sits past position 1 (the pinned project has none), where a reply
    // numbered from its own rows would still read `project:1`.

    @Test
    func project_create_reports_its_list_index() async throws {
        let (handler, appState, projectStore) = makeHandler()
        _ = seedProject(appState, projectStore, name: "api")
        _ = seedProject(appState, projectStore, name: "tools", select: false)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-create-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let response = await handler.handle(request("project.create", args: ControlArgs(path: dir.path, name: "fresh")))
        #expect(response.data?.projects?.map(\.index) == [3])
    }

    @Test
    func project_select_reports_its_list_index() async throws {
        let (handler, appState, projectStore) = makeHandler()
        _ = seedProject(appState, projectStore, name: "api")
        let tools = seedProject(appState, projectStore, name: "tools", select: false)

        let response = await handler.handle(request("project.select", args: ControlArgs(project: "tools")))
        let index = try #require(response.data?.projects?.first?.index)
        #expect(index == 2)

        // The ref selects the project it was reported for.
        let again = await handler.handle(request("project.select", args: ControlArgs(project: "project:\(index)")))
        #expect(again.data?.projects?.first?.id == tools.id.uuidString)
    }

    @Test
    func project_rename_reports_its_list_index() async {
        let (handler, appState, projectStore) = makeHandler()
        _ = seedProject(appState, projectStore, name: "api")
        _ = seedProject(appState, projectStore, name: "tools", select: false)

        let response = await handler.handle(request("project.rename", args: ControlArgs(project: "tools", name: "tooling")))
        #expect(response.data?.projects?.map(\.index) == [2])
    }

    @Test
    func project_select_pinned_reports_no_index() async {
        // The pinned project is not a `project list` row, so any index
        // reported for it would name the project at that position instead.
        let (handler, appState, projectStore) = makeHandler()
        _ = seedProject(appState, projectStore, name: "api")

        let response = await handler.handle(request("project.select", args: ControlArgs(project: "pinned")))
        #expect(response.ok)
        #expect(response.data?.projects?.first?.id == appState.pinnedProjectID?.uuidString)
        #expect(response.data?.projects?.first?.index == nil)
    }

    // MARK: - project.rename / project.remove

    @Test
    func project_rename_updates_name_and_persists() async {
        let (handler, appState, projectStore) = makeHandler()
        _ = seedProject(appState, projectStore, name: "alpha")

        let response = await handler.handle(request("project.rename", args: ControlArgs(project: "alpha", name: "beta")))
        #expect(response.ok)
        #expect(response.data?.projects?.first?.name == "beta")
        #expect(projectStore.projects.first?.name == "beta")
    }

    @Test
    func project_rename_trims_whitespace() async {
        let (handler, appState, projectStore) = makeHandler()
        _ = seedProject(appState, projectStore, name: "alpha")

        let response = await handler.handle(request("project.rename", args: ControlArgs(project: "alpha", name: "  trimmed  ")))
        #expect(response.ok)
        #expect(projectStore.projects.first?.name == "trimmed")
    }

    @Test
    func project_rename_validates_arguments() async {
        let (handler, appState, projectStore) = makeHandler()
        _ = seedProject(appState, projectStore, name: "alpha")

        // Missing project
        let noProject = await handler.handle(request("project.rename", args: ControlArgs(name: "beta")))
        #expect(noProject.error?.code == .badRequest)

        // Missing name
        let noName = await handler.handle(request("project.rename", args: ControlArgs(project: "alpha")))
        #expect(noName.error?.code == .badRequest)

        // Empty name
        let empty = await handler.handle(request("project.rename", args: ControlArgs(project: "alpha", name: "   ")))
        #expect(empty.error?.code == .badRequest)
        #expect(empty.error?.message == "project name cannot be empty")

        // Reject pinned sentinel
        let pinned = await handler.handle(request("project.rename", args: ControlArgs(project: "pinned", name: "custom")))
        #expect(pinned.error?.code == .badRequest)

        // Refuse the sentinel's display name: `resolveProject` matches it
        // before any user project, so allowing it would strand this project's
        // name selector on the pinned project.
        let reserved = await handler.handle(request("project.rename", args: ControlArgs(project: "alpha", name: "Pinned")))
        #expect(reserved.error?.code == .badRequest)
        #expect(reserved.error?.message == "\"Pinned\" is a reserved name for the pinned tabs")
        let reservedCase = await handler.handle(request("project.rename", args: ControlArgs(project: "alpha", name: " pInNeD ")))
        #expect(reservedCase.error?.code == .badRequest)
        let separator = await handler.handle(request("project.rename", args: ControlArgs(project: "alpha", name: "Work>api")))
        #expect(separator.error?.code == .badRequest)
        #expect(separator.error?.message == "a project name cannot contain \">\"")
        #expect(projectStore.projects.first?.name == "alpha")

        // Unknown project
        let unknown = await handler.handle(request("project.rename", args: ControlArgs(project: "nonexistent", name: "beta")))
        #expect(unknown.error?.code == .notFound)
    }

    @Test
    func project_remove_deletes_the_project_and_its_tabs() async {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore, name: "alpha")
        #expect(projectStore.projects.count == 1)
        #expect(appState.liveTabs[project.id] != nil)

        let response = await handler.handle(request("project.remove", args: ControlArgs(project: "alpha")))
        #expect(response.ok)
        #expect(projectStore.projects.isEmpty)
        #expect(appState.liveTabs[project.id] == nil)
    }

    @Test
    func project_remove_also_removes_the_projects_inside() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore, name: "alpha")
        let child = try #require(projectStore.create(name: "child", path: "/tmp/child", parent: project.id))
        _ = projectStore.create(name: "grandchild", path: "/tmp/grandchild", parent: child.id)

        let response = await handler.handle(request("project.remove", args: ControlArgs(project: "alpha")))
        #expect(response.ok)
        #expect(projectStore.projects.isEmpty)
    }

    @Test
    func project_remove_refuses_when_a_project_inside_is_busy() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore, name: "alpha", select: false)
        let child = try #require(projectStore.create(name: "child", path: "/tmp/child", parent: project.id))
        appState.selectProject(child)
        appState.paneNeedsConfirmClose = { _ in true }

        let refused = await handler.handle(request("project.remove", args: ControlArgs(project: "alpha")))
        #expect(refused.error?.code == .busy)
        #expect(projectStore.projects.count == 2)

        let forced = await handler.handle(request("project.remove", args: ControlArgs(project: "alpha", force: true)))
        #expect(forced.ok)
        #expect(projectStore.projects.isEmpty)
    }

    @Test
    func project_remove_of_a_project_never_selected_succeeds() async {
        let (handler, appState, projectStore) = makeHandler()
        _ = seedProject(appState, projectStore, name: "alpha", select: false)
        #expect(projectStore.projects.count == 1)

        let response = await handler.handle(request("project.remove", args: ControlArgs(project: "alpha")))
        #expect(response.ok)
        #expect(projectStore.projects.isEmpty)
    }

    @Test
    func project_remove_rejects_pinned_project() async {
        let (handler, _, _) = makeHandler()
        let response = await handler.handle(request("project.remove", args: ControlArgs(project: "pinned")))
        #expect(response.error?.code == .badRequest)
    }

    @Test
    func project_remove_validates_arguments() async {
        let (handler, _, _) = makeHandler()
        let empty = await handler.handle(request("project.remove"))
        #expect(empty.error?.code == .badRequest)

        let blank = await handler.handle(request("project.remove", args: ControlArgs(project: "   ")))
        #expect(blank.error?.code == .badRequest)

        let unknown = await handler.handle(request("project.remove", args: ControlArgs(project: "nonexistent")))
        #expect(unknown.error?.code == .notFound)
    }

    // MARK: - tab.new / tab.select / tab.close

    @Test
    func tab_new_creates_selects_and_reports() async throws {
        let (handler, appState, projectStore) = makeHandler()
        appState.newTabInheritsWorkingDirectory = { true }
        let project = seedProject(appState, projectStore, name: "target", path: "/target-project")
        let targetPane = try #require(appState.liveTabs[project.id]?.activeTab?.focusedPane)
        SurfaceRegistry.shared.ensureView(of: targetPane).currentPwd = "/target-project/src"
        let activeProject = seedProject(appState, projectStore, name: "active", path: "/active-project")
        let activePane = try #require(appState.liveTabs[activeProject.id]?.activeTab?.focusedPane)
        SurfaceRegistry.shared.ensureView(of: activePane).currentPwd = "/active-project/elsewhere"

        let response = await handler.handle(request(
            "tab.new",
            args: ControlArgs(project: project.id.uuidString, run: "btop")
        ))
        #expect(response.ok)
        let info = try #require(response.data?.tabs?.first)
        #expect(info.index == 2)
        #expect(info.active == true)
        let projectTabs = try #require(appState.liveTabs[project.id])
        #expect(projectTabs.tabs.count == 2)
        let newPane = try #require(projectTabs.tabs.last?.focusedPane)
        #expect(newPane.projectPath == "/target-project/src")
        #expect(newPane.sessionSlug == "target-project")
        // The declared command reaches the new tab's pane (spawns via
        // initial_input when the surface is created).
        #expect(newPane.start == .typed("btop"))
    }

    @Test(arguments: ["tab.new", "pane.split"], [false, true])
    func remote_creation_warms_without_selecting_the_project(
        command: String, focus: Bool
    ) async throws {
        let (handler, appState, projectStore) = makeHandler()
        _ = seedProject(appState, projectStore, name: "local")
        let selected = appState.activeProjectID
        // Added but never opened: it has its first tab, and no window shows it.
        let remote = try #require(projectStore.add(Project(name: "remote", path: "host:~/repo")))
        let projectTabs = try #require(appState.liveTabs[remote.id])
        var warmed: [UUID] = []
        appState.incubatePane = { pane in warmed.append(pane.id) }

        let response = await handler.handle(request(command, args: ControlArgs(
            project: remote.id.uuidString, focus: focus
        )))

        #expect(response.ok)
        let child: Pane
        if command == "tab.new" {
            child = try #require(projectTabs.tabs.last?.focusedPane)
        } else {
            let childID = try #require(response.data?.panes?.first?.id)
            child = try #require(projectTabs.activeTab?.splitRoot.allPanes().first { $0.id.uuidString == childID })
        }
        #expect(child.isRemote)
        #expect(warmed == (focus ? [] : [child.id]))
        #expect(appState.activeProjectID == selected)
    }

    /// The caller's project may be visible in another window, while the key
    /// window is on a different tab or project. Neither window may follow the
    /// child, even transiently, and a hidden child still needs a live shell.
    @Test(arguments: ["tab.new", "pane.split"], [false, true])
    func background_creation_preserves_all_selections_and_warms_only_the_child(
        command: String, otherProject: Bool
    ) async throws {
        let (handler, appState, projectStore) = makeHandler()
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

        let args = command == "tab.new"
            ? ControlArgs(project: project.id.uuidString, run: "echo child", focus: false)
            : ControlArgs(session: source.sessionName, run: "echo child", focus: false, direction: "down")
        let response = await handler.handle(request(command, args: args))

        #expect(response.ok)
        let child: Pane
        if command == "tab.new" {
            let info = try #require(response.data?.tabs?.first)
            #expect(!info.active)
            let tab = try #require(projectTabs.tabs.first { $0.id.uuidString == info.id })
            child = try #require(tab.focusedPane)
            #expect(projectTabs.recencyOrder() == recency + [tab.id])
        } else {
            let info = try #require(response.data?.panes?.first)
            #expect(!info.focused)
            child = try #require(sourceTab.splitRoot.allPanes().first { $0.id.uuidString == info.id })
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

    @Test(arguments: ["tab.new", "pane.split"], [false, true])
    func background_shell_exit_closes_the_child_without_a_visit(command: String, pinned: Bool) async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        let activeProject = appState.activeProjectID
        appState.incubatePane = { _ = SurfaceRegistry.shared.ensureView(of: $0) }
        let projectID = try pinned ? #require(appState.ensurePinnedProject()) : project.id
        // A split needs a source; create it in the background too.
        let created = await handler.handle(request("tab.new", args: ControlArgs(
            project: projectID.uuidString, focus: false
        )))
        let info = try #require(created.data?.tabs?.first)
        let tabID = try #require(UUID(uuidString: info.id))
        let projectTabs = try #require(appState.liveTabs[projectID])
        let tab = try #require(projectTabs.tabs.first { $0.id == tabID })
        let source = try #require(tab.focusedPane)
        let selected = projectTabs.activeTabID
        var child = source
        if command == "pane.split" {
            let split = await handler.handle(request("pane.split", args: ControlArgs(
                session: source.sessionName, focus: false
            )))
            #expect(split.ok)
            let childID = try #require(split.data?.panes?.first?.id)
            child = try #require(tab.splitRoot.allPanes().first { $0.id.uuidString == childID })
        }
        let exit = try #require(SurfaceRegistry.shared.view(of: child)?.onProcessExit)

        exit()
        // The asynchronous libghostty callback may be delivered twice.
        exit()

        #expect(appState.activeProjectID == activeProject)
        let expectedSelection = command == "tab.new" && selected == tabID ? nil : selected
        #expect(projectTabs.activeTabID == expectedSelection)
        if command == "pane.split" {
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
    func background_split_of_a_remote_tab_warms_only_the_new_pane() async throws {
        let (handler, appState, projectStore) = makeHandler()
        appState.sessionClient = .noop
        let remote = try #require(projectStore.add(Project(name: "remote", path: "host:~/repo")))
        let projectTabs = try #require(appState.liveTabs[remote.id])
        let tab = try #require(projectTabs.activeTab)
        appState.splitPane(direction: .horizontal, projectID: remote.id, projects: projectStore.projects)
        var warmed: [UUID] = []
        appState.incubatePane = { warmed.append($0.id) }

        let response = await handler.handle(request("pane.split", args: ControlArgs(
            project: remote.id.uuidString, focus: false
        )))

        #expect(response.ok)
        // Only the new pane starts. The others start when the project is
        // selected.
        #expect(warmed.count == 1)
        #expect(tab.splitRoot.allPanes().count == 3)
        #expect(appState.activeProjectID == nil)
    }

    @Test(arguments: ["tab.new", "pane.split"], [nil, true] as [Bool?])
    func foreground_creation_still_selects_without_incubation(command: String, focus: Bool?) async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        let projectTabs = try #require(appState.liveTabs[project.id])
        let tab = try #require(projectTabs.activeTab)
        let previous = tab.focusedPaneID
        var warmed: [UUID] = []
        appState.incubatePane = { warmed.append($0.id) }

        let response = await handler.handle(request(command, args: ControlArgs(focus: focus)))

        #expect(response.ok)
        #expect(warmed.isEmpty)
        if command == "tab.new" {
            #expect(response.data?.tabs?.first?.active == true)
            #expect(projectTabs.activeTabID != tab.id)
        } else {
            #expect(response.data?.panes?.first?.focused == true)
            #expect(tab.focusedPaneID != previous)
        }
    }

    @Test
    func tab_select_activates_by_index() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        appState.createTab(projectID: project.id, projectPath: project.path)
        let projectTabs = try #require(appState.liveTabs[project.id])
        let firstID = try #require(projectTabs.tabs.first?.id)

        let response = await handler.handle(request("tab.select", args: ControlArgs(tab: "tab:1")))
        #expect(response.ok)
        #expect(projectTabs.activeTabID == firstID)

        let empty = await handler.handle(request("tab.select"))
        #expect(empty.error?.code == .badRequest)
    }

    @Test
    func tab_close_removes_tab_and_kills_sessions() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        appState.createTab(projectID: project.id, projectPath: project.path)
        let projectTabs = try #require(appState.liveTabs[project.id])
        #expect(projectTabs.tabs.count == 2)

        let response = await handler.handle(request("tab.close", args: ControlArgs(tab: "tab:2")))
        #expect(response.ok)
        #expect(projectTabs.tabs.count == 1)

        let empty = await handler.handle(request("tab.close"))
        #expect(empty.error?.code == .badRequest)
    }

    // MARK: - tab.move (#224)

    /// `slot` is the tab's FINAL position, in both directions — the toward-end
    /// case is the one that would regress if the handler ever passed the slot
    /// straight into `the server's `tab.move``'s pre-removal drop-offset coordinates
    /// (the tab would land one slot short).
    @Test
    func tab_move_places_tab_at_final_slot_in_both_directions() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        appState.createTab(projectID: project.id, projectPath: project.path)
        appState.createTab(projectID: project.id, projectPath: project.path)
        let projectTabs = try #require(appState.liveTabs[project.id])
        let ids = projectTabs.tabs.map(\.id)
        #expect(ids.count == 3)

        // Toward the front: third tab to slot 1.
        let front = await handler.handle(request("tab.move", args: ControlArgs(tab: "tab:3", slot: 1)))
        #expect(front.ok)
        #expect(front.data?.tabs?.first?.index == 1)
        #expect(projectTabs.tabs.map(\.id) == [ids[2], ids[0], ids[1]])

        // Toward the end: first tab (the just-moved one) to the last slot.
        let back = await handler.handle(request("tab.move", args: ControlArgs(tab: "tab:1", slot: 3)))
        #expect(back.ok)
        #expect(back.data?.tabs?.first?.index == 3)
        #expect(projectTabs.tabs.map(\.id) == ids)

        // Selection keys on the tab's UUID, so it follows the tab, not the slot.
        #expect(projectTabs.activeTabID == ids[2])
    }

    @Test
    func tab_move_same_slot_is_an_ok_noop() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        appState.createTab(projectID: project.id, projectPath: project.path)
        let projectTabs = try #require(appState.liveTabs[project.id])
        let before = projectTabs.tabs.map(\.id)

        let response = await handler.handle(request("tab.move", args: ControlArgs(tab: "tab:2", slot: 2)))
        #expect(response.ok)
        #expect(response.data?.tabs?.first?.index == 2)
        #expect(projectTabs.tabs.map(\.id) == before)
    }

    @Test
    func tab_move_validates_selector_and_slot() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        appState.createTab(projectID: project.id, projectPath: project.path)
        let projectTabs = try #require(appState.liveTabs[project.id])
        let before = projectTabs.tabs.map(\.id)

        let noTab = await handler.handle(request("tab.move", args: ControlArgs(slot: 1)))
        #expect(noTab.error?.code == .badRequest)

        let noSlot = await handler.handle(request("tab.move", args: ControlArgs(tab: "tab:1")))
        #expect(noSlot.error?.code == .badRequest)

        // Out-of-range slots are rejected, never silently clamped.
        for slot in [0, 3] {
            let outOfRange = await handler.handle(request("tab.move", args: ControlArgs(tab: "tab:1", slot: slot)))
            #expect(outOfRange.error?.code == .badRequest, "slot \(slot)")
        }

        let unknown = await handler.handle(request("tab.move", args: ControlArgs(tab: "tab:9", slot: 1)))
        #expect(unknown.error?.code == .notFound)

        #expect(projectTabs.tabs.map(\.id) == before)
    }

    /// `--to-project` is Move to Project: the tab goes to the end of the
    /// tabs of the destination, with its panes; the old slot argument then
    /// orders it there.
    @Test
    func tab_move_to_project_moves_the_tab_and_orders_it_with_a_slot() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let source = seedProject(appState, projectStore, name: "api")
        appState.createTab(projectID: source.id, projectPath: source.path)
        let destination = seedProject(appState, projectStore, name: "web", select: false)
        appState.createTab(projectID: destination.id, projectPath: destination.path)
        let from = try #require(appState.liveTabs[source.id])
        let to = try #require(appState.liveTabs[destination.id])
        let moving = from.tabs[1].id
        let pane = try #require(from.tabs[1].splitRoot.allPanes().first)
        let before = to.tabs.map(\.id)
        #expect(before.count == 2)

        let moved = await handler.handle(request(
            "tab.move", args: { var a = ControlArgs(project: "api", tab: "tab:2")
                a.toProject = "web"
                return a
            }()
        ))
        #expect(moved.ok, "\(String(describing: moved.error))")
        #expect(moved.data?.tabs?.first?.index == 3)
        #expect(moved.data?.tabs?.first?.parentID == destination.id.uuidString)
        #expect(to.tabs.map(\.id) == before + [moving])
        #expect(!from.tabs.contains { $0.id == moving })
        #expect(pane.projectID == destination.id)

        // Back, to the first slot of the source.
        let back = await handler.handle(request(
            "tab.move",
            args: { var a = ControlArgs(project: "web", tab: "tab:3", slot: 1)
                a.toProject = "api"
                return a
            }()
        ))
        #expect(back.ok, "\(String(describing: back.error))")
        #expect(back.data?.tabs?.first?.index == 1)
        #expect(from.tabs.first?.id == moving)
        #expect(to.tabs.map(\.id) == before)
    }

    /// The destination takes every project selector. Its own project with a
    /// slot is a plain reorder.
    @Test
    func tab_move_to_project_takes_a_uuid_or_an_index_and_its_own_project_reorders() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let source = seedProject(appState, projectStore, name: "api")
        appState.createTab(projectID: source.id, projectPath: source.path)
        let destination = seedProject(appState, projectStore, name: "web", select: false)
        let from = try #require(appState.liveTabs[source.id])
        let to = try #require(appState.liveTabs[destination.id])
        let ids = from.tabs.map(\.id)

        func move(_ tab: String, in project: String, to target: String, slot: Int? = nil) async -> ControlResponse {
            var args = ControlArgs(project: project, tab: tab, slot: slot)
            args.toProject = target
            return await handler.handle(request("tab.move", args: args))
        }
        let byIndex = await move("tab:2", in: "api", to: "project:2")
        #expect(byIndex.ok, "\(String(describing: byIndex.error))")
        #expect(to.tabs.last?.id == ids[1])
        let byID = await move("tab:2", in: "web", to: source.id.uuidString)
        #expect(byID.ok, "\(String(describing: byID.error))")
        #expect(from.tabs.map(\.id) == ids)

        let reorder = await move("tab:2", in: "api", to: "api", slot: 1)
        #expect(reorder.ok, "\(String(describing: reorder.error))")
        #expect(from.tabs.map(\.id) == [ids[1], ids[0]])
    }

    /// The whole request is checked before the first change: a bad slot or
    /// destination leaves the tab where it was.
    @Test
    func tab_move_to_project_refuses_a_bad_destination_or_slot_with_no_change() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let source = seedProject(appState, projectStore, name: "api")
        appState.createTab(projectID: source.id, projectPath: source.path)
        _ = seedProject(appState, projectStore, name: "web", select: false)
        let from = try #require(appState.liveTabs[source.id])
        let before = from.tabs.map(\.id)

        func move(to destination: String, slot: Int? = nil) async -> ControlResponse {
            var args = ControlArgs(project: "api", tab: "tab:2", slot: slot)
            args.toProject = destination
            return await handler.handle(request("tab.move", args: args))
        }
        // "web" has one tab, so with the moved tab the slots are 1 and 2.
        #expect(await move(to: "web", slot: 3).error?.code == .badRequest)
        #expect(await move(to: "web", slot: 0).error?.code == .badRequest)
        #expect(await move(to: "api").error?.code == .badRequest)
        #expect(await move(to: "ghost").error?.code == .notFound)
        // The pinned and the scratch tabs are not projects of the tree.
        #expect(await move(to: "pinned").error?.code == .badRequest)
        #expect(await move(to: "scratch").error?.code == .badRequest)
        #expect(from.tabs.map(\.id) == before)
    }

    /// `tab list` names a tab's project with the fields that `project list`
    /// names a parent with.
    @Test
    func tab_list_names_the_project_of_each_tab() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore, name: "api")
        let response = await handler.handle(request("tab.list"))
        let tab = try #require(response.data?.tabs?.first)
        #expect(tab.parent == "api")
        #expect(tab.parentID == project.id.uuidString)
    }

    // MARK: - tab.rename

    @Test
    func tab_rename_sets_custom_title_and_persists() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        let projectTabs = try #require(appState.liveTabs[project.id])
        let tab = try #require(projectTabs.tabs.first)
        #expect(tab.customTitle == nil)

        let response = await handler.handle(request("tab.rename", args: ControlArgs(tab: "tab:1", title: "Auth Worker")))
        #expect(response.ok)
        #expect(response.data?.tabs?.first?.title == "Auth Worker")
        #expect(tab.customTitle == "Auth Worker")
        #expect(tab.sidebarTitle == "Auth Worker")
    }

    @Test
    func tab_rename_reset_clears_custom_title_and_restores_auto_title() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        let projectTabs = try #require(appState.liveTabs[project.id])
        let tab = try #require(projectTabs.tabs.first)
        appState.writer.tabSet(tab.id, title: "Custom Name")

        let response = await handler.handle(request("tab.rename", args: ControlArgs(tab: "tab:1", reset: true)))
        #expect(response.ok)
        #expect(tab.customTitle == nil)
        #expect(tab.sidebarTitle == tab.autoTitle)
    }

    @Test
    func tab_rename_trims_whitespace() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        let projectTabs = try #require(appState.liveTabs[project.id])
        let tab = try #require(projectTabs.tabs.first)

        let response = await handler.handle(request("tab.rename", args: ControlArgs(tab: "tab:1", title: "  Trimmed Title  ")))
        #expect(response.ok)
        #expect(tab.customTitle == "Trimmed Title")
    }

    @Test
    func tab_rename_validates_arguments() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        _ = try #require(appState.liveTabs[project.id])

        // Missing tab selector
        let noTab = await handler.handle(request("tab.rename", args: ControlArgs(title: "New Title")))
        #expect(noTab.error?.code == .badRequest)

        // Conflicting title and reset
        let conflict = await handler.handle(request("tab.rename", args: ControlArgs(tab: "tab:1", title: "New Title", reset: true)))
        #expect(conflict.error?.code == .badRequest)

        // Empty title
        let empty = await handler.handle(request("tab.rename", args: ControlArgs(tab: "tab:1", title: "   ")))
        #expect(empty.error?.code == .badRequest)

        // Missing both title and reset
        let neither = await handler.handle(request("tab.rename", args: ControlArgs(tab: "tab:1")))
        #expect(neither.error?.code == .badRequest)

        // Unknown tab
        let unknown = await handler.handle(request("tab.rename", args: ControlArgs(tab: "tab:99", title: "Valid Title")))
        #expect(unknown.error?.code == .notFound)
    }

    // MARK: - pane.split / pane.focus / pane.close / pane.run

    @Test
    func pane_split_directions_and_command() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        let tab = try #require(appState.liveTabs[project.id]?.activeTab)

        let right = await handler.handle(request(
            "pane.split", args: ControlArgs(run: "yes", direction: "right")
        ))
        #expect(right.ok)
        let newInfo = try #require(right.data?.panes?.first)
        #expect(tab.splitRoot.allPanes().count == 2)
        let newID = try #require(UUID(uuidString: newInfo.id))
        let newPane = try #require(tab.splitRoot.findPane(id: newID))
        #expect(newPane.start == .typed("yes"))

        let bogus = await handler.handle(request("pane.split", args: ControlArgs(direction: "sideways")))
        #expect(bogus.error?.code == .badRequest)

        // Headless auto (no NSView bounds) falls back to horizontal.
        let auto = await handler.handle(request("pane.split", args: ControlArgs(direction: "auto")))
        #expect(auto.ok)
        #expect(tab.splitRoot.allPanes().count == 3)
    }

    @Test(arguments: ["left", "up"])
    func pane_split_leading_direction_places_the_new_pane_before_the_target(direction: String) async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        let tab = try #require(appState.liveTabs[project.id]?.activeTab)
        let target = try #require(tab.splitRoot.allPanes().first)

        let response = await handler.handle(request("pane.split", args: ControlArgs(direction: direction)))
        #expect(response.ok)
        let newInfo = try #require(response.data?.panes?.first)
        let newID = try #require(UUID(uuidString: newInfo.id))
        // `left`/`up` insert before the target; `right`/`down`/`auto` append after it.
        #expect(tab.splitRoot.allPanes().map(\.id) == [newID, target.id])
    }

    @Test
    func pane_split_targets_session_selector() async throws {
        let (handler, appState, projectStore) = makeHandler()
        appState.newSplitInheritsWorkingDirectory = { true }
        let project = seedProject(appState, projectStore, path: "/project")
        let tab = try #require(appState.liveTabs[project.id]?.activeTab)
        let source = try #require(tab.splitRoot.allPanes().first)
        SurfaceRegistry.shared.ensureView(of: source).currentPwd = "/project/source"
        appState.splitPane(direction: .horizontal, projectID: project.id, projects: [project])
        let focusedPane = try #require(tab.focusedPane)
        SurfaceRegistry.shared.ensureView(of: focusedPane).currentPwd = "/project/focused"

        let response = await handler.handle(request(
            "pane.split", args: ControlArgs(session: source.sessionName, direction: "down")
        ))
        #expect(response.ok)
        let newInfo = try #require(response.data?.panes?.first)
        let newID = try #require(UUID(uuidString: newInfo.id))
        let newPane = try #require(tab.splitRoot.findPane(id: newID))
        #expect(newPane.projectPath == "/project/source")
        #expect(newPane.sessionSlug == source.sessionSlug)
        #expect(tab.splitRoot.allPanes().count == 3)

        let both = await handler.handle(request(
            "pane.split", args: ControlArgs(pane: "pane:1", session: source.sessionName, direction: "down")
        ))
        #expect(both.error?.code == .badRequest)

        let unknown = await handler.handle(request(
            "pane.split", args: ControlArgs(session: "macterm-nope-000000000000", direction: "down")
        ))
        #expect(unknown.error?.code == .notFound)
    }

    /// A session names one pane wherever it lives, so with no `--project` it
    /// resolves in the project holding it rather than only while that project
    /// is active — the case of an agent in a background pane (targeting itself
    /// through `MACTERM_SESSION`, which arrives as this same selector) after the
    /// user has moved to another project.
    @Test
    func session_selector_resolves_outside_the_active_project() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let home = seedProject(appState, projectStore, name: "home")
        let homeTab = try #require(appState.liveTabs[home.id]?.activeTab)
        let pane = try #require(homeTab.splitRoot.allPanes().first)
        _ = seedProject(appState, projectStore, name: "elsewhere")
        #expect(appState.activeProjectID != home.id)

        let split = await handler.handle(request(
            "pane.split", args: ControlArgs(session: pane.sessionName, direction: "down")
        ))
        #expect(split.ok)
        #expect(split.data?.panes?.first?.tabID == homeTab.id.uuidString)
        #expect(homeTab.splitRoot.allPanes().count == 2)

        // An explicit project still scopes the lookup to that project.
        let scoped = await handler.handle(request(
            "pane.zoom", args: ControlArgs(project: "elsewhere", session: pane.sessionName)
        ))
        #expect(scoped.error?.code == .notFound)

        let unknown = await handler.handle(request(
            "pane.zoom", args: ControlArgs(session: "macterm-nope-000000000000")
        ))
        #expect(unknown.error?.code == .notFound)
    }

    @Test
    func pane_split_remote_source_falls_back_to_project_directory() async throws {
        let (handler, appState, projectStore) = makeHandler()
        appState.newSplitInheritsWorkingDirectory = { true }
        let project = seedProject(appState, projectStore, path: "devbox:~/repo")
        let tab = try #require(appState.liveTabs[project.id]?.activeTab)
        let source = try #require(tab.focusedPane)
        SurfaceRegistry.shared.ensureView(of: source).currentPwd = "/repo/src"

        let response = await handler.handle(request("pane.split", args: ControlArgs(direction: "right")))

        #expect(response.ok)
        let newInfo = try #require(response.data?.panes?.first)
        let newID = try #require(UUID(uuidString: newInfo.id))
        let newPane = try #require(tab.splitRoot.findPane(id: newID))
        #expect(newPane.projectPath == project.path)
        #expect(newPane.sessionSlug == source.sessionSlug)
    }

    @Test
    func pane_focus_selects_pane_across_tabs() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        let projectTabs = try #require(appState.liveTabs[project.id])
        let firstTab = try #require(projectTabs.tabs.first)
        let firstPane = try #require(firstTab.splitRoot.allPanes().first)
        appState.createTab(projectID: project.id, projectPath: project.path)
        #expect(projectTabs.activeTabID != firstTab.id)

        let response = await handler.handle(request(
            "pane.focus", args: ControlArgs(pane: firstPane.id.uuidString)
        ))
        #expect(response.ok)
        #expect(projectTabs.activeTabID == firstTab.id)
        #expect(firstTab.focusedPaneID == firstPane.id)
    }

    /// The direction makes the resolved pane the ORIGIN. The edge case is the
    /// contract a vim-tmux-navigator-style keymap depends on: no neighbour that
    /// way reports the origin unchanged and stays `ok`, so the caller can tell
    /// "didn't move" from "failed" without parsing an error.
    @Test
    func pane_focus_direction_moves_from_the_target_and_no_ops_at_the_edge() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        let tab = try #require(appState.liveTabs[project.id]?.activeTab)
        let left = try #require(tab.splitRoot.allPanes().first)
        appState.splitPane(direction: .horizontal, projectID: project.id, projects: [project])
        let panes = tab.splitRoot.allPanes()
        #expect(panes.count == 2)
        let right = try #require(panes.last)
        #expect(tab.focusedPaneID == right.id)

        // From the right pane (the focused one, so no selector needed) leftward.
        let moved = await handler.handle(request("pane.focus", args: ControlArgs(direction: "left")))
        #expect(moved.ok)
        #expect(tab.focusedPaneID == left.id)
        #expect(moved.data?.panes?.first?.id == left.id.uuidString)

        // Already leftmost: ok, focus unchanged, and the reported pane is the
        // origin — that identity is how a caller detects the edge.
        let edge = await handler.handle(request("pane.focus", args: ControlArgs(direction: "left")))
        #expect(edge.ok)
        #expect(tab.focusedPaneID == left.id)
        #expect(edge.data?.panes?.first?.id == left.id.uuidString)

        // An explicit origin overrides the focused-pane default.
        let fromLeft = await handler.handle(request(
            "pane.focus", args: ControlArgs(pane: left.id.uuidString, direction: "right")
        ))
        #expect(fromLeft.ok)
        #expect(tab.focusedPaneID == right.id)

        // `auto` is split's vocabulary, not focus's.
        let bogus = await handler.handle(request("pane.focus", args: ControlArgs(direction: "auto")))
        #expect(bogus.error?.code == .badRequest)
    }

    @Test
    func pane_close_requires_explicit_target() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        let tab = try #require(appState.liveTabs[project.id]?.activeTab)
        appState.splitPane(direction: .horizontal, projectID: project.id, projects: [project])
        #expect(tab.splitRoot.allPanes().count == 2)

        let bare = await handler.handle(request("pane.close"))
        #expect(bare.error?.code == .badRequest)

        let second = try #require(tab.splitRoot.allPanes().last)
        let response = await handler.handle(request(
            "pane.close", args: ControlArgs(pane: second.id.uuidString)
        ))
        #expect(response.ok)
        #expect(tab.splitRoot.allPanes().count == 1)
    }

    // MARK: - A plain shell's host decides the CLI's busy refusal (0538)

    /// A project with two panes whose surfaces read busy, as libghostty
    /// reads a plain ssh shell with no OSC 133 marks. The second pane runs a
    /// plain shell, and its host answers `answer`.
    private func plainShellProject(answer: Bool?) throws
        -> (handler: ControlHandler, state: AppState, project: Project, tab: TerminalTab, plain: Pane)
    {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        let tab = try #require(appState.liveTabs[project.id]?.activeTab)
        appState.splitPane(direction: .horizontal, projectID: project.id, projects: [project])
        let plain = try #require(tab.splitRoot.allPanes().last)
        appState.paneNeedsConfirmClose = { $0.id == plain.id }
        appState.paneRunsPlainShell = { $0.id == plain.id }
        appState.askPlainShellNeedsConfirmClose = { pane, _ in pane.id == plain.id ? answer : nil }
        appState.confirmCloseSurface = { .true }
        return (handler, appState, project, tab, plain)
    }

    // MARK: - confirm-close-surface decides the CLI's busy refusal (0609)

    /// The plain-shell project under `confirmClose`. The surface's reading
    /// is libghostty's for the key: busy for `always`, idle for `false`.
    /// The host would answer the opposite, and it must not be asked.
    private func plainShellProject(confirmClose: ConfirmCloseSurface) throws
        -> (handler: ControlHandler, state: AppState, project: Project, plain: Pane, asked: () -> Bool)
    {
        let surfaceBusy = confirmClose == .always
        let fx = try plainShellProject(answer: !surfaceBusy)
        var asked = false
        fx.state.confirmCloseSurface = { confirmClose }
        fx.state.paneNeedsConfirmClose = { _ in surfaceBusy }
        fx.state.askPlainShellNeedsConfirmClose = { _, _ in
            asked = true
            return !surfaceBusy
        }
        return (fx.handler, fx.state, fx.project, fx.plain, { asked })
    }

    @Test
    func pane_close_with_confirm_close_false_closes_a_busy_pane_and_asks_no_host() async throws {
        let fx = try plainShellProject(confirmClose: .false)
        let response = await fx.handler.handle(request(
            "pane.close", args: ControlArgs(pane: fx.plain.id.uuidString)
        ))
        #expect(response.ok)
        #expect(!fx.asked())
    }

    @Test
    func project_remove_with_confirm_close_false_removes_the_project() async throws {
        let fx = try plainShellProject(confirmClose: .false)
        let response = await fx.handler.handle(request(
            "project.remove", args: ControlArgs(project: fx.project.name)
        ))
        #expect(response.ok)
        #expect(fx.state.liveTabs[fx.project.id] == nil)
    }

    @Test
    func pane_close_with_confirm_close_always_refuses_an_idle_pane() async throws {
        let fx = try plainShellProject(confirmClose: .always)
        let response = await fx.handler.handle(request(
            "pane.close", args: ControlArgs(pane: fx.plain.id.uuidString)
        ))
        #expect(response.error?.code == .busy)
        #expect(!fx.asked())
    }

    @Test
    func pane_close_closes_a_plain_shell_that_its_host_calls_idle() async throws {
        let fx = try plainShellProject(answer: false)
        let response = await fx.handler.handle(request(
            "pane.close", args: ControlArgs(pane: fx.plain.id.uuidString)
        ))
        #expect(response.ok)
        #expect(fx.tab.splitRoot.allPanes().count == 1)
    }

    @Test
    func pane_close_refuses_a_plain_shell_that_its_host_calls_busy() async throws {
        let fx = try plainShellProject(answer: true)
        let response = await fx.handler.handle(request(
            "pane.close", args: ControlArgs(pane: fx.plain.id.uuidString)
        ))
        #expect(response.error?.code == .busy)
        #expect(fx.tab.splitRoot.allPanes().count == 2)
    }

    @Test
    func pane_close_refuses_a_plain_shell_whose_host_does_not_answer() async throws {
        let fx = try plainShellProject(answer: nil)
        let response = await fx.handler.handle(request(
            "pane.close", args: ControlArgs(pane: fx.plain.id.uuidString)
        ))
        #expect(response.error?.code == .busy)
        #expect(fx.tab.splitRoot.allPanes().count == 2)
    }

    @Test
    func tab_close_closes_a_tab_whose_plain_shell_its_host_calls_idle() async throws {
        let fx = try plainShellProject(answer: false)
        let response = await fx.handler.handle(request(
            "tab.close", args: ControlArgs(project: fx.project.name, tab: "tab:1")
        ))
        #expect(response.ok)
        #expect(fx.state.liveTabs[fx.project.id]?.tabs.contains { $0.id == fx.tab.id } != true)
    }

    @Test
    func tab_close_refuses_a_tab_whose_plain_shell_its_host_calls_busy() async throws {
        let fx = try plainShellProject(answer: true)
        let response = await fx.handler.handle(request(
            "tab.close", args: ControlArgs(project: fx.project.name, tab: "tab:1")
        ))
        #expect(response.error?.code == .busy)
        #expect(fx.state.liveTabs[fx.project.id]?.tabs.contains { $0.id == fx.tab.id } == true)
    }

    @Test
    func project_remove_refuses_a_plain_shell_that_its_host_calls_busy() async throws {
        let fx = try plainShellProject(answer: true)
        let response = await fx.handler.handle(request(
            "project.remove", args: ControlArgs(project: fx.project.name)
        ))
        #expect(response.error?.code == .busy)
        #expect(fx.state.liveTabs[fx.project.id] != nil)
    }

    @Test
    func project_remove_removes_a_project_whose_plain_shell_its_host_calls_idle() async throws {
        let fx = try plainShellProject(answer: false)
        let response = await fx.handler.handle(request(
            "project.remove", args: ControlArgs(project: fx.project.name)
        ))
        #expect(response.ok)
        #expect(fx.state.liveTabs[fx.project.id] == nil)
    }

    @Test
    func pane_run_without_surface_is_no_surface() async {
        let (handler, appState, projectStore) = makeHandler()
        _ = seedProject(appState, projectStore)
        // Headless test panes never create an NSView/surface, so this is the
        // no-surface path; the live path is covered by manual verification.
        let response = await handler.handle(request("pane.run", args: ControlArgs(run: "echo hi")))
        #expect(response.error?.code == .noSurface)

        let empty = await handler.handle(request("pane.run"))
        #expect(empty.error?.code == .badRequest)
    }

    @Test
    func pane_run_without_submit_still_needs_a_command_and_a_surface() async {
        let (handler, appState, projectStore) = makeHandler()
        _ = seedProject(appState, projectStore)
        // `--no-submit` changes only the trailing newline, so it inherits
        // pane.run's guards unchanged. (That the newline is actually withheld
        // needs a live surface — scripts/e2e/test_terminal_io.py proves that half.)
        let response = await handler.handle(
            request("pane.run", args: ControlArgs(run: "git status", submit: false))
        )
        #expect(response.error?.code == .noSurface)

        let empty = await handler.handle(request("pane.run", args: ControlArgs(submit: false)))
        #expect(empty.error?.code == .badRequest)

        let emptyCommand = await handler.handle(request("pane.run", args: ControlArgs(run: "", submit: false)))
        #expect(emptyCommand.error?.code == .badRequest)
    }

    @Test
    func pane_key_validates_chord_then_needs_surface() async {
        let (handler, appState, projectStore) = makeHandler()
        _ = seedProject(appState, projectStore)

        // Missing chord → bad_request (before any pane resolution).
        let empty = await handler.handle(request("pane.key"))
        #expect(empty.error?.code == .badRequest)

        // Unparseable chord → bad_request, not a silent no-op.
        let bogus = await handler.handle(request("pane.key", args: ControlArgs(key: "ctrl+nope")))
        #expect(bogus.error?.code == .badRequest)

        // A well-formed chord parses; a headless test pane has no surface, so it
        // lands on no_surface — the same contract pane.run uses. The live
        // key-encoding path is covered by manual/CLI verification.
        for chord in ["ctrl+c", "escape", "up", "ctrl+\\"] {
            let response = await handler.handle(request("pane.key", args: ControlArgs(key: chord)))
            #expect(response.error?.code == .noSurface, "chord \(chord) should parse and reach no_surface")
        }
    }

    // MARK: - pane.inspect / pane.dump (#165)

    @Test
    func pane_inspect_without_surface_is_no_surface() async {
        let (handler, appState, projectStore) = makeHandler()
        _ = seedProject(appState, projectStore)
        // Headless panes have no surface, hence no grid to report — the same
        // no_surface contract pane.run uses. The live payload (grid dims,
        // scrollback totals) is covered by manual verification against the app.
        let response = await handler.handle(request("pane.inspect"))
        #expect(response.error?.code == .noSurface)
    }

    @Test
    func pane_inspect_resolves_target_before_surface_check() async {
        let (handler, appState, projectStore) = makeHandler()
        _ = seedProject(appState, projectStore)
        // An unknown session selector must 404 (selector resolution), not fall
        // through to no_surface.
        let unknown = await handler.handle(request(
            "pane.inspect", args: ControlArgs(session: "macterm-nope-000000000000")
        ))
        #expect(unknown.error?.code == .notFound)
    }

    @Test
    func pane_dump_without_surface_is_no_surface() async {
        let (handler, appState, projectStore) = makeHandler()
        _ = seedProject(appState, projectStore)
        let viewport = await handler.handle(request("pane.dump"))
        #expect(viewport.error?.code == .noSurface)

        let scrollback = await handler.handle(request("pane.dump", args: ControlArgs(scrollback: true)))
        #expect(scrollback.error?.code == .noSurface)
    }

    // MARK: - pane.zoom / pane.resize-split (#166)

    @Test
    func pane_zoom_toggles_tab_zoom_state() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        let tab = try #require(appState.liveTabs[project.id]?.activeTab)
        let pane = try #require(tab.splitRoot.allPanes().first)
        #expect(tab.zoomedPaneID == nil)

        let on = await handler.handle(request("pane.zoom", args: ControlArgs(pane: pane.id.uuidString)))
        #expect(on.ok)
        #expect(tab.zoomedPaneID == pane.id)

        let off = await handler.handle(request("pane.zoom", args: ControlArgs(pane: pane.id.uuidString)))
        #expect(off.ok)
        #expect(tab.zoomedPaneID == nil)
    }

    @Test
    func pane_resize_split_sets_absolute_ratio() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        // A horizontal split gives a horizontal-axis branch at the root.
        appState.splitPane(direction: .horizontal, projectID: project.id, projects: [project])
        let tab = try #require(appState.liveTabs[project.id]?.activeTab)
        let focused = try #require(tab.focusedPaneID)

        let response = await handler.handle(request(
            "pane.resize-split", args: ControlArgs(pane: focused.uuidString, axis: "horizontal", ratio: 0.3)
        ))
        #expect(response.ok)
        guard case let .split(branch) = tab.splitRoot else {
            Issue.record("root should be a split")
            return
        }
        #expect(abs(branch.ratio - 0.3) < 0.0001)
    }

    @Test
    func pane_resize_split_validates_axis_and_ratio() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        appState.splitPane(direction: .horizontal, projectID: project.id, projects: [project])
        let tab = try #require(appState.liveTabs[project.id]?.activeTab)
        let focused = try #require(tab.focusedPaneID).uuidString

        let badAxis = await handler.handle(request(
            "pane.resize-split", args: ControlArgs(pane: focused, axis: "sideways", ratio: 0.3)
        ))
        #expect(badAxis.error?.code == .badRequest)

        let missingRatio = await handler.handle(request(
            "pane.resize-split", args: ControlArgs(pane: focused, axis: "horizontal")
        ))
        #expect(missingRatio.error?.code == .badRequest)

        let tooBig = await handler.handle(request(
            "pane.resize-split", args: ControlArgs(pane: focused, axis: "horizontal", ratio: 0.95)
        ))
        #expect(tooBig.error?.code == .badRequest)
    }

    @Test
    func pane_resize_split_wrong_axis_is_not_found() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        // Only a horizontal split exists; asking to resize a vertical split
        // around the pane finds no matching branch.
        appState.splitPane(direction: .horizontal, projectID: project.id, projects: [project])
        let tab = try #require(appState.liveTabs[project.id]?.activeTab)
        let focused = try #require(tab.focusedPaneID).uuidString

        let response = await handler.handle(request(
            "pane.resize-split", args: ControlArgs(pane: focused, axis: "vertical", ratio: 0.3)
        ))
        #expect(response.error?.code == .notFound)
    }

    // MARK: - pane.resize (debug-only, #167)

    #if DEBUG
    @Test
    func pane_resize_debug_verb_reachable_but_needs_surface() async {
        let (handler, appState, projectStore) = makeHandler()
        _ = seedProject(appState, projectStore)
        // In a DEBUG test build the verb dispatches (not unknown_command); a
        // headless pane has no surface, so it lands on no_surface.
        let response = await handler.handle(request("pane.resize", args: ControlArgs(rows: 24, cols: 80)))
        #expect(response.error?.code == .noSurface)

        let missing = await handler.handle(request("pane.resize"))
        #expect(missing.error?.code == .badRequest)
    }
    #endif

    // MARK: - grid

    @Test
    func grid_builds_cells_and_reports_created_panes() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        let tab = try #require(appState.liveTabs[project.id]?.activeTab)

        let response = await handler.handle(request(
            "grid", args: ControlArgs(run: "yes", rows: 2, cols: 2)
        ))
        #expect(response.ok)
        #expect(response.data?.panes?.count == 3)
        #expect(tab.splitRoot.allPanes().count == 4)

        let degenerate = await handler.handle(request("grid", args: ControlArgs(rows: 1, cols: 1)))
        #expect(degenerate.error?.code == .badRequest)

        let huge = await handler.handle(request("grid", args: ControlArgs(rows: 10, cols: 10)))
        #expect(huge.error?.code == .badRequest)
    }

    // MARK: - session.kill

    @Test
    func session_kill_verifies_then_kills() async {
        let (handler, appState, _) = makeHandler()
        let killed = KilledNames()
        appState.sessionClient = SessionClient(
            runsSessions: { false },
            isBundled: { true },
            killSession: { name in await killed.append(name) },
            killRemoteSession: { _, _ in },
            listSessions: { [SessionInfo(name: "macterm-x-000011112222")] },
            endV1Sessions: { _ in true }
        )

        let miss = await handler.handle(request("session.kill", args: ControlArgs(session: "macterm-y-000011112222")))
        #expect(miss.error?.code == .notFound)
        #expect(await killed.names.isEmpty)

        let hit = await handler.handle(request("session.kill", args: ControlArgs(session: "macterm-x-000011112222")))
        #expect(hit.ok)
        #expect(await killed.names == ["macterm-x-000011112222"])
    }

    // MARK: - layout.apply / layout.save

    @Test
    func layout_save_then_apply_round_trips() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-layout-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let project = try #require(projectStore.add(Project(name: "roundtrip", path: dir.path)))
        appState.selectProject(project)

        // No file yet → apply reports the miss.
        let before = await handler.handle(request("layout.apply"))
        #expect(before.error?.code == .notFound)

        let saved = await handler.handle(request("layout.save"))
        #expect(saved.ok)
        #expect(appState.projectFiles.find(forProjectPath: dir.path) != nil)

        // Reconciling the unchanged project against its own save is
        // non-destructive: applies cleanly without --force.
        let applied = await handler.handle(request("layout.apply"))
        #expect(applied.ok)
        #expect(appState.pendingDialog == nil)
    }

    // MARK: - pane.password (debug-only)

    @Test
    func pane_password_reads_idle_for_a_pane_without_a_prompt() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        let tab = try #require(appState.liveTabs[project.id]?.activeTab)
        let pane = try #require(tab.splitRoot.allPanes().first)

        let response = await handler.handle(request("pane.password", args: ControlArgs(pane: pane.id.uuidString)))
        #expect(response.ok)
        #expect(response.data?.password == ControlPasswordState(phase: "idle", saved: false))
    }

    @Test
    func pane_password_rejects_an_unknown_answer_and_an_answer_with_no_bubble() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        let tab = try #require(appState.liveTabs[project.id]?.activeTab)
        let pane = try #require(tab.splitRoot.allPanes().first).id.uuidString

        let unknown = await handler.handle(request("pane.password", args: ControlArgs(pane: pane, answer: "maybe")))
        #expect(unknown.error?.code == .badRequest)

        let nothingUp = await handler.handle(request("pane.password", args: ControlArgs(pane: pane, answer: "accept")))
        #expect(nothingUp.error?.code == .badRequest)
    }
}

/// Actor recording killed session names (kills hop through async closures).
private actor KilledNames {
    private(set) var names: Set<String> = []
    func append(_ name: String) {
        names.insert(name)
    }
}
