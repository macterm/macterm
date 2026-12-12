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
    /// A folder younger than this stays: another app can have made it a
    /// moment ago, and its server has not started yet.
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

    /// The two keys of the bundle's `Info.plist`. tccd takes the identifier
    /// from it. With no `Info.plist`, tccd treats the file as a path with no
    /// grant (measured).
    static func info(bundleID: String) -> [String: String] {
        ["CFBundleIdentifier": bundleID, "CFBundleExecutable": executableName]
    }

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

    /// The bundle of `source`, made when it is not there. A bundle that is
    /// there is complete: the bundle is made in a temporary folder and then
    /// renamed into place in one step. Throws when it cannot be made: the
    /// app then starts the server from its own bundle, as before.
    static func install(source: URL, key: String, bundleID: String, root: URL) throws -> ServerBundle {
        let source = source.resolvingSymlinksInPath()
        let bundle = try ServerBundle(root: root, folder: folderName(key: key, digest: digest(of: source)))
        let target = root.appending(path: bundle.folder, directoryHint: .isDirectory)
        let files = FileManager.default
        if files.isExecutableFile(atPath: bundle.executable.path), files.fileExists(atPath: infoPlist(in: target).path) {
            return bundle
        }
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let staging = root.appending(path: ".install-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? files.removeItem(at: staging) }
        try files.createDirectory(at: executable(in: staging).deletingLastPathComponent(), withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(fromPropertyList: info(bundleID: bundleID), format: .xml, options: 0)
        try plist.write(to: infoPlist(in: staging))
        guard copyfile(source.path, executable(in: staging).path, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_STAT)) == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: source.path])
        }
        // `copyfile` puts a new quarantine mark on the copy of a file that
        // has one (measured), also with no `COPYFILE_XATTR`.
        removexattr(executable(in: staging).path, "com.apple.quarantine", 0)
        // Another app of the flavor can make the same folder at the same
        // moment. Its folder is complete too, so this one goes.
        if rename(staging.path, target.path) != 0, !files.isExecutableFile(atPath: bundle.executable.path) {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: target.path])
        }
        logger.info("installed the server bundle \(bundle.folder, privacy: .public)")
        return bundle
    }

    // MARK: - Removal

    /// A process that runs from a bundle: a session or the server, with the
    /// build key that it reports and the path of its file.
    struct Runner: Equatable {
        var key: String?
        /// The file of the process, nil when the kernel gives none.
        var path: String?
    }

    /// The folders in `folders` that no process can run from. A folder
    /// goes when no runner reports its key. A folder of a key that a runner
    /// reports goes only when the file of each runner of that key is known
    /// and is not in that folder.
    ///
    /// It fails closed: nothing goes while a runner has no key, the folder
    /// of this app stays, and a name that is not `<key>-<digest>` stays.
    func removable(folders: [String], runners: [Runner]) -> [String] {
        guard runners.allSatisfy({ $0.key != nil }) else { return [] }
        let rootPath = root.resolvingSymlinksInPath().path
        return folders.filter { name in
            guard name != folder, let key = Self.key(ofFolder: name) else { return false }
            let ofKey = runners.filter { $0.key == key }
            guard !ofKey.isEmpty else { return true }
            let inside = "\(rootPath)/\(name)/"
            return ofKey.allSatisfy { runner in
                guard let path = runner.path else { return false }
                return !URL(fileURLWithPath: path).resolvingSymlinksInPath().path.hasPrefix(inside)
            }
        }
    }

    /// Removes the folders that `removable` gives, except a folder younger
    /// than `freshInterval`. Also removes an `.install-` folder that an app
    /// left when it stopped during an install.
    func prune(runners: [Runner], now: Date = Date()) {
        let files = FileManager.default
        guard let names = try? files.contentsOfDirectory(atPath: root.path) else { return }
        func isFresh(_ name: String) -> Bool {
            let attributes = try? files.attributesOfItem(atPath: root.appending(path: name).path)
            guard let modified = attributes?[.modificationDate] as? Date else { return true }
            return now.timeIntervalSince(modified) < Self.freshInterval
        }
        let leftovers = names.filter { $0.hasPrefix(".install-") }
        for name in removable(folders: names.filter { !$0.hasPrefix(".") }, runners: runners) + leftovers
            where !isFresh(name)
        {
            do {
                try files.removeItem(at: root.appending(path: name, directoryHint: .isDirectory))
                logger.info("removed the server bundle \(name, privacy: .public)")
            } catch {
                logger
                    .warning(
                        "cannot remove the server bundle \(name, privacy: .public): \(EnglishErrorText.describe(error), privacy: .public)"
                    )
            }
        }
    }
}
