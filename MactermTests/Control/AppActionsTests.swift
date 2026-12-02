import Foundation
@testable import Macterm
import Testing

/// The app actions that the server relays (`AppActions`): each one runs the
/// v1 verb of `ControlHandler` and answers with the protocol's types.
@MainActor
struct AppActionsTests {
    private typealias Proto = MactermProtocol

    private func makeActions(_ appState: AppState = TestModel.appState()) -> AppActions {
        let projectStore = TestModel.projectStore(appState)
        return AppActions(
            handler: ControlHandler(appState: appState, projectStore: projectStore) { _, _ in .unreachable },
            appState: appState,
            optionAsAlt: { .left }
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
            args: .init(id: pane.sessionName)
        ))
        .result(of: Proto.PaneSurface.self).surface
        #expect(writable.readOnly == false)
        #expect(writable.optionAsAlt == .left)
        // The test makes no view: no sizes and no scale.
        #expect(writable.cellWidthPx == nil)
        #expect(writable.contentScale == nil)

        SurfaceRegistry.shared.preferredSurface(of: pane).isReadOnly = true
        defer { SurfaceRegistry.shared.preferredSurface(of: pane).isReadOnly = false }
        let readOnly = try await actions.respond(to: Proto.Request(
            id: 4,
            method: Proto.PaneSurface.self,
            args: .init(id: pane.sessionName)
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
            args: .init(id: pane.sessionName, reset: true)
        ))
        #expect(noView.err?.code == "refused")
        #expect(noView.err?.message == "The pane has no view.")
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
            args: .init(id: pane.sessionName)
        )).result(of: Proto.PanePassword.self)
        #expect(password.password == .init(phase: "idle", saved: false))

        let copyMode = await actions.respond(to: Proto.Request(
            id: 3,
            method: Proto.PaneCopyMode.self,
            args: .init(id: pane.sessionName, action: "enter")
        ))
        #expect(copyMode.err?.message == "that pane has no surface")

        let readOnly = await actions.respond(to: Proto.Request(id: 4, method: Proto.PaneReadOnly.self, args: .init(id: pane.sessionName)))
        #expect(readOnly.err?.message == "that pane has no surface")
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
            args: .init(id: pane.sessionName, action: "key", chord: "nokey")
        ))
        #expect(badChord.err?.code == "invalid_args")

        let key = await actions.respond(to: Proto.Request(
            id: 2,
            method: Proto.PaneCopyMode.self,
            args: .init(id: pane.sessionName, action: "key", chord: "k")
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
            args: .init(id: pane.sessionName, text: "x")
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
            args: .init(id: pane.sessionName, x: 1, y: 1)
        ))
        #expect(noView.err?.code == "refused")
        #expect(noView.err?.message == "The pane has no view.")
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

        for (n, session) in ["macterm-none", pane.sessionName].enumerated() {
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
            args: .init(id: pane.sessionName, cols: 80, rows: 24)
        ))
        #expect(noView.err?.code == "refused")
        #expect(noView.err?.message == "the pane's terminal is not live yet (or its cell size is unknown)")
        #expect(noView.err?.hint == "select its tab one time to start its terminal, then try again")

        let zero = await actions.respond(to: Proto.Request(
            id: 9,
            method: Proto.PaneResize.self,
            args: .init(id: pane.sessionName, cols: 0, rows: 24)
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

        // A v1 error keeps its text: `--window` names no window.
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
}
