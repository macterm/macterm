import Foundation

/// Where `settings.yaml` is, and the files beside it that Macterm needs.
struct SettingsFileLocation: Equatable {
    static let filename = "settings.yaml"
    /// The file of the Debug app, so that it does not change the settings of
    /// the release app beside it.
    static let debugFilename = "settings.debug.yaml"

    /// The path that the user knows. It can be a symlink.
    var file: URL
    /// The last text that was good, for a launch with a bad file.
    var lastGood: URL
    /// The file that a missing `file` starts from (`copySource`).
    var source: URL?
    /// The keys whose old value of UserDefaults is copied (`PreferenceFile`).
    var copied: URL { lastGood.deletingLastPathComponent().appendingPathComponent("settings.copied.json") }

    /// Whether this Mac made the file or found it (`PreferenceFile`).
    var origin: URL { lastGood.deletingLastPathComponent().appendingPathComponent("settings.origin") }

    init(file: URL, lastGood: URL, source: URL? = nil) {
        self.file = file
        self.lastGood = lastGood
        self.source = source
    }

    /// The files of a build. A test run and a scripted run never get the
    /// user's own folder: a test run has its data folder only, and a scripted
    /// run has `~/.config/macterm` of a home of its own, else its data folder.
    init(
        isDebug: Bool, isTestRun: Bool, isScripted: Bool, home: String, userHome: String, dataDirectory: URL
    ) {
        // The paths, because a slash at the end makes another URL.
        let isOwnHome = URL(fileURLWithPath: home).resolvingSymlinksInPath().path
            != URL(fileURLWithPath: userHome).resolvingSymlinksInPath().path
        let folder = isTestRun || (isScripted && !isOwnHome)
            ? dataDirectory
            : URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent(".config/macterm", isDirectory: true)
        let release = folder.appendingPathComponent(Self.filename)
        file = isDebug ? folder.appendingPathComponent(Self.debugFilename) : release
        lastGood = dataDirectory.appendingPathComponent("settings.last-good.yaml")
        source = isDebug ? release : nil
    }

    static var current: SettingsFileLocation {
        let environment = ProcessInfo.processInfo.environment
        return SettingsFileLocation(
            isDebug: appBundleID.hasSuffix(".debug"),
            isTestRun: Preferences.isTestRun,
            isScripted: environment["MACTERM_BENCHMARK"] == "1" || environment["MACTERM_BENCHMARK_DATA_DIR"]?.isEmpty == false,
            home: ProjectPath.currentHome,
            // Of the user record: `NSHomeDirectory` follows `CFFIXED_USER_HOME`.
            userHome: getpwuid(getuid())?.pointee.pw_dir.map { String(cString: $0) } ?? NSHomeDirectory(),
            dataDirectory: FileStorage.appSupportDirectory()
        )
    }

    /// Copies `source` to `file` when there is no `file`, also no symlink
    /// with that name.
    func copySource() throws {
        let manager = FileManager.default
        guard let source, (try? manager.attributesOfItem(atPath: file.path)) == nil,
              let data = try? Data(contentsOf: source)
        else { return }
        try data.write(to: file, options: .atomic)
    }
}

/// A path with its symlinks followed one at a time, also when the last one
/// goes to a file that is not there. `resolvingSymlinksInPath` does not
/// follow such a link.
struct ResolvedPath: Equatable {
    /// The file itself.
    private(set) var target: URL
    /// The folder of each symlink on the way, and the folder of the file. A
    /// change of what the path leads to changes one of them.
    private(set) var folders: [URL] = []
    /// The path is a symlink itself, not only a folder in it.
    private(set) var isLink = false

    /// The kernel stops at the same count.
    private static let mostLinks = 32

    init(_ url: URL) {
        var rest = Array(url.standardizedFileURL.pathComponents.dropFirst())
        var place = URL(fileURLWithPath: "/", isDirectory: true)
        var links = 0
        while !rest.isEmpty {
            let name = rest.removeFirst()
            if name == ".." {
                place.deleteLastPathComponent()
                continue
            }
            if name == "." || name == "/" { continue }
            let next = place.appendingPathComponent(name)
            guard links < Self.mostLinks,
                  let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: next.path)
            else {
                place = next
                continue
            }
            links += 1
            if rest.isEmpty { isLink = true }
            folders.append(place)
            if destination.hasPrefix("/") { place = URL(fileURLWithPath: "/", isDirectory: true) }
            rest = (destination as NSString).pathComponents + rest
        }
        target = place
        folders.append(place.deletingLastPathComponent())
    }
}
