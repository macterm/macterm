import Foundation
@testable import Macterm
import Testing

/// The app actions that the server relays (`AppActions`): each one answers
/// with the protocol's types.
@MainActor
struct AppActionsTests {
    private typealias Proto = MactermProtocol

    private func makeActions(_ appState: AppState = TestModel.appState()) -> AppActions {
        let projectStore = TestModel.projectStore(appState)
        return AppActions(
            appState: appState,
            projectStore: projectStore,
            optionAsAlt: { .left },
            checkRemoteFolder: { _, _ in .unreachable }
        )
    }

    @Test
    func pane_surface_answers_the_state_of_the_view_of_the_pane_of_the_session() async throws {
        let appState = TestModel.appState()
        TestModel.project(appState)
        let pane = try #require(appState.model.allTabs.first?.tab.splitRoot.allPanes().first)
        let actions = makeActions(appState)

        let writable = try await actions.respond(to: Proto.Request(
            id: 3,
            method: Proto.PaneSurface.self,
            args: .init(id: pane.session)
        ))
        .result(of: Proto.PaneSurface.self).surface
        #expect(writable.readOnly == false)
        #expect(writable.optionAsAlt == .left)
        // The test makes no view: no sizes and no scale.
        #expect(writable.cellWidthPx == nil)
        #expect(writable.contentScale == nil)

        SurfaceRegistry.shared.preferredSurface(of: pane).terminal?.isReadOnly = true
        defer { SurfaceRegistry.shared.preferredSurface(of: pane).terminal?.isReadOnly = false }
        let readOnly = try await actions.respond(to: Proto.Request(
            id: 4,
            method: Proto.PaneSurface.self,
            args: .init(id: pane.session)
        ))
        .result(of: Proto.PaneSurface.self).surface
        #expect(readOnly.readOnly)
    }

    #if DEBUG
    /// `pane pinch` needs the view of the pane; the zoom itself is
    /// `PaneZoomTests`' and the e2e suite's (a test makes no view).
    @Test
    func pane_pinch_refuses_a_session_with_no_pane_or_no_view() async throws {
        let appState = TestModel.appState()
        TestModel.project(appState)
        let pane = try #require(appState.model.allTabs.first?.tab.splitRoot.allPanes().first)
        let actions = makeActions(appState)

        let noPane = await actions.respond(to: Proto.Request(
            id: 5,
            method: Proto.PanePinch.self,
            args: .init(id: "macterm-none", factor: 2)
        ))
        #expect(noPane.err?.code == "not_found")

        let noView = await actions.respond(to: Proto.Request(
            id: 6,
            method: Proto.PanePinch.self,
            args: .init(id: pane.session, reset: true)
        ))
        #expect(noView.err?.code == "refused")
        #expect(noView.err?.message == "The pane has no view.")

        // A Markdown pane goes by its pane id. A pane of a session is not one.
        for id in [UUID().uuidString, "not an id", pane.id.uuidString] {
            let noDocument = await actions.respond(to: Proto.Request(
                id: 7,
                method: Proto.PanePinch.self,
                args: .init(id: "", factor: 2, pane: id)
            ))
            #expect(noDocument.err?.code == "not_found")
        }
    }

    /// v1's debug verbs run on the local pane of the session. A test makes
    /// no view, so a verb that needs one gives v1's error.
    @Test
    func the_debug_pane_actions_run_v1s_verb_on_the_pane_of_the_session() async throws {
        let appState = TestModel.appState()
        TestModel.project(appState)
        let pane = try #require(appState.model.allTabs.first?.tab.splitRoot.allPanes().first)
        let actions = makeActions(appState)

        let noPane = await actions.respond(to: Proto.Request(id: 1, method: Proto.PaneCopyMode.self, args: .init(id: "macterm-none")))
        #expect(noPane.err?.code == "not_found")

        let password = try await actions.respond(to: Proto.Request(
            id: 2,
            method: Proto.PanePassword.self,
            args: .init(id: pane.session)
        )).result(of: Proto.PanePassword.self)
        #expect(password.password == .init(phase: "idle", saved: false))

        let copyMode = await actions.respond(to: Proto.Request(
            id: 3,
            method: Proto.PaneCopyMode.self,
            args: .init(id: pane.session, action: "enter")
        ))
        #expect(copyMode.err?.message == "that pane has no surface")

        let readOnly = await actions.respond(to: Proto.Request(id: 4, method: Proto.PaneReadOnly.self, args: .init(id: pane.session)))
        #expect(readOnly.err?.message == "that pane has no surface")
    }

    @Test
    func pane_password_refuses_an_unknown_answer_and_an_answer_with_no_bubble() async throws {
        let appState = TestModel.appState()
        TestModel.project(appState)
        let pane = try #require(appState.model.allTabs.first?.tab.splitRoot.allPanes().first)
        let actions = makeActions(appState)

        for answer in ["maybe", "accept"] {
            let refused = await actions.respond(to: Proto.Request(
                id: 1,
                method: Proto.PanePassword.self,
                args: .init(id: pane.session, answer: answer)
            ))
            #expect(refused.err?.code == "invalid_args", "\(answer)")
        }
    }

    /// `pane copy-mode key` and `pane type` act on the view of the pane. A
    /// test makes no view; the keys themselves are the e2e suite's.
    @Test
    func copy_mode_key_and_pane_type_need_the_view_of_the_pane() async throws {
        let appState = TestModel.appState()
        TestModel.project(appState)
        let pane = try #require(appState.model.allTabs.first?.tab.splitRoot.allPanes().first)
        let actions = makeActions(appState)

        let badChord = await actions.respond(to: Proto.Request(
            id: 1,
            method: Proto.PaneCopyMode.self,
            args: .init(id: pane.session, action: "key", chord: "nokey")
        ))
        #expect(badChord.err?.code == "invalid_args")

        let key = await actions.respond(to: Proto.Request(
            id: 2,
            method: Proto.PaneCopyMode.self,
            args: .init(id: pane.session, action: "key", chord: "k")
        ))
        #expect(key.err?.message == "The pane has no view.")

        let noPane = await actions.respond(to: Proto.Request(
            id: 3,
            method: Proto.PaneType.self,
            args: .init(id: "macterm-none", text: "x")
        ))
        #expect(noPane.err?.code == "not_found")

        let type = await actions.respond(to: Proto.Request(
            id: 4,
            method: Proto.PaneType.self,
            args: .init(id: pane.session, text: "x")
        ))
        #expect(type.err?.message == "The pane has no view.")
    }

    @Test
    func project_memory_refuses_a_bad_change_as_v1_does() async {
        let appState = TestModel.appState()
        let project = TestModel.project(appState)
        let response = await makeActions(appState).respond(to: Proto.Request(
            id: 5,
            method: Proto.ProjectMemory.self,
            args: .init(project: project.id.uuidString, set: "maybe")
        ))
        #expect(response.err?.code == "invalid_args")
        let refusals = ["memory must be on, off or forget", "project memory needs macOS 26 or later"]
        #expect(refusals.contains(response.err?.message ?? ""))
    }

    /// The probes need the view of the pane too; what they read is the e2e
    /// suite's (`test_pane_probes.py`).
    @Test
    func pane_capture_and_pane_hit_refuse_a_session_with_no_pane_or_no_view() async throws {
        let appState = TestModel.appState()
        TestModel.project(appState)
        let pane = try #require(appState.model.allTabs.first?.tab.splitRoot.allPanes().first)
        let actions = makeActions(appState)

        let noPane = await actions.respond(to: Proto.Request(
            id: 7,
            method: Proto.PaneCapture.self,
            args: .init(id: "macterm-none", path: "/tmp/never.ppm")
        ))
        #expect(noPane.err?.code == "not_found")

        let noView = await actions.respond(to: Proto.Request(
            id: 8,
            method: Proto.PaneHit.self,
            args: .init(id: pane.session, x: 1, y: 1)
        ))
        #expect(noView.err?.code == "refused")
        #expect(noView.err?.message == "The pane has no view.")

        // A Markdown pane goes by its pane id. A pane of a session is not one.
        for id in [UUID().uuidString, "not an id", pane.id.uuidString] {
            let noDocument = await actions.respond(to: Proto.Request(
                id: 7,
                method: Proto.PanePinch.self,
                args: .init(id: "", factor: 2, pane: id)
            ))
            #expect(noDocument.err?.code == "not_found")
        }
    }

    /// `pane scroll`, `pane explain` and `pane quicklook` need the view of
    /// the pane too. What they read from a view is
    /// `GhosttyTerminalNSViewDebugProbesTests`' and the e2e suite's.
    @Test
    func pane_scroll_explain_and_quicklook_refuse_a_session_with_no_pane_or_no_view() async throws {
        let appState = TestModel.appState()
        TestModel.project(appState)
        let pane = try #require(appState.model.allTabs.first?.tab.splitRoot.allPanes().first)
        let actions = makeActions(appState)

        for (n, session) in ["macterm-none", pane.session].enumerated() {
            let code = n == 0 ? "not_found" : "refused"
            let scroll = await actions.respond(to: Proto.Request(
                id: UInt64(10 + n),
                method: Proto.PaneScroll.self,
                args: .init(id: session, pixels: 20)
            ))
            #expect(scroll.err?.code == code)
            let explain = await actions.respond(to: Proto.Request(
                id: UInt64(20 + n),
                method: Proto.PaneExplain.self,
                args: .init(id: session, action: .close)
            ))
            #expect(explain.err?.code == code)
            let quickLook = await actions.respond(to: Proto.Request(
                id: UInt64(30 + n),
                method: Proto.PaneQuickLook.self,
                args: .init(id: session)
            ))
            #expect(quickLook.err?.code == code)
        }
    }

    /// `pane resize` runs v1's verb on the local pane of the session, and
    /// keeps v1's refusal of a pane with no live terminal and its hint.
    @Test
    func pane_resize_finds_the_pane_of_the_session_and_keeps_v1s_refusal() async throws {
        let appState = TestModel.appState()
        TestModel.project(appState)
        let pane = try #require(appState.model.allTabs.first?.tab.splitRoot.allPanes().first)
        let actions = makeActions(appState)

        let noPane = await actions.respond(to: Proto.Request(
            id: 7,
            method: Proto.PaneResize.self,
            args: .init(id: "macterm-none", cols: 80, rows: 24)
        ))
        #expect(noPane.err?.code == "not_found")

        let noView = await actions.respond(to: Proto.Request(
            id: 8,
            method: Proto.PaneResize.self,
            args: .init(id: pane.session, cols: 80, rows: 24)
        ))
        #expect(noView.err?.code == "refused")
        #expect(noView.err?.message == "the pane's terminal is not live yet (or its cell size is unknown)")
        #expect(noView.err?.hint == "select its tab one time to start its terminal, then try again")

        let zero = await actions.respond(to: Proto.Request(
            id: 9,
            method: Proto.PaneResize.self,
            args: .init(id: pane.session, cols: 0, rows: 24)
        ))
        #expect(zero.err?.code == "invalid_args")
    }

    /// `pane capture --cell` gives both sides of the cell or none.
    @Test
    func pane_capture_takes_a_cell_size_with_both_sides_above_0() throws {
        #expect(try AppActions.cell(width: nil, height: nil) == nil)
        let cell = try #require(try AppActions.cell(width: 20, height: 42))
        #expect(cell.width == 20 && cell.height == 42)
        for (width, height) in [(20, nil), (nil, 42), (0, 42), (20, 0)] as [(UInt32?, UInt32?)] {
            #expect { try AppActions.cell(width: width, height: height) } throws: { error in
                (error as? AppActions.Failure)?.code == "invalid_args"
            }
        }
    }
    #endif

    @Test
    func project_view_answers_the_titles_and_the_run_state_of_each_tab_and_pane() async throws {
        let appState = TestModel.appState()
        let project = TestModel.project(appState)
        let tab = try #require(appState.model.tabs(of: project.id).first)
        let pane = try #require(tab.splitRoot.allPanes().first)
        let view = try await makeActions(appState).respond(to: Proto.Request(
            id: 8,
            method: Proto.ProjectView.self,
            args: .init(project: project.id.uuidString)
        )).result(of: Proto.ProjectView.self)
        #expect(view.tabs == [.init(id: tab.id.uuidString, title: tab.sidebarTitle)])
        #expect(view.panes.map(\.id) == [pane.id.uuidString])
        #expect(view.panes.first?.title == pane.displayTitle)
        #expect(view.panes.first?.state == .idle)
        #expect(view.panes.first?.mirror == false)
        #expect(view.panes.first?.leader == appState.isLeader(pane))
        #expect(view.panes.first?.process == pane.foregroundProcessName)
    }

    /// `pane list` shows the Outdated pill's state.
    @Test
    func project_view_says_which_panes_are_outdated() async throws {
        let appState = TestModel.appState()
        appState.keptV1Sessions = KeptV1Sessions()
        let project = TestModel.project(appState)
        appState.splitPane(direction: .horizontal, projectID: project.id, projects: [project])
        let panes = try #require(appState.model.tabs(of: project.id).first).splitRoot.allPanes()
        appState.keptV1Sessions.keep([panes[0].session])
        let view = try await makeActions(appState).respond(to: Proto.Request(
            id: 8,
            method: Proto.ProjectView.self,
            args: .init(project: project.id.uuidString)
        )).result(of: Proto.ProjectView.self)
        let outdated = Dictionary(uniqueKeysWithValues: view.panes.map { ($0.id, $0.outdated) })
        #expect(outdated == [panes[0].id.uuidString: true, panes[1].id.uuidString: false])
    }

    @Test
    func project_view_names_each_run_state_as_the_tab_row_does() {
        #expect(AppActions.runState(.idle) == .idle)
        #expect(AppActions.runState(.running) == .running)
        #expect(AppActions.runState(.done) == .done)
    }

    @Test
    func project_view_of_a_project_that_the_app_does_not_have_is_not_found() async {
        let response = await makeActions().respond(to: Proto.Request(
            id: 9,
            method: Proto.ProjectView.self,
            args: .init(project: UUID().uuidString)
        ))
        #expect(response.err?.code == "not_found")
    }

    @Test
    func pane_reveal_answers_the_pane_that_got_the_focus() async throws {
        let appState = TestModel.appState()
        let project = TestModel.project(appState)
        let pane = try #require(appState.model.tabs(of: project.id).first?.splitRoot.allPanes().first)
        let actions = makeActions(appState)
        // The only pane has no neighbor: it keeps the focus.
        let edge = try await actions.respond(to: Proto.Request(
            id: 10,
            method: Proto.PaneReveal.self,
            args: .init(id: appState.model.wire(pane.id), direction: .right)
        )).result(of: Proto.PaneReveal.self)
        #expect(edge.id == appState.model.wire(pane.id))

        // A split puts a pane to the right: it gets the focus.
        appState.splitPane(direction: .horizontal, projectID: project.id, projects: [project])
        let right = try #require(appState.model.tabs(of: project.id).first?.splitRoot.allPanes().first { $0.id != pane.id })
        let moved = try await actions.respond(to: Proto.Request(
            id: 15,
            method: Proto.PaneReveal.self,
            args: .init(id: appState.model.wire(pane.id), direction: .right)
        )).result(of: Proto.PaneReveal.self)
        #expect(moved.id == appState.model.wire(right.id))

        let gone = await actions.respond(to: Proto.Request(id: 11, method: Proto.PaneReveal.self, args: .init(id: UUID().uuidString)))
        #expect(gone.err?.code == "not_found")
    }

    @Test
    func window_select_runs_project_select_and_tab_select() async throws {
        let appState = TestModel.appState()
        let project = TestModel.project(appState)
        let tab = try #require(appState.model.tabs(of: project.id).first)
        let actions = makeActions(appState)
        let selected = await actions.respond(to: Proto.Request(
            id: 12,
            method: Proto.WindowSelect.self,
            args: .init(project: appState.model.wire(project.id), tab: appState.model.wire(tab.id))
        ))
        #expect(throws: Never.self) { try selected.result(of: Proto.WindowSelect.self) }
        #expect(appState.model.activeTabID(of: project.id) == tab.id)

        // With no tab, the project becomes the active project.
        let other = TestModel.project(appState, name: "other")
        #expect(appState.activeProjectID == other.id)
        let shown = await actions.respond(to: Proto.Request(
            id: 16,
            method: Proto.WindowSelect.self,
            args: .init(project: appState.model.wire(project.id))
        ))
        #expect(throws: Never.self) { try shown.result(of: Proto.WindowSelect.self) }
        #expect(appState.activeProjectID == project.id)

        // An error keeps its text: `--window` names no window.
        let noWindow = await actions.respond(to: Proto.Request(
            id: 13,
            method: Proto.WindowSelect.self,
            args: .init(window: "9", project: appState.model.wire(project.id))
        ))
        #expect(noWindow.err?.code == "not_found")
        #expect(noWindow.err?.message == "no window \"9\"")

        let unknown = await actions.respond(to: Proto.Request(
            id: 14,
            method: Proto.WindowSelect.self,
            args: .init(project: UUID().uuidString)
        ))
        #expect(unknown.err?.code == "not_found")
    }

    @Test
    func pane_surface_of_a_session_that_no_pane_shows_is_not_found() async {
        let response = await makeActions().respond(to: Proto.Request(
            id: 5,
            method: Proto.PaneSurface.self,
            args: .init(id: "no-such-session")
        ))
        #expect(response.err?.code == "not_found")
    }

    @Test
    func tutor_render_answers_the_text_of_the_topic_with_the_request_id() async throws {
        let response = await makeActions().respond(to: Proto.Request(
            id: 7,
            method: Proto.TutorRender.self,
            args: .init(topic: "pinned", styled: false)
        ))
        #expect(response.re == 7)
        let result = try response.result(of: Proto.TutorRender.self)
        #expect(result.topic == "pinned")
        #expect(!result.text.isEmpty)
    }

    @Test
    func a_v1_error_keeps_its_message_and_its_action_as_the_hint() async {
        let actions = makeActions()
        let unknownTopic = await actions.respond(to: Proto.Request(
            id: 1,
            method: Proto.TutorRender.self,
            args: .init(topic: "nope", styled: false)
        ))
        #expect(unknownTopic.err?.code == "invalid_args")
        #expect(unknownTopic.err?.hint?.contains("known topics") == true)

        let noWindow = await actions.respond(to: Proto.Request(id: 2, method: Proto.WindowFocus.self, args: .init(window: "9")))
        #expect(noWindow.err?.code == "not_found")
        #expect(noWindow.err?.message == "no window \"9\"")
        #expect(noWindow.err?.hint == "run `macterm window list` for open windows")
    }

    /// `ssh.askpass` answers only a process under an ssh of Macterm
    /// (design/006 §4). The server gives the pid; a request with none, or
    /// with a process that no ssh of Macterm started, gets no answer.
    @Test
    func ssh_askpass_refuses_a_process_that_no_ssh_of_macterm_started() async {
        let actions = makeActions()
        for pid in [nil, Int64(getpid())] {
            let refused = await actions.respond(to: Proto.Request(
                id: 1,
                method: Proto.SshAskpass.self,
                args: .init(prompt: "Password: ", pid: pid)
            ))
            #expect(refused.err?.code == "forbidden", "\(String(describing: pid))")
            #expect(refused.err?.message == "this askpass was not started by an ssh of Macterm")
        }
    }

    @Test
    func a_request_that_does_not_decode_or_that_no_action_has_fails() async {
        let actions = makeActions()
        // `window.focus` needs `window`.
        let missing = await actions.respond(to: Proto.Request(id: 3, m: Proto.WindowFocus.name, a: nil))
        #expect(missing.err?.code == "invalid_args")
        let unknown = await actions.respond(to: Proto.Request(id: 4, m: "session.list", a: nil))
        #expect(unknown.err?.code == "unknown_method")
    }

    @Test
    func widget_list_and_palette_list_answer_lists() async throws {
        let actions = makeActions()
        let widgets = await actions.respond(to: Proto.Request(id: 5, method: Proto.WidgetList.self, args: .init()))
        #expect(try widgets.result(of: Proto.WidgetList.self).widgets.isEmpty)
        let palettes = await actions.respond(to: Proto.Request(id: 6, method: Proto.PaletteList.self, args: .init()))
        #expect(throws: Never.self) { try palettes.result(of: Proto.PaletteList.self) }
    }

    @Test
    func palette_list_gives_the_problems_of_a_palette_that_reads() async throws {
        let appState = TestModel.appState()
        let palettes = appState.customPalettes.extensionsURL.appending(path: "t/palettes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: palettes, withIntermediateDirectories: true)
        try "name: Test\ndescription: Palettes for the tests\n"
            .write(to: palettes.deletingLastPathComponent().appending(path: "extension.yaml"), atomically: true, encoding: .utf8)
        let files = [
            "clean.yaml": "name: Clean\nnodes: { root: { items: [{ title: One, icon: plus, action: { copy: x } }] } }",
            "icons.yaml": "name: Icons\nnodes: { root: { items: [{ title: One, icon: pluss, action: { copy: x } }] } }",
            "broken.yaml": "name: Broken\nnodes: { root: { list: ls } }",
        ]
        for (name, text) in files {
            try text.write(to: palettes.appending(path: name), atomically: true, encoding: .utf8)
        }
        let reply = await makeActions(appState).respond(to: Proto.Request(id: 7, method: Proto.PaletteList.self, args: .init()))
        let rows = try Dictionary(uniqueKeysWithValues: reply.result(of: Proto.PaletteList.self).palettes.map { ($0.id, $0) })
        #expect(rows["t/icons"]?.problems == ["root item 1 (One): icon: pluss is not an SF Symbol on this Mac"])
        #expect(rows["t/icons"]?.error == nil, "the palette still reads")
        #expect(rows["t/clean"]?.problems == nil)
        #expect(rows["t/broken"]?.problems == nil, "a file that does not read has its error only")
        #expect(rows["t/broken"]?.error != nil)
    }

    // MARK: - close.judge: the CLI's busy refusal is the GUI's verdict (0727)

    /// A project with two panes. The second runs a plain shell (a host with
    /// no server), and its host answers `answer`. The surfaces read the
    /// panes as `confirmClose` makes libghostty read them: busy for `true`
    /// and `always` (a plain shell has no OSC 133 marks), idle for `false`.
    private struct PlainShellProject {
        let state: AppState
        let actions: AppActions
        let project: Project
        let tab: TerminalTab
        let plain: Pane
        let asked: () -> Bool
    }

    private func plainShellProject(
        answer: Bool?,
        confirmClose: ConfirmCloseSurface = .true
    ) throws -> PlainShellProject {
        let state = TestModel.appState()
        let project = TestModel.project(state)
        state.splitPane(direction: .horizontal, projectID: project.id, projects: [project])
        let tab = try #require(state.model.tabs(of: project.id).first)
        let plain = try #require(tab.splitRoot.allPanes().last)
        var asked = false
        state.confirmCloseSurface = { confirmClose }
        state.paneNeedsConfirmClose = { $0.id == plain.id && confirmClose != .false }
        state.paneRunsPlainShell = { $0.id == plain.id }
        state.askPlainShellNeedsConfirmClose = { pane, _ in
            asked = true
            return pane.id == plain.id ? answer : nil
        }
        return PlainShellProject(state: state, actions: makeActions(state), project: project, tab: tab, plain: plain, asked: { asked })
    }

    private func judge(_ fx: PlainShellProject, _ args: Proto.CloseJudge.Args) async throws -> Bool {
        try await fx.actions.respond(to: Proto.Request(id: 20, method: Proto.CloseJudge.self, args: args))
            .result(of: Proto.CloseJudge.self).ask
    }

    @Test
    func close_judge_asks_for_a_plain_shell_that_its_host_calls_busy() async throws {
        let fx = try plainShellProject(answer: true)
        #expect(try await judge(fx, .init(pane: fx.plain.id.uuidString)))
        #expect(try await judge(fx, .init(tab: fx.tab.id.uuidString)))
        #expect(try await judge(fx, .init(project: fx.project.id.uuidString)))
    }

    @Test
    func close_judge_does_not_ask_for_a_plain_shell_that_its_host_calls_idle() async throws {
        let fx = try plainShellProject(answer: false)
        #expect(try await !judge(fx, .init(pane: fx.plain.id.uuidString)))
        #expect(try await !judge(fx, .init(tab: fx.tab.id.uuidString)))
        #expect(try await !judge(fx, .init(project: fx.project.id.uuidString)))
        #expect(fx.asked())
    }

    @Test
    func close_judge_asks_for_a_plain_shell_whose_host_does_not_answer() async throws {
        let fx = try plainShellProject(answer: nil)
        #expect(try await judge(fx, .init(pane: fx.plain.id.uuidString)))
    }

    /// With `false`, the surface's reading is the verdict: a busy pane
    /// closes, and no host is asked.
    @Test
    func close_judge_with_confirm_close_false_does_not_ask_and_asks_no_host() async throws {
        let fx = try plainShellProject(answer: true, confirmClose: .false)
        #expect(try await !judge(fx, .init(pane: fx.plain.id.uuidString)))
        #expect(try await !judge(fx, .init(project: fx.project.id.uuidString)))
        #expect(!fx.asked())
    }

    /// With `always`, libghostty reads every pane as busy, and no host is
    /// asked: an idle plain shell asks too.
    @Test
    func close_judge_with_confirm_close_always_asks_for_an_idle_pane_and_asks_no_host() async throws {
        let fx = try plainShellProject(answer: false, confirmClose: .always)
        #expect(try await judge(fx, .init(pane: fx.plain.id.uuidString)))
        #expect(!fx.asked())
    }

    /// A project remove judges the projects inside it, as Remove Project does.
    @Test
    func close_judge_of_a_project_reads_the_panes_of_the_projects_inside_it() async throws {
        let state = TestModel.appState()
        let parent = TestModel.project(state, name: "alpha", select: false)
        let child = TestModel.project(state, name: "child", parent: parent.id)
        let busy = try #require(state.panes(inProject: child.id).first)
        state.paneNeedsConfirmClose = { $0.id == busy.id }
        let ask = try await makeActions(state).respond(to: Proto.Request(
            id: 21, method: Proto.CloseJudge.self, args: .init(project: parent.id.uuidString)
        )).result(of: Proto.CloseJudge.self).ask
        #expect(ask)
    }

    @Test
    func close_judge_refuses_a_target_that_the_app_does_not_have_or_two_targets() async throws {
        let fx = try plainShellProject(answer: false)
        let unknown = await fx.actions.respond(to: Proto.Request(
            id: 22, method: Proto.CloseJudge.self, args: .init(pane: UUID().uuidString)
        ))
        #expect(unknown.err?.code == "not_found")
        let two = await fx.actions.respond(to: Proto.Request(
            id: 23, method: Proto.CloseJudge.self,
            args: .init(tab: fx.tab.id.uuidString, pane: fx.plain.id.uuidString)
        ))
        #expect(two.err?.code == "invalid_args")
        let none = await fx.actions.respond(to: Proto.Request(id: 24, method: Proto.CloseJudge.self, args: .init()))
        #expect(none.err?.code == "invalid_args")
    }
}
