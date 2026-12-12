import Darwin
import Foundation
@testable import Macterm
import Testing

/// The local server's own bundle outside the app (research 0584, option A):
/// its shape, the install, and which bundles go.
struct ServerBundleTests {
    private static func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "server-bundle-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// A stand-in for the app's server: an executable file with a quarantine mark.
    private static func source(in folder: URL, bytes: String = "server build one") throws -> URL {
        let file = folder.appending(path: "app/Contents/Resources/bin/macterm")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(bytes.utf8).write(to: file)
        chmod(file.path, 0o755)
        let mark = "0081;00000000;Safari;"
        _ = setxattr(file.path, "com.apple.quarantine", mark, mark.utf8.count, 0, 0)
        return file
    }

    @Test
    func a_folder_name_is_the_key_and_the_digest_of_the_file() {
        #expect(ServerBundle.folderName(key: "88f2ba9b", digest: "0a1b2c3d4e5f") == "88f2ba9b-0a1b2c3d4e5f")
        #expect(ServerBundle.key(ofFolder: "88f2ba9b-0a1b2c3d4e5f") == "88f2ba9b")
        #expect(ServerBundle.key(ofFolder: "88f2ba9b") == nil)
        #expect(ServerBundle.key(ofFolder: "-0a1b") == nil)
        #expect(ServerBundle.key(ofFolder: "88f2ba9b-") == nil)
    }

    @Test
    func the_info_plist_has_the_apps_identifier_the_servers_file_and_its_source() {
        #expect(ServerBundle.info(bundleID: "com.thdxg.macterm", source: "/A.app/bin/macterm") == [
            "CFBundleIdentifier": "com.thdxg.macterm",
            "CFBundleExecutable": "server",
            "MactermSource": "/A.app/bin/macterm",
        ])
    }

    @Test
    func each_flavor_has_its_own_folder_in_application_support() {
        let support = URL(fileURLWithPath: "/Users/me/Library/Application Support/Macterm")
        #expect(ServerBundle.root(appSupport: support, flavor: "macterm").path == support.path + "/server/macterm")
        #expect(ServerBundle.root(appSupport: support, flavor: "macterm-debug").path == support.path + "/server/macterm-debug")
    }

    @Test
    func the_install_makes_a_bundle_with_a_copy_of_the_file_and_no_quarantine() throws {
        let folder = try Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try Self.source(in: folder)
        let root = folder.appending(path: "support/server/macterm")

        let bundle = try ServerBundle.install(source: source, key: "abc", bundleID: "com.thdxg.macterm", root: root)
        #expect(try bundle.folder == "abc-\(ServerBundle.digest(of: source))")
        #expect(bundle.executable.path == root.path + "/\(bundle.folder)/Server/Contents/MacOS/server")
        #expect(FileManager.default.contentsEqual(atPath: bundle.executable.path, andPath: source.path), "a byte copy")
        #expect(FileManager.default.isExecutableFile(atPath: bundle.executable.path))
        #expect(getxattr(bundle.executable.path, "com.apple.quarantine", nil, 0, 0, 0) < 0, "no quarantine mark")
        #expect(!bundle.executable.path.contains("/app/"), "not in the app bundle")

        let plist = try Data(contentsOf: ServerBundle.infoPlist(in: root.appending(path: bundle.folder)))
        let info = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: String]
        #expect(info == ServerBundle.info(bundleID: "com.thdxg.macterm", source: ServerBundle.canonical(source.path)))
        #expect(ServerBundle.source(ofServer: bundle.executable.path) == ServerBundle.canonical(source.path))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(leftovers == [bundle.folder], "no staging folder stays")
    }

    @Test
    func an_installed_bundle_is_used_again_and_never_written_over() throws {
        let folder = try Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try Self.source(in: folder)
        let root = folder.appending(path: "server/macterm")

        let first = try ServerBundle.install(source: source, key: "abc", bundleID: "com.thdxg.macterm", root: root)
        let inode = try FileManager.default.attributesOfItem(atPath: first.executable.path)[.systemFileNumber] as? Int
        let again = try ServerBundle.install(source: source, key: "abc", bundleID: "com.thdxg.macterm", root: root)
        #expect(again == first)
        #expect(try FileManager.default.attributesOfItem(atPath: again.executable.path)[.systemFileNumber] as? Int == inode)

        // The same key with another file (a Debug build that was built
        // again): its own folder, and the first one stays.
        try Data("server build two".utf8).write(to: source)
        let rebuilt = try ServerBundle.install(source: source, key: "abc", bundleID: "com.thdxg.macterm", root: root)
        #expect(rebuilt.folder != first.folder)
        #expect(ServerBundle.key(ofFolder: rebuilt.folder) == "abc")
        #expect(FileManager.default.isExecutableFile(atPath: first.executable.path))
    }

    // MARK: - Removal

    private let bundle = ServerBundle(root: URL(fileURLWithPath: "/support/server/macterm"), folder: "new-111111111111")

    private func path(_ folder: String) -> String {
        "/support/server/macterm/\(folder)/Server/Contents/MacOS/server"
    }

    @Test
    func a_folder_that_no_process_runs_from_is_removable() {
        let folders = ["new-111111111111", "old-222222222222", "new-444444444444", "older-333333333333"]
        let running = [path("old-222222222222"), "/bin/zsh", "/Applications/Macterm.app/Contents/MacOS/Macterm"]
        #expect(bundle.removable(folders: folders, running: running) == ["new-444444444444", "older-333333333333"])
    }

    @Test
    func the_folder_of_this_app_and_a_name_that_is_not_a_bundle_are_kept() {
        #expect(bundle.removable(folders: ["new-111111111111", "notes", ".DS_Store"], running: []).isEmpty)
    }

    @Test
    func a_process_path_through_a_symbolic_link_keeps_its_folder() throws {
        // `FileManager.temporaryDirectory` is under /var, a link to /private/var.
        let root = try Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let live = ServerBundle(root: root, folder: "new-111111111111")
        for name in ["new-111111111111", "old-222222222222", "older-333333333333"] {
            try FileManager.default.createDirectory(
                at: ServerBundle.executable(in: root.appending(path: name)).deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data().write(to: ServerBundle.executable(in: root.appending(path: name)))
        }
        let viaLink = ServerBundle.executable(in: root.appending(path: "old-222222222222")).path
        let real = ServerBundle.canonical(viaLink)
        #expect(live.removable(folders: ["old-222222222222", "older-333333333333"], running: [viaLink]) == ["older-333333333333"])
        #expect(live.removable(folders: ["old-222222222222", "older-333333333333"], running: [real]) == ["older-333333333333"])
    }

    @Test
    func prune_removes_an_old_unused_folder_and_keeps_a_fresh_or_running_one() throws {
        let root = try Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let live = ServerBundle(root: root, folder: "new-111111111111")
        for name in ["new-111111111111", "old-222222222222", "fresh-333333333333", "busy-555555555555", ".install-ABC"] {
            try FileManager.default.createDirectory(at: root.appending(path: name), withIntermediateDirectories: true)
        }
        let old = Date(timeIntervalSinceNow: -3600)
        for name in ["new-111111111111", "old-222222222222", "busy-555555555555", ".install-ABC"] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: root.appending(path: name).path)
        }

        // A running file exists, so `realpath` resolves /var to /private/var.
        let busy = ServerBundle.executable(in: root.appending(path: "busy-555555555555"))
        try FileManager.default.createDirectory(at: busy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: busy)
        try FileManager.default.setAttributes(
            [.modificationDate: old], ofItemAtPath: root.appending(path: "busy-555555555555").path
        )
        live.prune(running: [busy.path])
        let left = try Set(FileManager.default.contentsOfDirectory(atPath: root.path))
        #expect(left == ["new-111111111111", "fresh-333333333333", "busy-555555555555"])
    }

    @Test
    func a_used_bundle_is_fresh_again() throws {
        let folder = try Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appending(path: "server/macterm")
        let made = try ServerBundle.install(source: Self.source(in: folder), key: "abc", bundleID: "com.thdxg.macterm", root: root)
        let path = root.appending(path: made.folder).path
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: path)
        made.markUsed()
        let modified = try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date
        #expect(try #require(modified).timeIntervalSinceNow > -ServerBundle.freshInterval)
    }

    @Test
    func the_running_files_include_this_process() throws {
        let files = try #require(ServerBundle.runningFiles())
        let own = try #require(ProcessInspector.executablePath(pid: getpid()))
        #expect(files.contains(own))
    }

    // MARK: - The server of a bundle

    private static let appFile = "/Applications/Macterm.app/Contents/Resources/bin/macterm"

    private static func hello(key: String) -> MactermProtocol.Hello {
        .init(level: MactermProtocol.level, minLevel: 1, build: "1.0.1", role: .server, epoch: 1, caps: [], buildKey: key)
    }

    private static func server(root: URL, appFile: String = appFile) -> LocalServer {
        let bundle = ServerBundle(root: root, folder: "new-111111111111")
        return LocalServer(
            executable: bundle.executable,
            directory: URL(fileURLWithPath: "/tmp/run"),
            buildTag: "new",
            bundle: bundle,
            appExecutable: URL(fileURLWithPath: appFile)
        )
    }

    @Test
    func a_server_of_the_same_build_moves_from_the_apps_file_to_the_bundle() {
        let server = Self.server(root: URL(fileURLWithPath: "/support/server/macterm"))
        #expect(server.shouldReplace(Self.hello(key: "new"), executable: .path(Self.appFile)))
        #expect(!server.shouldReplace(Self.hello(key: "new"), executable: .path(server.executable.path)))
        #expect(server.shouldReplace(Self.hello(key: "old"), executable: .path(Self.appFile)))

        var noBundle = server
        noBundle.bundle = nil
        noBundle.executable = URL(fileURLWithPath: Self.appFile)
        #expect(!noBundle.shouldReplace(Self.hello(key: "new"), executable: .path(Self.appFile)))
    }

    @Test
    func a_bundle_of_this_app_or_of_a_removed_app_is_this_apps_own_and_one_of_a_running_app_is_not() throws {
        let folder = try Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appending(path: "server/macterm")
        let thisApp = try Self.source(in: folder.appending(path: "this"))
        let otherApp = try Self.source(in: folder.appending(path: "other"), bytes: "another build")
        let removedApp = try Self.source(in: folder.appending(path: "removed"), bytes: "a removed build")
        let ofThis = try ServerBundle.install(source: thisApp, key: "old", bundleID: "com.thdxg.macterm", root: root)
        let ofOther = try ServerBundle.install(source: otherApp, key: "other", bundleID: "com.thdxg.macterm", root: root)
        let ofRemoved = try ServerBundle.install(source: removedApp, key: "gone", bundleID: "com.thdxg.macterm", root: root)
        try FileManager.default.removeItem(at: removedApp)

        let server = Self.server(root: root, appFile: thisApp.path)
        #expect(server.shouldReplace(Self.hello(key: "old"), executable: .path(ofThis.executable.path)))
        #expect(server.shouldReplace(Self.hello(key: "gone"), executable: .path(ofRemoved.executable.path)))
        #expect(
            !server.shouldReplace(Self.hello(key: "other"), executable: .path(ofOther.executable.path)),
            "another app that runs keeps its server"
        )
        #expect(
            !server.shouldReplace(
                Self.hello(key: "old"),
                executable: .path("/support/server/macterm-debug/old-2/Server/Contents/MacOS/server")
            ),
            "the Debug app's bundle is not this app's"
        )
    }
}
