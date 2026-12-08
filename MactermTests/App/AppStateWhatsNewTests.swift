import Foundation
@testable import Macterm
import Testing

/// The show-once rule of the What's New sheet (issue 0198): the import of
/// v1's files asks for it, a fresh install never does, and Continue clears it.
@MainActor
struct AppStateWhatsNewTests {
    /// An AppState whose v1 files are in a temp folder of its own, with its
    /// own flag, so no test shares the preference.
    private static func appState(v1Projects: Bool, v1Tabs: Bool) throws -> (AppState, LockedBox<Bool?>) {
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
        state.whatsNewPending = .init(read: { flag.value ?? false }, write: { value in flag.mutate { $0 = value } })
        return (state, flag)
    }

    @Test(arguments: [(true, false), (false, true), (true, true)])
    func an_import_of_v1_files_asks_for_the_sheet(_ files: (Bool, Bool)) throws {
        let (state, flag) = try Self.appState(v1Projects: files.0, v1Tabs: files.1)
        state.importV1Files()
        #expect(flag.value == true)
    }

    @Test
    func a_fresh_install_never_asks_for_the_sheet() throws {
        let (state, flag) = try Self.appState(v1Projects: false, v1Tabs: false)
        state.importV1Files()
        #expect(flag.value == nil)
    }

    @Test
    func continue_clears_the_sheet_and_ends_the_host_sessions_only_when_the_box_is_on() async throws {
        let (state, flag) = try Self.appState(v1Projects: true, v1Tabs: false)
        state.importV1Files()
        let ran = LockedBox<[String]>([])
        state.endV1HostSessions = { destination, _ in
            ran.mutate { $0.append(destination) }
            return 0
        }
        let request = WhatsNewRequest(hostSessions: [.init(destination: "box", names: ["macterm-a-1"])])

        state.finishWhatsNew(request, endHostSessions: false)
        #expect(flag.value == false)
        state.finishWhatsNew(request, endHostSessions: true)
        let deadline = Date().addingTimeInterval(5)
        while ran.value.isEmpty, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(ran.value == ["box"])
    }
}
