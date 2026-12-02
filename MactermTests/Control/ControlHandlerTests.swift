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
        var req = request("frobnicate")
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

    // MARK: - Project selectors

    /// The first tab of the project that `selector` names, through
    /// `tab.select`, which resolves `--project` as every verb does.
    private func firstTab(
        _ handler: ControlHandler,
        project selector: String? = nil
    ) async -> ControlResponse {
        await handler.handle(request("tab.select", args: ControlArgs(project: selector, tab: "1")))
    }

    /// The hidden projects of the model (design/010 §11) take no index:
    /// Pinned, Scratch Tabs, the quick terminal and each desktop widget.
    @Test
    func a_hidden_project_takes_no_index() async throws {
        let (handler, appState, projectStore) = makeHandler()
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

        let second = await handler.handle(request("project.select", args: ControlArgs(project: "project:2")))
        #expect(second.data?.projects?.first?.id == web.id.uuidString)
        #expect(second.data?.projects?.first?.index == 2)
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
        let scratchTab = try #require(appState.createScratchTab(focus: false))
        let quickTab = try #require(appState.quickTerminal.ensureTab())

        let pinned = await firstTab(handler, project: "pinned")
        #expect(pinned.data?.tabs?.map(\.id) == [tab.id.uuidString])
        let scratch = await firstTab(handler, project: "Scratch")
        #expect(scratch.data?.tabs?.map(\.id) == [scratchTab.uuidString])
        let quick = await firstTab(handler, project: "quick")
        #expect(quick.data?.tabs?.map(\.id) == [quickTab.id.uuidString])
        let scratchID = try #require(appState.scratchProjectID)
        let byID = await firstTab(handler, project: scratchID.uuidString)
        #expect(byID.data?.tabs?.map(\.id) == [scratchTab.uuidString])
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

    /// The sidebar order: first, Work, api inside Work, handlers inside
    /// api, last. A parent takes an index too.
    @Test
    func a_project_index_follows_tree_order_and_a_reply_names_the_parent() async {
        let (handler, appState, projectStore) = makeHandler()
        let first = seedProject(appState, projectStore, name: "first")
        let work = seedProject(appState, projectStore, name: "Work", select: false)
        let last = seedProject(appState, projectStore, name: "last", select: false)
        let api = seedProject(appState, projectStore, name: "api", select: false)
        let handlers = seedProject(appState, projectStore, name: "handlers", select: false)
        #expect(projectStore.move(api.id, into: work.id))
        #expect(projectStore.move(handlers.id, into: api.id))

        for (index, project) in [first, work, api, handlers, last].enumerated() {
            let selected = await handler.handle(request("project.select", args: ControlArgs(project: "project:\(index + 1)")))
            #expect(selected.data?.projects?.first?.id == project.id.uuidString, "project:\(index + 1)")
            #expect(selected.data?.projects?.first?.index == index + 1)
        }
        let selected = await handler.handle(request("project.select", args: ControlArgs(project: "project:3")))
        #expect(selected.data?.projects?.first?.parent == "Work")
        #expect(selected.data?.projects?.first?.parentID == work.id.uuidString)
        let parent = await handler.handle(request("project.select", args: ControlArgs(project: "Work")))
        #expect(parent.data?.projects?.first?.id == work.id.uuidString)
        #expect(parent.data?.projects?.first?.parent?.isEmpty == true)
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
        let response = await firstTab(handler, project: "api")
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

    @Test
    func a_project_resolves_by_name_index_and_uuid() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let first = seedProject(appState, projectStore, name: "first")
        _ = seedProject(appState, projectStore, name: "second")
        let tab = try #require(appState.liveTabs[first.id]?.tabs.first)

        for selector in ["first", "project:1", "1", first.id.uuidString] {
            let response = await firstTab(handler, project: selector)
            #expect(response.data?.tabs?.map(\.id) == [tab.id.uuidString], "selector \(selector)")
        }
    }

    @Test
    func an_unknown_project_is_not_found() async {
        let (handler, appState, projectStore) = makeHandler()
        _ = seedProject(appState, projectStore)
        let response = await firstTab(handler, project: "ghost")
        #expect(response.error?.code == .notFound)
    }

    @Test
    func no_active_project_is_not_found() async {
        let (handler, _, _) = makeHandler()
        let response = await firstTab(handler)
        #expect(response.error?.code == .notFound)
    }

    @Test
    func ambiguous_project_name_is_reported() async {
        let (handler, appState, projectStore) = makeHandler()
        _ = seedProject(appState, projectStore, name: "twin")
        _ = seedProject(appState, projectStore, name: "twin", select: false)
        let response = await firstTab(handler, project: "twin")
        #expect(response.error?.code == .ambiguous)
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

    // MARK: - tab.new / tab.select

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

    /// A tab reply names the tab's project with the fields that a project
    /// reply names a parent with.
    @Test
    func a_tab_reply_names_the_project_of_the_tab() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore, name: "api")
        let response = await firstTab(handler)
        let tab = try #require(response.data?.tabs?.first)
        #expect(tab.parent == "api")
        #expect(tab.parentID == project.id.uuidString)
    }

    // MARK: - pane.split / pane.focus / pane.run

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
            "pane.focus", args: ControlArgs(project: "elsewhere", session: pane.sessionName)
        ))
        #expect(scoped.error?.code == .notFound)

        let unknown = await handler.handle(request(
            "pane.focus", args: ControlArgs(session: "macterm-nope-000000000000")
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

    /// A pane reply has the run state of the pane's session.
    @Test
    func a_pane_reply_reports_the_run_state() async throws {
        let (handler, appState, projectStore) = makeHandler()
        let project = seedProject(appState, projectStore)
        let pane = try #require(appState.liveTabs[project.id]?.activeTab?.splitRoot.allPanes().first)
        let focus = request("pane.focus", args: ControlArgs(pane: pane.id.uuidString))

        #expect(await handler.handle(focus).data?.panes?.first?.state == "idle")
        pane.receiveSessionStatus(MactermProtocol.Status(state: .running))
        let running = await handler.handle(focus).data?.panes?.first
        #expect(running?.state == "running")
        #expect(running?.session == pane.sessionName)
        #expect(running?.cwd == project.path)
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
