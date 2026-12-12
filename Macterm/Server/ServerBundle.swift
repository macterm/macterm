import CryptoKit
import Darwin
import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "ServerBundle")

/// The local server's own small bundle outside the app (research 0584,
/// option A). The app starts the server from it, and the server starts
/// each session from its own file (`selfExe`), so every session process runs
/// from a file that an app update does not delete.
///
/// macOS gives a session's programs the app's privacy grants (Documents,
/// Desktop, Downloads, Full Disk Access) through the session process's file.
/// tccd reads the identifier from the `Info.plist` next to the file, then
/// checks the signature in the Mach-O (measured on macOS 27.3). Sparkle
/// deletes the old app bundle, so a session that runs from the bundle's
/// file loses the grants. A session that runs from this bundle keeps them.
///
/// ```
/// <Application Support>/server/<flavor>/<key>-<digest>/Server/
///     Contents/Info.plist      CFBundleIdentifier = the app's id, CFBundleExecutable = server
///     Contents/MacOS/server    a copy of the app's signed server
/// ```
///
/// - `<flavor>` is the runtime folder's name (`LocalServer.folderName`), so
///   the Debug app and the Release app have their own bundles.
/// - `<key>` is the server's build key (`ServerBuilds.bundledKey`).
///   `<digest>` is the start of the SHA-256 of the file. A Debug build that is
///   built again, or signed with another identity, has the same key and
///   another file. The app never writes over a file that a session can run
///   from, so another file gets its own folder.
/// - The copy has the bytes and the mode of the file, and no quarantine
///   attribute: an app from a download has it on its files, and macOS
///   would check the copy alone at its first start. The app already runs,
///   so its server passed that check.
/// - The signature is in the Mach-O, so the copy needs no new signature.
struct ServerBundle: Equatable {
    /// The folder of one flavor's bundles: `<Application Support>/server/<flavor>`.
    let root: URL
    /// The bundle's folder in `root`: `<key>-<digest>`.
    let folder: String

    /// The name of the server's file in the bundle (`CFBundleExecutable`).
    static let executableName = "server"
    /// The name of the bundle folder in a key's folder.
    static let bundleName = "Server"
    /// A folder that was made or used less than this time ago is kept:
    /// another app can start its server from it now.
    static let freshInterval: TimeInterval = 60

    /// The server's file in the bundle.
    var executable: URL {
        Self.executable(in: root.appending(path: folder, directoryHint: .isDirectory))
    }

    static func executable(in folder: URL) -> URL {
        folder.appending(path: "\(bundleName)/Contents/MacOS/\(executableName)", directoryHint: .notDirectory)
    }

    static func infoPlist(in folder: URL) -> URL {
        folder.appending(path: "\(bundleName)/Contents/Info.plist", directoryHint: .notDirectory)
    }

    /// The folder of `flavor`'s bundles in `appSupport`.
    static func root(appSupport: URL, flavor: String) -> URL {
        appSupport.appending(path: "server/\(flavor)", directoryHint: .isDirectory)
    }

    /// The keys of the bundle's `Info.plist`. tccd takes the identifier from
    /// it. With no `Info.plist`, tccd treats the file as a path with no grant
    /// (measured). `MactermSource` is the app's server file that the bundle
    /// is a copy of (`source(ofServer:)`).
    static func info(bundleID: String, source: String) -> [String: String] {
        ["CFBundleIdentifier": bundleID, "CFBundleExecutable": executableName, sourceKey: source]
    }

    static let sourceKey = "MactermSource"

    /// `<key>-<digest>`.
    static func folderName(key: String, digest: String) -> String {
        "\(key)-\(digest)"
    }

    /// The build key in a folder's name, or nil for a name that is not
    /// `<key>-<digest>`.
    static func key(ofFolder name: String) -> String? {
        guard let dash = name.lastIndex(of: "-"), dash != name.startIndex,
              name.index(after: dash) != name.endIndex
        else { return nil }
        return String(name[..<dash])
    }

    /// The first 12 hex digits of the SHA-256 of `file`.
    static func digest(of file: URL) throws -> String {
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        return SHA256.hash(data: data).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// The path with no symbolic link in it (`realpath`), or the path as it
    /// is when it does not exist. `proc_pidpath` gives such a path.
    static func canonical(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// The app's server file that the bundle of the server file `path` was
    /// copied from, or nil when `path` is not in a bundle.
    static func source(ofServer path: String) -> String? {
        let contents = URL(fileURLWithPath: path).deletingLastPathComponent().deletingLastPathComponent()
        guard let data = try? Data(contentsOf: contents.appending(path: "Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return info[sourceKey] as? String
    }

    /// True when the folder has the server and its `Info.plist`.
    var isComplete: Bool {
        let folder = root.appending(path: folder, directoryHint: .isDirectory)
        return FileManager.default.isExecutableFile(atPath: Self.executable(in: folder).path)
            && FileManager.default.fileExists(atPath: Self.infoPlist(in: folder).path)
    }

    /// Sets the folder's modification time to now, so that a prune of
    /// another app keeps it for `freshInterval` (`prune`).
    func markUsed() {
        utimes(root.appending(path: folder, directoryHint: .isDirectory).path, nil)
    }

    /// The bundle of `source`, made when it is not there. A bundle that is
    /// there is complete: the bundle is made in a temporary folder and then
    /// renamed into place in one step. The digest in the name is the digest
    /// of the copy, so the name always tells the bytes. Throws when the
    /// bundle cannot be made: the app then starts the server from its own
    /// file, as before.
    static func install(source: URL, key: String, bundleID: String, root: URL) throws -> ServerBundle {
        let source = URL(fileURLWithPath: canonical(source.path))
        if let bundle = try? ServerBundle(root: root, folder: folderName(key: key, digest: digest(of: source))),
           bundle.isComplete
        {
            bundle.markUsed()
            return bundle
        }
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let staging = root.appending(path: ".install-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? files.removeItem(at: staging) }
        try files.createDirectory(at: executable(in: staging).deletingLastPathComponent(), withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(
            fromPropertyList: info(bundleID: bundleID, source: source.path), format: .xml, options: 0
        )
        try plist.write(to: infoPlist(in: staging))
        guard copyfile(source.path, executable(in: staging).path, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_STAT)) == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: source.path])
        }
        // `copyfile` puts a new quarantine mark on the copy of a file that
        // has one (measured), also with no `COPYFILE_XATTR`.
        removexattr(executable(in: staging).path, "com.apple.quarantine", 0)
        let bundle = try ServerBundle(root: root, folder: folderName(key: key, digest: digest(of: executable(in: staging))))
        // Another app of the flavor can make the same folder at the same
        // moment. Its folder is complete too, so the app uses it.
        if rename(staging.path, root.appending(path: bundle.folder).path) != 0, !bundle.isComplete {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: bundle.folder])
        }
        logger.info("installed the server bundle \(bundle.folder, privacy: .public)")
        return bundle
    }

    // MARK: - Removal

    /// The file of each process that the kernel shows, or nil when the
    /// kernel gives no list. A process of this user from a bundle is in it,
    /// also a process that is stopped or that the server does not list.
    static func runningFiles() -> [String]? {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let listed = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard listed > 0 else { return nil }
        return pids.prefix(Int(listed)).compactMap { ProcessInspector.executablePath(pid: $0) }
    }

    /// The folders in `folders` that no process runs from. `running` is the
    /// file of each process (`runningFiles`). The folder of this app, and a
    /// name that is not `<key>-<digest>`, are always kept.
    func removable(folders: [String], running: [String]) -> [String] {
        let rootPath = Self.canonical(root.path)
        let files = running.map(Self.canonical)
        return folders.filter { name in
            guard name != folder, Self.key(ofFolder: name) != nil else { return false }
            let inside = "\(rootPath)/\(name)/"
            return !files.contains { $0.hasPrefix(inside) }
        }
    }

    /// Removes the folders that `removable` gives, and an `.install-` folder
    /// that an app left when it stopped during an install. A folder that was
    /// made or used less than `freshInterval` ago is kept: another app can
    /// start its server from it now.
    func prune(running: [String], now: Date = Date()) {
        let files = FileManager.default
        guard let names = try? files.contentsOfDirectory(atPath: root.path) else { return }
        func isFresh(_ name: String) -> Bool {
            let attributes = try? files.attributesOfItem(atPath: root.appending(path: name).path)
            guard let modified = attributes?[.modificationDate] as? Date else { return true }
            return now.timeIntervalSince(modified) < Self.freshInterval
        }
        let leftovers = names.filter { $0.hasPrefix(".install-") }
        for name in removable(folders: names.filter { !$0.hasPrefix(".") }, running: running) + leftovers
            where !isFresh(name)
        {
            do {
                try files.removeItem(at: root.appending(path: name, directoryHint: .isDirectory))
                logger.info("removed the server bundle \(name, privacy: .public)")
            } catch {
                let reason = EnglishErrorText.describe(error)
                logger.warning("cannot remove the server bundle \(name, privacy: .public): \(reason, privacy: .public)")
            }
        }
    }
}
