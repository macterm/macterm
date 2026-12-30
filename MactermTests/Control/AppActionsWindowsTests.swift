import CoreGraphics
import Foundation
@testable import Macterm
import Testing

/// The actions on desktop widgets and layout files (`AppActions+Windows`).
@MainActor
struct AppActionsWindowsTests {
    private func makeActions() -> (AppActions, AppState) {
        let appState = TestModel.appState()
        appState.desktopScreens = { [DesktopScreen(name: "Test", visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875))] }
        appState.nativeDesktopWidgetFrames = { [] }
        appState.sessionClient.listSessions = { [] }
        let store = TestModel.projectStore(appState)
        store.onAdd = { [weak appState] in appState?.projectAdded($0) }
        return (AppActions(appState: appState, projectStore: store), appState)
    }

    /// The failure that `body` throws, or nil when it does not throw.
    private func failure(_ body: () throws -> some Any) -> AppActions.Failure? {
        do {
            _ = try body()
            return nil
        } catch let failure as AppActions.Failure {
            return failure
        } catch {
            Issue.record("not a Failure: \(error)")
            return nil
        }
    }

    // MARK: - Desktop widgets

    @Test
    func widget_new_adds_a_locked_three_by_three_widget() throws {
        let (actions, state) = makeActions()
        let info = try actions.widgetNew(.init())
        #expect(info.index == 1)
        #expect(info.size == "3x3")
        #expect(!info.editing)
        #expect(info.command == nil)
        #expect(info.session == state.desktopWidgets.first?.pane?.sessionName)
    }

    @Test
    func widget_new_takes_a_span_and_a_command() throws {
        let (actions, state) = makeActions()
        let info = try actions.widgetNew(.init(size: "4x2", run: "htop"))
        #expect(info.size == "4x2")
        #expect((info.columns, info.rows) == (4, 2))
        #expect(info.command == "htop")
        #expect(state.desktopWidgets.first?.pane?.start == .typed("htop"))
    }

    @Test
    func a_size_that_is_not_a_span_is_refused() {
        let (actions, state) = makeActions()
        // The old family names too.
        for size in ["huge", "large"] {
            let refused = failure { try actions.widgetNew(.init(size: size)) }
            #expect(refused?.code == "invalid_args")
            #expect(refused?.message.contains("COLUMNSxROWS") == true)
        }
        #expect(state.desktopWidgets.isEmpty)
    }

    @Test
    func widget_list_gives_every_widget_in_creation_order() {
        let (actions, state) = makeActions()
        let first = state.createDesktopWidget(span: DesktopWidgetSpan(columns: 1, rows: 1))
        let second = state.createDesktopWidget(span: DesktopWidgetSpan(columns: 2, rows: 2))
        state.beginEditingDesktopWidget(id: second.id)
        let widgets = actions.widgetList()
        #expect(widgets.map(\.id) == [first.id.uuidString, second.id.uuidString])
        #expect(widgets.map(\.index) == [1, 2])
        #expect(widgets.map(\.editing) == [false, true])
    }

    /// `set` finds the widget by index, `widget:N` or id.
    @Test
    func widget_set_resizes_by_any_selector() throws {
        let (actions, state) = makeActions()
        state.createDesktopWidget(span: DesktopWidgetSpan(columns: 1, rows: 1))
        let widget = state.createDesktopWidget(span: DesktopWidgetSpan(columns: 1, rows: 1))

        _ = try actions.widgetSet(.init(widget: "widget:2", size: "2x2"))
        #expect(widget.span == DesktopWidgetSpan(columns: 2, rows: 2))
        _ = try actions.widgetSet(.init(widget: widget.id.uuidString, size: "2x1"))
        #expect(widget.span == DesktopWidgetSpan(columns: 2, rows: 1))
        let info = try actions.widgetSet(.init(widget: "2", size: "1x1"))
        #expect(widget.span == DesktopWidgetSpan(columns: 1, rows: 1))
        #expect(info.index == 2)
    }

    /// `edit` answers `busy` while another widget is in edit, and `done`
    /// locks it.
    @Test
    func widget_edit_is_one_at_a_time_and_done_locks_it() throws {
        let (actions, state) = makeActions()
        let first = state.createDesktopWidget()
        state.createDesktopWidget()

        #expect(try actions.widgetEdit("1").editing)
        #expect(state.editingDesktopWidgetID == first.id)

        #expect(failure { try actions.widgetEdit("2") }?.code == "busy")
        #expect(state.editingDesktopWidgetID == first.id)

        actions.widgetDone()
        #expect(state.editingDesktopWidgetID == nil)
    }

    @Test
    func a_widget_selector_that_matches_nothing_is_not_found() {
        let (actions, state) = makeActions()
        state.createDesktopWidget()
        #expect(failure { try actions.widgetRemove(.init(widget: "widget:5")) }?.code == "not_found")
        #expect(state.desktopWidgets.count == 1)
    }

    @Test
    func widget_remove_removes_it() throws {
        let (actions, state) = makeActions()
        let widget = state.createDesktopWidget()
        try actions.widgetRemove(.init(widget: "1"))
        #expect(state.desktopWidget(id: widget.id) == nil)
    }

    // MARK: - Layout files

    @Test
    func layout_save_then_apply_round_trips() async throws {
        let (actions, appState) = makeActions()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-layout-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let project = try #require(actions.projectStore.add(Project(name: "roundtrip", path: dir.path)))
        appState.selectProject(project)

        // No file yet: apply says so.
        var refused: AppActions.Failure?
        do {
            try await actions.layoutApply(.init())
        } catch let failure as AppActions.Failure {
            refused = failure
        }
        #expect(refused?.code == "not_found")

        try await actions.layoutSave(.init())
        #expect(appState.projectFiles.find(forProjectPath: dir.path) != nil)

        // The project against its own save closes nothing: it applies with
        // no `--force`.
        try await actions.layoutApply(.init())
        #expect(appState.pendingDialog == nil)
    }

    @Test
    func layout_save_refuses_to_drop_a_run_line() async throws {
        let (actions, appState) = makeActions()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-layout-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let project = try #require(actions.projectStore.add(Project(name: "lossy", path: dir.path)))
        appState.selectProject(project)
        let files = appState.projectFiles.directoryURL
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        try "path: \(dir.path)\ntabs:\n  - { run: sleep 888 }\n"
            .write(to: files.appendingPathComponent("lossy.yaml"), atomically: true, encoding: .utf8)
        appState.sessionClient.listSessions = { nil }

        var refused: AppActions.Failure?
        do {
            try await actions.layoutSave(.init())
        } catch let failure as AppActions.Failure {
            refused = failure
        }

        #expect(refused?.code == "unavailable")
        #expect(refused?.message.contains("did not change the layout file") == true)
    }

    @Test
    func a_layout_of_a_project_with_no_folder_is_refused() async throws {
        let (actions, appState) = makeActions()
        _ = try #require(appState.ensurePinnedProject())
        var refused: AppActions.Failure?
        do {
            try await actions.layoutSave(.init(project: "pinned"))
        } catch let failure as AppActions.Failure {
            refused = failure
        }
        #expect(refused?.code == "invalid_args")
        #expect(refused?.message.contains("no folder and no layout file") == true)
    }
}
