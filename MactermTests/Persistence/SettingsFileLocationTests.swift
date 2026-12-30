import Foundation
@testable import Macterm
import Testing

struct SettingsFileLocationTests {
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("macterm-tests-settings-\(UUID().uuidString)", isDirectory: true)
    private let data = URL(fileURLWithPath: "/data", isDirectory: true)

    private func location(
        isDebug: Bool = false, isTestRun: Bool = false, isScripted: Bool = false, home: String = "/Users/a"
    ) -> SettingsFileLocation {
        SettingsFileLocation(
            isDebug: isDebug, isTestRun: isTestRun, isScripted: isScripted, home: home, userHome: "/Users/a", dataDirectory: data
        )
    }

    // MARK: - The path

    @Test
    func the_release_app_has_the_file_of_the_user() {
        let location = location()
        #expect(location.file.path == "/Users/a/.config/macterm/settings.yaml")
        #expect(location.lastGood.path == "/data/settings.last-good.yaml")
        #expect(location.source == nil)
    }

    @Test
    func the_debug_app_has_its_own_file() {
        let location = location(isDebug: true)
        #expect(location.file.path == "/Users/a/.config/macterm/settings.debug.yaml")
        #expect(location.source?.path == "/Users/a/.config/macterm/settings.yaml")
    }

    @Test
    func a_run_of_a_test_or_a_script_never_has_the_folder_of_the_user() {
        #expect(location(isTestRun: true).file.path == "/data/settings.yaml")
        #expect(location(isTestRun: true, home: "/tmp/home").file.path == "/data/settings.yaml")
        #expect(location(isScripted: true).file.path == "/data/settings.yaml")
        #expect(location(isScripted: true, home: "/Users/a/").file.path == "/data/settings.yaml")
        #expect(location(isScripted: true, home: "/tmp/home").file.path == "/tmp/home/.config/macterm/settings.yaml")
        #expect(location(isDebug: true, isScripted: true).source?.path == "/data/settings.yaml")
    }

    @Test
    func this_test_run_has_its_own_folder() {
        let current = SettingsFileLocation.current
        #expect(current.file.deletingLastPathComponent().standardizedFileURL == FileStorage.appSupportDirectory().standardizedFileURL)
    }

    // MARK: - The copy for the Debug app

    @Test
    func copies_the_source_one_time() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("settings.yaml")
        let file = folder.appendingPathComponent("settings.debug.yaml")
        let location = SettingsFileLocation(file: file, lastGood: folder.appendingPathComponent("good"), source: source)
        try location.copySource()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try Data("one".utf8).write(to: source)
        try location.copySource()
        try Data("two".utf8).write(to: source)
        try location.copySource()
        #expect(try String(contentsOf: file, encoding: .utf8) == "one")
    }

    // MARK: - Symlinks

    @Test
    func follows_each_link_also_to_a_file_that_is_not_there() throws {
        let manager = FileManager.default
        try manager.createDirectory(at: folder.appendingPathComponent("dotfiles/macterm"), withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        // config/ -> dotfiles/macterm, settings.yaml -> ../shared.yaml
        try manager.createSymbolicLink(atPath: folder.path + "/config", withDestinationPath: "dotfiles/macterm")
        try manager.createSymbolicLink(atPath: folder.path + "/dotfiles/macterm/settings.yaml", withDestinationPath: "../shared.yaml")
        let path = ResolvedPath(folder.appendingPathComponent("config/settings.yaml"))
        // The temporary folder is under a symlink itself (/var).
        let real = "/private" + folder.path
        #expect(path.target.path == real + "/dotfiles/shared.yaml")
        #expect(path.isLink)
        #expect(path.folders.map(\.path).suffix(3) == [real, real + "/dotfiles/macterm", real + "/dotfiles"])
        #expect(!ResolvedPath(folder.appendingPathComponent("config/other.yaml")).isLink)
    }

    @Test
    func a_loop_of_links_ends() throws {
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        try manager.createSymbolicLink(atPath: folder.path + "/a", withDestinationPath: "b")
        try manager.createSymbolicLink(atPath: folder.path + "/b", withDestinationPath: "a")
        #expect(ResolvedPath(folder.appendingPathComponent("a")).isLink)
    }
}
