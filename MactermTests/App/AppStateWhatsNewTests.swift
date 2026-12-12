import Foundation
@testable import Macterm
import Testing

/// The show-once rule of the What's New sheet (issue 0198): the import of
/// v1's files asks for it, a fresh install never does, and Continue marks it
/// done for good.
@MainActor
struct AppStateWhatsNewTests {
    private struct Fixture {
        let state: AppState
        let flag: LockedBox<Bool?>
        let projects: URL
        let tabs: URL
    }

    /// An AppState whose v1 files are in a temp folder of its own, with its
    /// own flag, so no test shares the preference.
    private static func fixture(v1Projects: Bool, v1Tabs: Bool) throws -> Fixture {
        let dir = TestModel.folder("whatsnew")
        let projects = dir.appending(path: "projects.json")
        let tabs = dir.appending(path: "workspaces_v3.json")
        if v1Projects { try Data("[]".utf8).write(to: projects) }
        if v1Tabs { try Data().write(to: tabs) }
        let state = AppState(
            modelConnection: TestModel.connection(),
            v1TabsStore: V1TabsStore(fileURL: tabs),
            guiStateStore: GUIStateStore(fileURL: dir.appending(path: "gui-state.json")),
            v1ProjectsURL: projects,
            projectFiles: ProjectFileStore(directoryURL: dir.appending(path: "projects", directoryHint: .isDirectory)),
            quickTerminal: QuickTerminalSplitState(),
            legacyPanelVisible: { false }
        )
        let flag = LockedBox<Bool?>(nil)
        state.whatsNewPending = .init(read: { flag.value }, write: { value in flag.mutate { $0 = value } })
        return Fixture(state: state, flag: flag, projects: projects, tabs: tabs)
    }

    @Test(arguments: [(true, false), (false, true), (true, true)])
    func an_import_of_v1_files_asks_for_the_sheet(_ files: (Bool, Bool)) throws {
        let fixture = try Self.fixture(v1Projects: files.0, v1Tabs: files.1)
        fixture.state.importV1Files()
        #expect(fixture.flag.value == true)
    }

    @Test
    func a_fresh_install_never_asks_for_the_sheet() throws {
        let fixture = try Self.fixture(v1Projects: false, v1Tabs: false)
        fixture.state.importV1Files()
        #expect(fixture.flag.value == nil)
        let window = WindowState()
        fixture.state.registerWindow(window)
        fixture.state.presentWhatsNewIfPending()
        #expect(window.whatsNew == nil)
    }

    @Test
    func the_sheet_shows_in_one_window_until_continue_and_never_again() throws {
        let fixture = try Self.fixture(v1Projects: true, v1Tabs: false)
        let first = WindowState()
        let second = WindowState()
        fixture.state.registerWindow(first)
        fixture.state.registerWindow(second)
        fixture.state.importV1Files()
        let request = try #require(first.whatsNew)
        #expect(second.whatsNew == nil)

        // A second ask, as at the next launch: still one sheet.
        fixture.state.presentWhatsNewIfPending()
        #expect(first.whatsNew?.id == request.id)
        #expect(second.whatsNew == nil)

        fixture.state.finishWhatsNew(request, endHostSessions: false)
        #expect(first.whatsNew == nil)
        #expect(fixture.flag.value == false)

        // A later launch, and a second import (a model that was reset).
        fixture.state.presentWhatsNewIfPending()
        fixture.state.noteV1Import(foundV1Files: true)
        #expect(first.whatsNew == nil)
        #expect(second.whatsNew == nil)
        #expect(fixture.flag.value == false)
    }

    @Test
    func a_quit_before_continue_shows_the_sheet_at_the_next_launch() throws {
        let fixture = try Self.fixture(v1Projects: true, v1Tabs: false)
        fixture.flag.mutate { $0 = true }
        let window = WindowState()
        fixture.state.registerWindow(window)
        fixture.state.presentWhatsNewIfPending()
        #expect(window.whatsNew != nil)
    }

    /// v1 files with a remote project, a tab of a project that v1 removed,
    /// and a local pane.
    private static func writeV1Files(_ fixture: Fixture) throws {
        let project = UUID()
        let rows = #"[{"id":"\#(project)","name":"api","path":"box:~/api","createdAt":0,"sortOrder":0}]"#
        try Data(rows.utf8).write(to: fixture.projects)
        func tab(_ path: String, _ name: String) -> TabSnapshot {
            TabSnapshot(
                id: UUID(), customTitle: nil, focusedPaneID: nil,
                splitRoot: .pane(PaneSnapshot(id: UUID(), projectPath: path, sessionID: UUID(), sessionName: name))
            )
        }
        let file = V1TabsFile(
            version: 7,
            workspaces: [
                V1ProjectTabs(projectID: project, activeTabID: nil, tabs: [tab("box:~/api", "macterm-api-1")]),
                V1ProjectTabs(projectID: UUID(), activeTabID: nil, tabs: [tab("gone:~/x", "macterm-gone-1")]),
            ]
        )
        try JSONEncoder().encode(file).write(to: fixture.tabs)
    }

    @Test
    func the_box_names_only_the_hosts_of_the_panes_that_the_import_takes() throws {
        let fixture = try Self.fixture(v1Projects: false, v1Tabs: false)
        try Self.writeV1Files(fixture)
        fixture.flag.mutate { $0 = true }
        let window = WindowState()
        fixture.state.registerWindow(window)
        fixture.state.presentWhatsNewIfPending()
        #expect(window.whatsNew?.hostSessions == [.init(destination: "box", names: ["macterm-api-1"])])
    }

    @Test
    func continue_ends_the_host_sessions_once_and_only_when_the_box_is_on() async throws {
        let ran = LockedBox<[String]>([])
        for box in [false, true] {
            let fixture = try Self.fixture(v1Projects: true, v1Tabs: false)
            fixture.state.endV1HostSessions = { destination, _ in
                ran.mutate { $0.append("\(box) \(destination)") }
                return 0
            }
            let window = WindowState()
            fixture.state.registerWindow(window)
            let request = WhatsNewRequest(hostSessions: [.init(destination: "box", names: ["macterm-a-1"])])
            window.whatsNew = request
            fixture.state.finishWhatsNew(request, endHostSessions: box)
            // A second Continue of the same sheet does nothing.
            fixture.state.finishWhatsNew(request, endHostSessions: box)
        }
        let deadline = Date().addingTimeInterval(5)
        while ran.value.isEmpty, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(ran.value == ["true box"])
    }
}
