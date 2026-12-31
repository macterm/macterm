import Foundation
@testable import Macterm
import Testing

@MainActor
struct FileStorageTests {
    /// The tests run in the Debug app. They must not touch the data of the
    /// real one, and two runs at the same time must not share a folder.
    @Test
    func a_test_run_has_a_data_folder_of_its_own() throws {
        let folder = FileStorage.appSupportDirectory()
        #expect(folder.lastPathComponent == "macterm-tests-\(Preferences.testRunSlot)")
        #expect(folder.deletingLastPathComponent().path == TestRunFolder.systemTemporaryDirectory.path)
        #expect(FileManager.default.fileExists(atPath: folder.path))

        #expect(FileStorage.fileURL(filename: "gui-state.json").path == folder.path + "/gui-state.json")
        #expect(MactermConfig.shared.overridesPath.hasPrefix(folder.path + "/"))
        #expect(MactermConfig.shared.themeSideURL.path.hasPrefix(folder.path + "/"))
        #expect(ProjectMemoryStore.defaultDirectory.path.hasPrefix(folder.path + "/"))
        let server = try #require(LocalServer.bundled, "bin/macterm missing from the built bundle. Run `mise run setup`.")
        #expect(server.executable.path.hasPrefix(folder.path + "/"))
        // The folder is short enough for an ssh control socket.
        let control = SSHControlPath.own(forConfig: "", in: SSHConnections.Configuration.live.controlDirectory)
        #expect(control.hasPrefix(folder.path + "/"))
        #expect(SSHControlPath.fitsSocket(control))
    }
}
