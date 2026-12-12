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
    func the_info_plist_has_the_apps_identifier_and_the_servers_file() {
        #expect(ServerBundle.info(bundleID: "com.thdxg.macterm") == [
            "CFBundleIdentifier": "com.thdxg.macterm",
            "CFBundleExecutable": "server",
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
        #expect(info == ServerBundle.info(bundleID: "com.thdxg.macterm"))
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
    func a_folder_of_a_key_that_nothing_reports_goes() {
        let folders = ["new-111111111111", "old-222222222222", "older-333333333333"]
        let runners = [
            ServerBundle.Runner(key: "new", path: path("new-111111111111")),
            ServerBundle.Runner(key: "old", path: path("old-222222222222")),
        ]
        #expect(bundle.removable(folders: folders, runners: runners) == ["older-333333333333"])
    }

    @Test
    func the_folder_of_this_app_and_a_name_that_is_not_a_bundle_stay() {
        #expect(bundle.removable(folders: ["new-111111111111", "notes", ".DS_Store"], runners: []).isEmpty)
    }

    @Test
    func nothing_goes_while_a_session_has_no_key() {
        let runners = [ServerBundle.Runner(key: nil, path: "/Applications/Macterm.app/Contents/Resources/bin/macterm")]
        #expect(bundle.removable(folders: ["old-222222222222"], runners: runners).isEmpty)
    }

    @Test
    func a_folder_of_a_key_in_use_goes_only_when_no_runner_of_that_key_runs_from_it() {
        let folders = ["new-111111111111", "new-444444444444", "old-222222222222"]
        // A session of the key `new` runs from the other build's folder.
        var runners = [ServerBundle.Runner(key: "new", path: path("new-444444444444"))]
        #expect(bundle.removable(folders: folders, runners: runners) == ["old-222222222222"])

        // The session runs from this app's folder: the other build's goes.
        runners = [ServerBundle.Runner(key: "new", path: path("new-111111111111"))]
        #expect(bundle.removable(folders: folders, runners: runners) == ["new-444444444444", "old-222222222222"])

        // The kernel gives no file for a session of the key: its folders stay.
        runners = [ServerBundle.Runner(key: "old", path: nil)]
        #expect(bundle.removable(folders: folders, runners: runners) == ["new-444444444444"])
    }

    @Test
    func prune_removes_an_old_unused_folder_and_keeps_a_fresh_one() throws {
        let root = try Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let live = ServerBundle(root: root, folder: "new-111111111111")
        for name in ["new-111111111111", "old-222222222222", "fresh-333333333333", ".install-ABC"] {
            try FileManager.default.createDirectory(at: root.appending(path: name), withIntermediateDirectories: true)
        }
        let old = Date(timeIntervalSinceNow: -3600)
        for name in ["new-111111111111", "old-222222222222", ".install-ABC"] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: root.appending(path: name).path)
        }

        live.prune(runners: [])
        let left = try Set(FileManager.default.contentsOfDirectory(atPath: root.path))
        #expect(left == ["new-111111111111", "fresh-333333333333"])
    }

    // MARK: - The server of a bundle

    @Test
    func a_server_in_any_bundle_of_the_flavor_is_this_apps_own() {
        let root = URL(fileURLWithPath: "/support/server/macterm")
        let server = LocalServer(
            executable: ServerBundle(root: root, folder: "new-111111111111").executable,
            directory: URL(fileURLWithPath: "/tmp/run"),
            buildTag: "new",
            bundle: ServerBundle(root: root, folder: "new-111111111111"),
            appExecutable: URL(fileURLWithPath: "/Applications/Macterm.app/Contents/Resources/bin/macterm")
        )
        let old = MactermProtocol.Hello(
            level: MactermProtocol.level, minLevel: 1, build: "1.0.1", role: .server, epoch: 1, caps: [], buildKey: "old"
        )
        #expect(server.shouldReplace(old, executable: .path(path("old-222222222222"))))
        #expect(
            server.shouldReplace(old, executable: .path("/Applications/Macterm.app/Contents/Resources/bin/macterm")),
            "a server from before the bundle"
        )
        #expect(
            !server.shouldReplace(old, executable: .path("/support/server/macterm-debug/old-2/Server/Contents/MacOS/server")),
            "the Debug app's bundle is not this app's"
        )
        #expect(!server.shouldReplace(old, executable: .path("/support/server/macterm-other")))
    }
}
