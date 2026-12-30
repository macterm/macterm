import CoreGraphics
import Foundation
@testable import Macterm
import Testing

@MainActor
struct AppStateDesktopWidgetsTests {
    /// A centered medium widget lands at (548, 520) on this screen.
    private static let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)
    private static let medium = DesktopWidgetSpan.medium

    /// A `gui-state.json` on disk plus an AppState placing widgets on a fixed
    /// screen.
    private func makeFixture() throws -> (state: AppState, storeURL: URL, dir: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-widget-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let storeURL = dir.appendingPathComponent("gui-state.json")
        return (makeState(storeURL: storeURL, dir: dir), storeURL, dir)
    }

    /// An AppState over a new server, or, with `relaunching`, a relaunch:
    /// a second AppState on the server of that state, with the same files.
    private func makeState(
        storeURL: URL,
        dir: URL,
        screens: [CGRect] = [screen],
        names: [String]? = nil,
        relaunching prior: AppState? = nil
    ) -> AppState {
        let projectFiles = ProjectFileStore(directoryURL: dir.appendingPathComponent("projects", isDirectory: true))
        let gui = GUIStateStore(fileURL: storeURL)
        let state = if let prior {
            TestModel.relaunch(prior, guiStateStore: gui, projectFiles: projectFiles)
        } else {
            TestModel.appState(guiStateStore: gui, projectFiles: projectFiles, quickTerminal: QuickTerminalSplitState())
        }
        let named = zip(screens, names ?? screens.indices.map { "Screen \($0 + 1)" })
            .map { DesktopScreen(name: $1, visibleFrame: $0) }
        state.desktopScreens = { named }
        state.nativeDesktopWidgetFrames = { [] }
        // A listing that fails reattaches every restored widget — the
        // default here, so no test respawns a session it didn't ask to.
        var sessionClient = recordingClient(into: WidgetKills())
        sessionClient.listSessions = { nil }
        state.sessionClient = sessionClient
        return state
    }

    private func recordingClient(into killed: WidgetKills) -> SessionClient {
        SessionClient(
            runsSessions: { false },
            isBundled: { true },
            killSession: { name in await killed.append(name) },
            killRemoteSession: { _, name in await killed.append(name) },
            listSessions: { [] },
            endV1Sessions: { _ in true }
        )
    }

    private func savedWidgets(_ storeURL: URL) -> [DesktopWidgetState] {
        GUIStateStore(fileURL: storeURL).load()?.desktopWidgets ?? []
    }

    /// The session names of the panes of a widget's project in the model.
    private func modelSessions(_ state: AppState, widget id: UUID) -> [String] {
        state.model.tabs(of: id).flatMap { $0.splitRoot.allPanes().map(\.session) }
    }

    // MARK: - Create

    /// A new widget is durable the moment it exists — a crash must not orphan
    /// the shell the user just placed on the desktop — and it starts locked
    /// in the middle of the screen.
    @Test
    func a_new_widget_is_locked_centered_and_persisted_at_once() throws {
        let (state, storeURL, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.restoreSelection(projects: [])

        let widget = state.createDesktopWidget(span: Self.medium, command: "htop")

        #expect(state.editingDesktopWidgetID == nil)
        #expect(widget.topLeft == CGPoint(x: 548, y: 520))
        let saved = try #require(savedWidgets(storeURL).first)
        #expect(saved.id == widget.id)
        #expect((saved.columns, saved.rows) == (2, 1))
        #expect(saved.command == "htop")
        #expect(CGPoint(x: saved.topLeftX, y: saved.topLeftY) == widget.topLeft)
        // The tab is in the server's model, in the widget's own project.
        let project = try #require(state.model.project(widget.id))
        #expect(project.sidebar == .none)
        #expect(project.singleTab)
        #expect(modelSessions(state, widget: widget.id) == [widget.pane?.sessionName])
    }

    @Test
    func new_widgets_take_free_cells_rather_than_stacking() throws {
        let (state, _, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = state.createDesktopWidget(span: Self.medium)
        let second = state.createDesktopWidget(span: Self.medium)
        #expect(!first.frame.insetBy(dx: 1, dy: 1).intersects(second.frame))
    }

    @Test
    func a_widget_created_without_a_size_is_three_by_three() throws {
        let (state, _, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        let widget = state.createDesktopWidget()
        #expect(widget.span == DesktopWidgetSpan(columns: 3, rows: 3))
    }

    /// Until the launch restore has run, the GUI state is not known — a save
    /// then would write that emptiness over the file about to be restored.
    @Test
    func a_widget_created_before_the_launch_restore_saves_nothing() throws {
        let (state, storeURL, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sentinel = #"{"version": 1, "pinned": [], "windows": []}"#
        try sentinel.write(to: storeURL, atomically: true, encoding: .utf8)

        state.createDesktopWidget()

        #expect(try String(contentsOf: storeURL, encoding: .utf8) == sentinel)
    }

    // MARK: - Editing

    /// One widget at a time: the edited one has to be locked before another
    /// can be unlocked.
    @Test
    func only_one_widget_can_be_edited_at_a_time() throws {
        let (state, _, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = state.createDesktopWidget()
        let second = state.createDesktopWidget()

        #expect(state.beginEditingDesktopWidget(id: first.id))
        #expect(state.editingDesktopWidgetID == first.id)
        #expect(!state.canEditDesktopWidget(id: second.id))
        #expect(!state.beginEditingDesktopWidget(id: second.id))
        #expect(state.editingDesktopWidgetID == first.id)

        state.endEditingDesktopWidget()
        #expect(state.editingDesktopWidgetID == nil)
        #expect(state.beginEditingDesktopWidget(id: second.id))
        #expect(state.editingDesktopWidgetID == second.id)
    }

    @Test
    func removing_the_edited_widget_frees_the_edit_slot() throws {
        let (state, _, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        let widget = state.createDesktopWidget()
        state.beginEditingDesktopWidget(id: widget.id)
        state.removeDesktopWidget(id: widget.id)
        #expect(state.editingDesktopWidgetID == nil)
    }

    // MARK: - Geometry

    /// Letting go of a drag or a resize settles the widget on the grid, and
    /// that is what persists.
    @Test
    func a_dropped_or_resized_widget_settles_on_the_grid_and_persists() throws {
        let (state, storeURL, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.restoreSelection(projects: [])
        let widget = state.createDesktopWidget(span: Self.medium)

        state.settleDesktopWidget(id: widget.id, frame: CGRect(x: 30, y: 500, width: 530, height: 345))

        #expect(widget.span == DesktopWidgetSpan(columns: 3, rows: 2))
        #expect(widget.topLeft == CGPoint(x: 26, y: 842))
        let saved = try #require(savedWidgets(storeURL).first)
        #expect((saved.columns, saved.rows) == (3, 2))
        #expect(CGPoint(x: saved.topLeftX, y: saved.topLeftY) == CGPoint(x: 26, y: 842))
    }

    /// A widget settles around its neighbours, never onto them — but its own
    /// old frame is no obstacle.
    @Test
    func a_widget_settles_around_its_neighbours_but_not_around_itself() throws {
        let (state, _, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        let still = state.createDesktopWidget(span: Self.medium)
        // Onto the grid first: a new widget sits off it, in the exact middle.
        state.settleDesktopWidget(id: still.id, frame: still.frame)
        #expect(still.topLeft == CGPoint(x: 566, y: 482))
        let moving = state.createDesktopWidget(span: Self.medium)
        #expect(moving.topLeft == CGPoint(x: 386, y: 662))

        state.settleDesktopWidget(id: moving.id, frame: moving.frame)
        #expect(moving.topLeft == CGPoint(x: 386, y: 662))

        state.settleDesktopWidget(id: moving.id, frame: still.frame)
        #expect(!moving.frame.insetBy(dx: 1, dy: 1).intersects(still.frame))
    }

    /// The system's widgets line our widgets up and are never covered by
    /// them.
    @Test
    func widgets_line_up_with_and_never_cover_the_systems_own() throws {
        let (state, _, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        let native = CGRect(x: 507, y: 401, width: 344, height: 164)
        state.nativeDesktopWidgetFrames = { [native] }
        let widget = state.createDesktopWidget(span: Self.medium)

        state.settleDesktopWidget(id: widget.id, frame: CGRect(x: 520, y: 380, width: 344, height: 164))

        #expect(!widget.frame.insetBy(dx: 1, dy: 1).intersects(native))
        #expect((widget.topLeft.x - native.minX).truncatingRemainder(dividingBy: DesktopWidgetGrid.pitch) == 0)
        #expect((native.maxY - widget.topLeft.y).truncatingRemainder(dividingBy: DesktopWidgetGrid.pitch) == 0)
    }

    @Test
    func picking_a_size_keeps_the_top_left_corner() throws {
        let (state, _, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        let widget = state.createDesktopWidget(span: DesktopWidgetSpan.small)
        // A new widget is off the grid until it first settles onto it.
        state.settleDesktopWidget(id: widget.id, frame: widget.frame)
        let corner = widget.topLeft
        state.setDesktopWidgetSpan(DesktopWidgetSpan.large, id: widget.id)
        #expect(widget.span == DesktopWidgetSpan.large)
        #expect(widget.topLeft == corner)
    }

    // MARK: - Restore

    /// Launch hands every widget back as it was — same id, span, spot and
    /// command, and the same session name, which is what reattaches it — and
    /// every one locked, whatever was being edited at quit.
    @Test
    func restoreSelection_hands_the_widgets_back_locked() throws {
        let (writer, storeURL, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        writer.restoreSelection(projects: [])
        let first = writer.createDesktopWidget(span: DesktopWidgetSpan.small, command: "top")
        let second = writer.createDesktopWidget(span: DesktopWidgetSpan(columns: 3, rows: 2))
        writer.beginEditingDesktopWidget(id: second.id)

        let state = makeState(storeURL: storeURL, dir: dir, relaunching: writer)
        state.restoreSelection(projects: [])

        #expect(state.desktopWidgets.map(\.id) == [first.id, second.id])
        #expect(state.editingDesktopWidgetID == nil)
        let restoredFirst = try #require(state.desktopWidget(id: first.id))
        #expect(restoredFirst.span == DesktopWidgetSpan.small)
        #expect(restoredFirst.command == "top")
        #expect(restoredFirst.topLeft == first.topLeft)
        #expect(restoredFirst.pane?.sessionName == first.pane?.sessionName)
        #expect(restoredFirst.pane?.projectID == first.id)
        #expect(state.desktopWidget(id: second.id)?.span == DesktopWidgetSpan(columns: 3, rows: 2))
    }

    /// A widget saved on a display that has since gone away is placed afresh
    /// on a screen that exists, not restored where nobody can reach it.
    @Test
    func a_widget_whose_display_is_gone_is_placed_on_a_screen_that_exists() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-widget-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeURL = dir.appendingPathComponent("gui-state.json")
        let external = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let writer = makeState(storeURL: storeURL, dir: dir, screens: [external])
        writer.restoreSelection(projects: [])
        let widget = writer.createDesktopWidget(span: Self.medium)
        #expect(widget.frame.minX > 1440)

        let state = makeState(storeURL: storeURL, dir: dir, screens: [Self.screen], relaunching: writer)
        state.restoreSelection(projects: [])

        let restored = try #require(state.desktopWidget(id: widget.id))
        #expect(DesktopWidgetGrid.isReachable(restored.frame, on: [Self.screen]))
    }

    /// The first v2 launch ends the v1 sessions that the restored panes
    /// name: a restored widget's is one of them.
    @Test
    func the_first_v2_launch_ends_a_restored_widgets_v1_session() async throws {
        let (writer, storeURL, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        writer.restoreSelection(projects: [])
        let widget = writer.createDesktopWidget()
        let widgetSession = try #require(widget.pane?.sessionName)

        let ended = WidgetKills()
        var sessionClient = recordingClient(into: ended)
        sessionClient.endV1Sessions = { names in
            for name in names {
                await ended.append(name)
            }
            return true
        }
        let state = makeState(storeURL: storeURL, dir: dir, relaunching: writer)
        state.sessionClient = sessionClient
        state.v1SessionsEnded = .init(read: { false }, write: {})
        state.restoreSelection(projects: [])

        await ended.settle(expecting: 1)
        #expect(await ended.names.contains(widgetSession))
    }

    /// A widget with a kept v1 session keeps its pane, though the server does
    /// not list the session. When `widgets.yaml` removed the widget, its
    /// session ends: no pane would show it.
    @Test
    func a_widget_keeps_its_busy_v1_session_until_the_file_removes_it() async throws {
        let (writer, storeURL, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        writer.restoreSelection(projects: [])
        let listed = writer.createDesktopWidget(name: "a")
        let removed = writer.createDesktopWidget(name: "b")
        let sessions = try [#require(listed.pane?.sessionName), #require(removed.pane?.sessionName)]
        defer { sessions.forEach(KeptV1Sessions.shared.remove) }
        try writeLayout("widgets:\n  - name: a\n    size: 2x2\n", in: dir)

        let state = makeState(storeURL: storeURL, dir: dir, relaunching: writer)
        let ended = LockedBox<[String]?>(nil)
        var sessionClient = recordingClient(into: WidgetKills())
        sessionClient.v1SessionsToKeep = { $0.intersection(sessions) }
        sessionClient.endV1Sessions = { names in
            ended.mutate { $0 = names }
            return true
        }
        state.sessionClient = sessionClient
        let flag = LockedBox(false)
        state.v1SessionsEnded = .init(read: { false }, write: { flag.mutate { $0 = true } })
        state.restoreSelection(projects: [])

        let deadline = Date().addingTimeInterval(5)
        while ended.value == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        // The quick terminal's idle session is in the list too.
        #expect(try #require(ended.value).filter(sessions.contains) == [sessions[1]])
        await state.materializeRestoredDesktopWidgets([listed.id])
        #expect(state.desktopWidget(id: listed.id)?.pane?.sessionName == sessions[0])
        #expect(!flag.value)
    }

    // MARK: - Seen

    /// A widget's tab is not in `projects`. The pane of the widget that the
    /// user edits is seen when the flags arrive while the widget is key, and
    /// the app need not be active.
    @Test
    func the_pane_of_a_key_widget_is_seen_when_its_flags_arrive() throws {
        let (state, _, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.isAppActive = { false }
        var keyPaneIDs: Set<UUID> = []
        state.paneIsInKeyWindow = { keyPaneIDs.contains($0.id) }
        let widget = state.createDesktopWidget()
        let pane = try #require(widget.pane)
        #expect(state.beginEditingDesktopWidget(id: widget.id))
        let flags = MactermProtocol.Attention(unseen: true, failed: true)

        pane.receiveAttention(flags)
        state.paneAttentionDidChange(paneID: pane.id)
        #expect(pane.attention == flags)

        keyPaneIDs = [pane.id]
        state.paneAttentionDidChange(paneID: pane.id)
        #expect(pane.attention == MactermProtocol.Attention())
    }

    /// A locked widget shows no done or failed mark: its pane is seen when
    /// the flags arrive, also when no panel is key and the app is not active.
    @Test
    func the_pane_of_a_locked_widget_is_seen_when_its_flags_arrive() throws {
        let (state, _, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.isAppActive = { false }
        state.paneIsInKeyWindow = { _ in false }
        let pane = try #require(state.createDesktopWidget().pane)

        pane.receiveAttention(MactermProtocol.Attention(unseen: true, failed: true))
        state.paneAttentionDidChange(paneID: pane.id)

        #expect(pane.attention == MactermProtocol.Attention())
    }

    /// A mark that came while the user edited the widget, with its panel not
    /// key, clears when the widget locks.
    @Test
    func locking_a_widget_clears_the_mark_of_its_pane() throws {
        let (state, _, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.isAppActive = { false }
        state.paneIsInKeyWindow = { _ in false }
        let widget = state.createDesktopWidget()
        let pane = try #require(widget.pane)
        #expect(state.beginEditingDesktopWidget(id: widget.id))
        let flags = MactermProtocol.Attention(unseen: true, failed: true)
        pane.receiveAttention(flags)
        state.paneAttentionDidChange(paneID: pane.id)
        #expect(pane.attention == flags)

        state.endEditingDesktopWidget()

        #expect(pane.attention == MactermProtocol.Attention())
    }

    // MARK: - Remove / exit

    /// The widget's project leaves the model; the server ends its session
    /// (the server's own tests cover the end).
    @Test
    func removing_a_widget_removes_its_project_and_forgets_it() throws {
        let (state, storeURL, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.restoreSelection(projects: [])
        let keep = state.createDesktopWidget()
        let gone = state.createDesktopWidget()
        let gonePane = try #require(gone.pane)

        state.removeDesktopWidget(id: gone.id)

        #expect(state.model.project(gone.id) == nil)
        #expect(state.model.pane(gonePane.id) == nil)
        #expect(state.model.project(keep.id) != nil)
        #expect(state.desktopWidgets.map(\.id) == [keep.id])
        #expect(savedWidgets(storeURL).map(\.id) == [keep.id])
    }

    /// A widget always holds a terminal: when its shell exits it starts over
    /// in a new session (the old one is disposed of) instead of closing.
    @Test
    func a_widget_whose_shell_exits_starts_over_in_a_new_session() throws {
        let (state, storeURL, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.restoreSelection(projects: [])
        let widget = state.createDesktopWidget(command: "htop")
        let oldPane = try #require(widget.pane)
        let oldSession = oldPane.sessionName

        state.desktopWidgetShellExited(id: widget.id)

        // The old pane leaves the model, and the server ends its session.
        #expect(state.model.pane(oldPane.id) == nil)
        let newSession = try #require(widget.pane?.sessionName)
        #expect(newSession != oldSession)
        #expect(widget.pane?.start == .typed("htop"))
        #expect(savedWidgets(storeURL).map(\.id) == [widget.id])
        #expect(modelSessions(state, widget: widget.id) == [newSession])
    }

    /// The presenter follows every change, so the desktop always matches the
    /// model.
    @Test
    func the_presenter_sees_every_change() throws {
        let (state, _, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        let presenter = RecordingPresenter()
        state.attachDesktopWidgetPresenter(presenter)
        let widget = state.createDesktopWidget()
        state.beginEditingDesktopWidget(id: widget.id)
        state.endEditingDesktopWidget()
        state.removeDesktopWidget(id: widget.id)
        #expect(presenter.syncs == [
            .init(ids: [], editing: nil),
            .init(ids: [widget.id], editing: nil),
            .init(ids: [widget.id], editing: widget.id),
            .init(ids: [widget.id], editing: nil),
            .init(ids: [], editing: nil),
        ])
    }
}

extension AppStateDesktopWidgetsTests {
    /// The fixture's projects directory is a custom one, so the layout files
    /// sit inside it (`ProjectFileStore.configDirectoryURL`).
    private func layoutFile(_ dir: URL) -> URL {
        dir.appendingPathComponent("projects/widgets.yaml")
    }

    private func writeLayout(_ yaml: String, in dir: URL) throws {
        try FileManager.default.createDirectory(
            at: layoutFile(dir).deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try yaml.write(to: layoutFile(dir), atomically: true, encoding: .utf8)
    }

    private func declared(_ dir: URL) throws -> [WidgetDeclaration] {
        try WidgetLayoutFile.parse(yaml: String(contentsOf: layoutFile(dir), encoding: .utf8)).widgets ?? []
    }

    // MARK: - Display changes

    /// The measured case: a 32-inch external display at 3008×1692 and the
    /// laptop at 1920×1243, one connected at a time.
    private static let external = DesktopScreen(
        name: "LG HDR 4K",
        visibleFrame: CGRect(x: 0, y: 0, width: 3008, height: 1662),
        resolution: CGSize(width: 3008, height: 1692)
    )
    private static let laptop = DesktopScreen(
        name: "Built-in Retina Display",
        visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1205),
        resolution: CGSize(width: 1920, height: 1243)
    )

    /// The displays a test plugs in and out.
    private final class Displays {
        var screens: [DesktopScreen]
        init(_ screens: [DesktopScreen]) {
            self.screens = screens
        }
    }

    private func makeDisplayFixture(_ displays: Displays) throws -> (state: AppState, storeURL: URL, dir: URL) {
        let fixture = try makeFixture()
        fixture.state.desktopScreens = { displays.screens }
        fixture.state.restoreSelection(projects: [])
        return fixture
    }

    /// Put `widget` at a default-lattice cell of `screen`, as a drag would.
    private func place(_ widget: DesktopWidget, column: Int, row: Int, on screen: DesktopScreen, in state: AppState) {
        state.settleDesktopWidget(id: widget.id, frame: DesktopWidgetGrid.frame(
            topLeft: DesktopWidgetGrid.topLeft(column: column, row: row, in: screen.visibleFrame),
            span: widget.span
        ))
    }

    /// Unplugging moves the widget onto the laptop at the same offsets from
    /// the top-left, records nothing there, and plugging back in puts it
    /// exactly where it was. widgets.yaml keeps declaring the external cell.
    @Test
    func a_widget_follows_the_displays_and_comes_back_when_they_do() throws {
        let displays = Displays([Self.external])
        let (state, _, dir) = try makeDisplayFixture(displays)
        defer { try? FileManager.default.removeItem(at: dir) }
        let widget = state.createDesktopWidget(span: Self.medium)
        place(widget, column: 2, row: 1, on: Self.external, in: state)
        #expect(widget.topLeft == CGPoint(x: 386, y: 1449))
        let recorded = widget.placements

        displays.screens = [Self.laptop]
        state.desktopScreensDidChange()
        #expect(widget.topLeft == CGPoint(x: 386, y: 992))
        #expect(widget.placements == recorded)
        let entry = try #require(try declared(dir).first)
        #expect((entry.display, entry.column, entry.row) == ("LG HDR 4K", 2, 1))

        displays.screens = [Self.external]
        state.desktopScreensDidChange()
        #expect(widget.topLeft == CGPoint(x: 386, y: 1449))
    }

    /// Moving it on the laptop gives the laptop its own spot without costing
    /// the external display its one.
    @Test
    func each_display_keeps_its_own_spot() throws {
        let displays = Displays([Self.external])
        let (state, _, dir) = try makeDisplayFixture(displays)
        defer { try? FileManager.default.removeItem(at: dir) }
        let widget = state.createDesktopWidget(span: Self.medium)
        place(widget, column: 8, row: 4, on: Self.external, in: state)
        let onExternal = widget.topLeft

        displays.screens = [Self.laptop]
        state.desktopScreensDidChange()
        place(widget, column: 0, row: 0, on: Self.laptop, in: state)
        let onLaptop = widget.topLeft
        #expect(onLaptop == CGPoint(x: 26, y: 1172))

        displays.screens = [Self.external]
        state.desktopScreensDidChange()
        #expect(widget.topLeft == onExternal)
        displays.screens = [Self.laptop]
        state.desktopScreensDidChange()
        #expect(widget.topLeft == onLaptop)
    }

    /// Projections pushed in from beyond the small screen's edge would land
    /// on each other; the second moves to a free cell instead.
    @Test
    func projected_widgets_never_stack() throws {
        let displays = Displays([Self.external])
        let (state, _, dir) = try makeDisplayFixture(displays)
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = state.createDesktopWidget(span: Self.medium)
        let second = state.createDesktopWidget(span: Self.medium)
        place(first, column: 14, row: 1, on: Self.external, in: state)
        place(second, column: 14, row: 2, on: Self.external, in: state)

        displays.screens = [Self.laptop]
        state.desktopScreensDidChange()
        #expect(first.frame.maxX <= Self.laptop.visibleFrame.maxX)
        #expect(second.frame.maxX <= Self.laptop.visibleFrame.maxX)
        #expect(!first.frame.insetBy(dx: 1, dy: 1).intersects(second.frame))
    }

    /// Quit on the external display, relaunch on the laptop: the widget comes
    /// back projected, and its placements come back with it.
    @Test
    func a_relaunch_on_another_display_projects_the_saved_placement() throws {
        let displays = Displays([Self.external])
        let (writer, storeURL, dir) = try makeDisplayFixture(displays)
        defer { try? FileManager.default.removeItem(at: dir) }
        let widget = writer.createDesktopWidget(span: Self.medium)
        place(widget, column: 2, row: 1, on: Self.external, in: writer)

        let laptopOnly = Displays([Self.laptop])
        let state = makeState(storeURL: storeURL, dir: dir, relaunching: writer)
        state.desktopScreens = { laptopOnly.screens }
        state.restoreSelection(projects: [])
        let restored = try #require(state.desktopWidget(id: widget.id))
        #expect(restored.topLeft == CGPoint(x: 386, y: 992))
        #expect(restored.placements == widget.placements)
    }

    /// A cell edited into widgets.yaml for a display that isn't connected is
    /// where the widget goes when it is; meanwhile it stays put.
    @Test
    func a_declared_cell_on_a_disconnected_display_waits_for_it() throws {
        let displays = Displays([Self.external])
        let (state, _, dir) = try makeDisplayFixture(displays)
        defer { try? FileManager.default.removeItem(at: dir) }
        let widget = state.createDesktopWidget(span: Self.medium, name: "logs")
        place(widget, column: 2, row: 1, on: Self.external, in: state)
        displays.screens = [Self.laptop]
        state.desktopScreensDidChange()
        let onLaptop = widget.topLeft

        try writeLayout("widgets:\n  - name: logs\n    size: 2x1\n    column: 5\n    row: 3\n    display: LG HDR 4K\n", in: dir)
        state.writeWidgetLayout()
        #expect(widget.topLeft == onLaptop)
        let entry = try #require(try declared(dir).first)
        #expect((entry.display, entry.column, entry.row) == ("LG HDR 4K", 5, 3))

        displays.screens = [Self.external]
        state.desktopScreensDidChange()
        #expect(widget.topLeft == DesktopWidgetGrid.topLeft(column: 5, row: 3, in: Self.external.visibleFrame))
    }

    /// An entry written before displays were always named leaves out the
    /// primary one; reading it back is not a move.
    @Test
    func an_entry_without_a_display_means_the_primary_one() throws {
        let (state, _, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.restoreSelection(projects: [])
        let neighbour = state.createDesktopWidget(span: Self.medium, name: "neighbour")
        let widget = state.createDesktopWidget(span: Self.medium, name: "logs")
        // Off the default lattice, joined to its neighbour's.
        state.settleDesktopWidget(id: widget.id, frame: DesktopWidgetGrid.frame(
            topLeft: CGPoint(x: neighbour.frame.minX, y: neighbour.frame.minY - DesktopWidgetGrid.gap),
            span: widget.span
        ))
        let settled = widget.topLeft
        let entry = state.desktopWidgetDeclaration(widget)
        let column = try #require(entry.column)
        let row = try #require(entry.row)
        let yaml = "widgets:\n  - name: logs\n    size: 2x1\n    column: \(column)\n    row: \(row)\n"

        let (neighbourColumn, neighbourRow) = try (
            #require(state.desktopWidgetDeclaration(neighbour).column),
            #require(state.desktopWidgetDeclaration(neighbour).row)
        )
        try writeLayout(yaml + "  - name: neighbour\n    size: 2x1\n    column: \(neighbourColumn)\n    row: \(neighbourRow)\n", in: dir)
        state.writeWidgetLayout()
        #expect(widget.topLeft == settled)
    }

    /// A snapshot from before placements existed takes its placement from
    /// where the widget was, when that is still on a screen.
    @Test
    func a_snapshot_without_placements_takes_one_from_where_the_widget_was() throws {
        let (state, _, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        func snapshot(x: Double, y: Double) -> DesktopWidgetState {
            DesktopWidgetState(id: UUID(), columns: 2, rows: 1, topLeftX: x, topLeftY: y)
        }
        let onScreen = snapshot(x: 206, y: 662)
        let offScreen = snapshot(x: 5000, y: 662)
        state.restoreDesktopWidgets([onScreen, offScreen])

        let kept = try #require(state.desktopWidget(id: onScreen.id))
        #expect(kept.topLeft == CGPoint(x: 206, y: 662))
        #expect(kept.placements == [DesktopWidgetPlacement(
            topLeft: kept.topLeft,
            on: DesktopScreen(name: "Screen 1", visibleFrame: Self.screen)
        )])
        let moved = try #require(state.desktopWidget(id: offScreen.id))
        #expect(Self.screen.contains(moved.frame))
        #expect(moved.placements.count == 1)
    }

    // MARK: - widgets.yaml

    /// The file follows every change: it declares each widget's size, grid
    /// cell, display and recipe.
    @Test
    func widgets_yaml_declares_every_widget_after_a_change() throws {
        let (state, _, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.restoreSelection(projects: [])
        state.createDesktopWidget(span: Self.medium, name: "logs", command: "tail -f log")

        let entries = try declared(dir)
        #expect(entries == [WidgetDeclaration(
            name: "logs", size: "2x1", column: 3, row: 2, display: "Screen 1", cwd: nil, run: "tail -f log"
        )])
        let text = try String(contentsOf: layoutFile(dir), encoding: .utf8)
        #expect(text.contains(WidgetLayoutFile.schemaModeline))
    }

    @Test
    func a_widget_on_another_display_names_it() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-widget-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let external = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let state = makeState(
            storeURL: dir.appendingPathComponent("gui-state.json"),
            dir: dir,
            screens: [Self.screen, external],
            names: ["Built-in", "Studio Display"]
        )
        state.restoreSelection(projects: [])
        let widget = state.createDesktopWidget(span: DesktopWidgetSpan.small)
        state.settleDesktopWidget(id: widget.id, frame: DesktopWidgetGrid.frame(
            topLeft: DesktopWidgetGrid.topLeft(column: 1, row: 2, in: external),
            span: widget.span
        ))

        let entry = try #require(try declared(dir).first)
        #expect(entry.display == "Studio Display")
        #expect((entry.column, entry.row) == (1, 2))
    }

    /// Nobody who never had a widget gets a file.
    @Test
    func no_file_is_written_without_widgets() throws {
        let (state, _, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.restoreSelection(projects: [])
        state.persistForTermination()
        #expect(!FileManager.default.fileExists(atPath: layoutFile(dir).path))
    }

    /// At launch the file decides: an entry added by hand becomes a widget
    /// running its recipe in its cell, an entry removed takes its widget
    /// (and session) with it, and an edited entry resizes and moves its
    /// widget while it keeps its session.
    @Test
    func the_file_decides_membership_and_geometry_at_launch() throws {
        let (writer, storeURL, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        writer.restoreSelection(projects: [])
        let kept = writer.createDesktopWidget(span: Self.medium, name: "kept")
        let dropped = writer.createDesktopWidget(span: Self.medium, name: "dropped")
        let droppedPane = try #require(dropped.pane)
        try writeLayout("""
        widgets:
          - name: kept
            size: 2x2
            column: 0
            row: 0
          - name: added
            size: 1x1
            column: 5
            row: 2
            run: htop
        """, in: dir)

        let state = makeState(storeURL: storeURL, dir: dir, relaunching: writer)
        state.restoreSelection(projects: [])

        #expect(state.desktopWidgets.map(\.name) == ["kept", "added"])
        let restoredKept = try #require(state.desktopWidget(id: kept.id))
        #expect(restoredKept.pane?.sessionName == kept.pane?.sessionName)
        #expect(restoredKept.span == DesktopWidgetSpan.large)
        #expect(restoredKept.topLeft == DesktopWidgetGrid.topLeft(column: 0, row: 0, in: Self.screen))
        let added = try #require(state.desktopWidgets.last)
        #expect(added.span == DesktopWidgetSpan.small)
        #expect(added.topLeft == DesktopWidgetGrid.topLeft(column: 5, row: 2, in: Self.screen))
        #expect(added.pane?.start == .typed("htop"))
        // The dropped widget's project leaves the model, and the server ends
        // its session.
        #expect(state.model.project(dropped.id) == nil)
        #expect(state.model.pane(droppedPane.id) == nil)
    }

    /// An absent file is "no input", never "remove every widget".
    @Test
    func an_absent_file_removes_nothing_and_is_rewritten() throws {
        let (writer, storeURL, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        writer.restoreSelection(projects: [])
        let widget = writer.createDesktopWidget()
        try FileManager.default.removeItem(at: layoutFile(dir))

        let state = makeState(storeURL: storeURL, dir: dir, relaunching: writer)
        state.restoreSelection(projects: [])

        #expect(state.desktopWidgets.map(\.id) == [widget.id])
        #expect(try declared(dir).count == 1)
    }

    /// A file edited while Macterm runs is absorbed before Macterm's next
    /// write: an edit applies, and removing a live widget's entry does not
    /// kill it mid-session (that waits for the next launch) — but the entry
    /// stays out of the file, rather than the write putting it back. A widget
    /// created since the file was written is not mistaken for one the user
    /// removed.
    @Test
    func an_external_edit_is_absorbed_before_the_next_write() throws {
        let (state, _, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.restoreSelection(projects: [])
        let resized = state.createDesktopWidget(span: Self.medium, name: "resized")
        let unlisted = state.createDesktopWidget(span: Self.medium, name: "unlisted")
        try writeLayout("""
        widgets:
          - name: resized
            size: 4x2
            column: 0
            row: 0
        """, in: dir)

        state.createDesktopWidget(span: DesktopWidgetSpan.small, name: "third")

        #expect(resized.span == DesktopWidgetSpan.extraLarge)
        #expect(state.desktopWidget(id: unlisted.id) != nil)
        #expect(try declared(dir).map(\.name) == ["resized", "third"])
    }

    /// A file that doesn't parse is the user mid-edit: nothing is written
    /// over it until it parses again.
    @Test
    func an_unparseable_file_is_never_overwritten() throws {
        let (state, _, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.restoreSelection(projects: [])
        state.createDesktopWidget()
        let broken = "widgets:\n  - size: [unclosed\n"
        try writeLayout(broken, in: dir)

        state.createDesktopWidget()

        #expect(try String(contentsOf: layoutFile(dir), encoding: .utf8) == broken)
        #expect(state.widgetLayoutSuspended)
    }

    // MARK: - Respawn

    /// A restored widget whose session didn't survive (a reboot) respawns
    /// from its recipe — and is drawn only once that has been decided.
    @Test
    func a_widget_whose_session_is_gone_respawns_from_its_recipe() async throws {
        let (writer, storeURL, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        writer.restoreSelection(projects: [])
        let survivor = writer.createDesktopWidget(name: "survivor")
        let lost = writer.createDesktopWidget(name: "lost", command: "htop")
        let survivorSession = try #require(survivor.pane?.sessionName)
        let lostSession = try #require(lost.pane?.sessionName)

        let state = makeState(storeURL: storeURL, dir: dir, relaunching: writer)
        var sessionClient = recordingClient(into: WidgetKills())
        sessionClient.listSessions = { [SessionInfo(name: survivorSession)] }
        state.sessionClient = sessionClient
        let presenter = RecordingPresenter()
        state.attachDesktopWidgetPresenter(presenter)
        let restored = state.restoreDesktopWidgets(savedWidgets(storeURL))
        #expect(presenter.syncs.last?.ids.isEmpty == true)

        await state.materializeRestoredDesktopWidgets(restored)

        #expect(state.desktopWidget(id: survivor.id)?.pane?.sessionName == survivorSession)
        let respawned = try #require(state.desktopWidget(id: lost.id)?.pane)
        #expect(respawned.sessionName != lostSession)
        #expect(respawned.start == .typed("htop"))
        #expect(presenter.syncs.last?.ids == [survivor.id, lost.id])
    }

    @Test
    func entries_match_by_name_then_content_then_position() {
        let current = [
            WidgetDeclaration(name: "a", size: "1x1"),
            WidgetDeclaration(size: "2x2", column: 1, row: 1),
            WidgetDeclaration(size: "2x1"),
        ]
        let entries = [
            WidgetDeclaration(size: "2x2", column: 1, row: 1),
            WidgetDeclaration(name: "a", size: "2x1"),
            WidgetDeclaration(size: "1x1"),
            WidgetDeclaration(name: "new"),
        ]
        let matching = WidgetLayoutMatcher.match(entries: entries, current: current)
        #expect(matching.pairs.map(\.widget) == [1, 0, 2, nil])
        #expect(matching.removed.isEmpty)
    }
}

@MainActor
private final class RecordingPresenter: DesktopWidgetPresenting {
    struct Sync: Equatable {
        let ids: [UUID]
        let editing: UUID?
    }

    var syncs: [Sync] = []
    func sync(_ widgets: [DesktopWidget], editing: UUID?) {
        syncs.append(Sync(ids: widgets.map(\.id), editing: editing))
    }
}

/// Session names killed across the fire-and-forget kill tasks.
private actor WidgetKills {
    private(set) var names: Set<String> = []

    func append(_ name: String) {
        names.insert(name)
    }

    func settle(expecting count: Int) async {
        for _ in 0 ..< 200 where names.count < count {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

extension AppStateDesktopWidgetsTests {
    // MARK: - Review follow-ups (#445)

    /// A foreground seen while the shell sits at its prompt is a prompt hook
    /// (`starship prompt`), and must never become the recipe — it would be
    /// typed into the next fresh shell.
    @Test
    func a_prompt_hook_is_never_captured_as_the_recipe() throws {
        let (state, _, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.restoreSelection(projects: [])
        let widget = state.createDesktopWidget(command: "htop")
        let pane = try #require(widget.pane)
        _ = SurfaceRegistry.shared.ensureView(of: pane)

        pane.receiveSessionMark(MactermProtocol.Mark(kind: .end))
        state.refreshDesktopWidgetRecipes { _ in (LayoutPaneReading(command: "starship prompt --status=0"), true) }
        #expect(widget.command == "htop")

        // The shell starts a command (OSC 133;C); what runs then is it.
        pane.receiveSessionMark(MactermProtocol.Mark(kind: .output))
        state.refreshDesktopWidgetRecipes { _ in (LayoutPaneReading(command: "tail -f dev.log"), true) }
        #expect(widget.command == "tail -f dev.log")
    }

    /// An entry removed by hand while Macterm runs stays out of the file from
    /// then on, and its widget — alive until then — goes at the next launch.
    @Test
    func a_removed_entry_stays_out_of_the_file_and_its_widget_goes_at_launch() throws {
        let (state, storeURL, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        state.restoreSelection(projects: [])
        let keep = state.createDesktopWidget(span: Self.medium, name: "keep")
        let doomed = state.createDesktopWidget(span: Self.medium, name: "doomed")
        try writeLayout("""
        widgets:
          - name: keep
            size: 2x1
        """, in: dir)

        // Any change writes the file, absorbing the edit first.
        state.beginEditingDesktopWidget(id: keep.id)
        state.endEditingDesktopWidget()
        #expect(state.desktopWidget(id: doomed.id) != nil)
        #expect(try declared(dir).map(\.name) == ["keep"])
        state.persistForTermination()
        #expect(try declared(dir).map(\.name) == ["keep"])

        let relaunched = makeState(storeURL: storeURL, dir: dir, relaunching: state)
        relaunched.restoreSelection(projects: [])
        #expect(relaunched.desktopWidgets.map(\.id) == [keep.id])
    }

    /// A relaunch keeps a widget exactly where it settled — beside a system
    /// widget, off the default lattice — when its entry is untouched: the
    /// file's cell is on the default lattice and can't express that, and the
    /// system widget may not be in the window list yet at launch.
    @Test
    func an_untouched_entry_leaves_a_widget_where_it_settled() throws {
        let (writer, storeURL, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        let native = CGRect(x: 600, y: 636, width: 344, height: 164)
        writer.nativeDesktopWidgetFrames = { [native] }
        writer.restoreSelection(projects: [])
        let widget = writer.createDesktopWidget(span: Self.medium)
        writer.settleDesktopWidget(id: widget.id, frame: CGRect(x: 950, y: 640, width: 344, height: 164))
        #expect(widget.topLeft == CGPoint(x: 960, y: 800))

        let state = makeState(storeURL: storeURL, dir: dir, relaunching: writer)
        state.restoreSelection(projects: [])
        #expect(state.desktopWidget(id: widget.id)?.topLeft == CGPoint(x: 960, y: 800))
    }

    /// The launch reconcile writes only its own file: a snapshot save then
    /// would run before any window has registered and record the window list
    /// as absent.
    @Test
    func the_launch_reconcile_does_not_save_the_snapshot() throws {
        let (writer, storeURL, dir) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        writer.restoreSelection(projects: [])
        writer.createDesktopWidget(name: "a")
        let before = try String(contentsOf: storeURL, encoding: .utf8)
        try writeLayout("widgets:\n  - name: a\n    size: 2x2\n", in: dir)

        let state = makeState(storeURL: storeURL, dir: dir, relaunching: writer)
        state.restoreSelection(projects: [])
        #expect(state.desktopWidgets.first?.span == DesktopWidgetSpan.large)
        #expect(try String(contentsOf: storeURL, encoding: .utf8) == before)
    }
}

/// The system's widget families, as spans — what these tests size widgets by.
private extension DesktopWidgetSpan {
    static let small = DesktopWidgetSpan(columns: 1, rows: 1)
    static let medium = DesktopWidgetSpan(columns: 2, rows: 1)
    static let large = DesktopWidgetSpan(columns: 2, rows: 2)
    static let extraLarge = DesktopWidgetSpan(columns: 4, rows: 2)
}
