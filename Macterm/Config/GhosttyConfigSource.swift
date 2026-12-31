import Foundation

struct GhosttyConfigSelection: Equatable {
    var loadsDefaultFiles: Bool
    var customPaths: [String]

    static let automatic = Self(loadsDefaultFiles: true, customPaths: [])
    static let disabled = Self(loadsDefaultFiles: false, customPaths: [])
}

/// Reads the Ghostty config of the user for the one-time move
/// (`GhosttyMoveRun`): the files that libghostty would load, in its order.
/// It only reads.
struct GhosttyConfigSource {
    static let applicationSupportConfigDirectory =
        "~/Library/Application Support/com.mitchellh.ghostty"
    static let fallbackXDGConfigDirectory = "~/.config/ghostty"
    private static let xdgSubdirectory = "ghostty"
    private static let currentConfigFilename = "config.ghostty"
    private static let legacyConfigFilename = "config"

    let selection: GhosttyConfigSelection
    let applicationSupportConfigDirectory: String
    let xdgConfigDirectory: String

    init(
        selection: GhosttyConfigSelection,
        applicationSupportConfigDirectory: String = Self.expandedApplicationSupportConfigDirectory,
        xdgConfigDirectory: String = Self.expandedXDGConfigDirectory
    ) {
        self.selection = selection
        self.applicationSupportConfigDirectory = applicationSupportConfigDirectory
        self.xdgConfigDirectory = xdgConfigDirectory
    }

    /// Root files in Ghostty's last-wins load order.
    var pathsForRawInspection: [String] {
        let defaultPaths = selection.loadsDefaultFiles
            ? Self.defaultFilePaths(
                applicationSupportConfigDirectory: applicationSupportConfigDirectory,
                xdgConfigDirectory: xdgConfigDirectory
            )
            : []
        return defaultPaths + selection.customPaths.map { ($0 as NSString).expandingTildeInPath }
    }

    /// One file of the config, at its place in the load order.
    struct File: Equatable {
        let path: String
        /// nil when the file is not there or does not read.
        let text: String?
        /// The user names the file and does not say that it can be missing
        /// (`?`): a custom file or an include.
        let isExpected: Bool
        /// No other file includes it. 1.33.2 read the theme of its window from
        /// these files only.
        var isRoot = false
    }

    /// Every file that the config names, in libghostty's load order.
    func files() -> [File] {
        files(read: Self.readFile)
    }

    /// The includes follow libghostty's `loadRecursiveFiles`: the
    /// `config-file` lines of every root file make one list, which loads
    /// after the last root file. An include adds its own lines to the end
    /// of the list. Each file loads one time. An empty value clears the
    /// list, so no entry before it loads, and loading stops when the clear
    /// is in an include.
    func files(read: (String) throws -> String) -> [File] {
        var files: [File] = []
        var includes: [Include] = []
        let customPaths = Set(selection.customPaths.map { ($0 as NSString).expandingTildeInPath })
        for path in pathsForRawInspection {
            let text = try? read(path)
            files.append(File(path: path, text: text, isExpected: customPaths.contains(path), isRoot: true))
            if let text { Self.addIncludes(of: text, in: path, to: &includes) }
        }
        var loaded: Set<String> = []
        var index = 0
        while index < includes.count {
            let include = includes[index]
            index += 1
            guard !include.path.isEmpty, loaded.insert(include.path).inserted else { continue }
            let text = try? read(include.path)
            files.append(File(path: include.path, text: text, isExpected: !include.isOptional))
            if let text { Self.addIncludes(of: text, in: include.path, to: &includes) }
        }
        return files
    }

    struct Include: Equatable {
        var path: String
        var isOptional: Bool
    }

    /// The `config-file` values of one file, as libghostty parses a path
    /// (`Path.parse`, `Path.expand`): a leading `?` (a file that can be
    /// missing) and one pair of quotes are removed, `~/` is the home
    /// directory (`$HOME`, as libghostty's `expandHome`), and a relative path
    /// starts at the folder of the file. Only a relative path is resolved
    /// (`resolved`), so two spellings of it are one file, and the relative
    /// paths of a linked file start at the folder of its target.
    static func addIncludes(of text: String, in file: String, to includes: inout [Include]) {
        for value in GhosttyConfigText.values(of: "config-file", inConfigText: text) {
            guard !value.isEmpty else {
                includes.removeAll()
                continue
            }
            let isOptional = value.hasPrefix("?")
            var path = isOptional ? String(value.dropFirst()) : value
            if path.count >= 2, path.hasPrefix("\""), path.hasSuffix("\"") {
                path = String(path.dropFirst().dropLast())
            }
            guard !path.isEmpty else { continue }
            if path.hasPrefix("~/") {
                let home = ProcessInfo.processInfo.environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
                path = home + path.dropFirst()
            } else if !path.hasPrefix("/") {
                path = resolved(((file as NSString).deletingLastPathComponent as NSString).appendingPathComponent(path))
            }
            includes.append(Include(path: path, isOptional: isOptional))
        }
    }

    /// The real path, with the system calls of libghostty's `Path.expand`
    /// (`realpath` and `URL` accept `file/../a`, which does not open). When
    /// a part does not exist, `.` and `..` are removed by their text, so
    /// `gone/../a` is `a`. Empty after another error: the entry stays in the
    /// list and loads nothing.
    private static func resolved(_ path: String) -> String {
        let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        if descriptor >= 0 {
            defer { close(descriptor) }
            var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return "" }
            return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
        guard errno == ENOENT else { return "" }
        var parts: [Substring] = []
        for part in path.split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }

    static func defaultFilePaths(
        applicationSupportConfigDirectory: String,
        xdgConfigDirectory: String
    ) -> [String] {
        [
            (xdgConfigDirectory as NSString).appendingPathComponent(legacyConfigFilename),
            (xdgConfigDirectory as NSString).appendingPathComponent(currentConfigFilename),
            (applicationSupportConfigDirectory as NSString).appendingPathComponent(legacyConfigFilename),
            (applicationSupportConfigDirectory as NSString).appendingPathComponent(currentConfigFilename),
        ]
    }

    private static var expandedApplicationSupportConfigDirectory: String {
        (applicationSupportConfigDirectory as NSString).expandingTildeInPath
    }

    /// The user's ghostty themes folder, where libghostty looks for a theme
    /// name before the bundle.
    static var userThemesDirectory: String {
        (expandedXDGConfigDirectory as NSString).appendingPathComponent("themes")
    }

    private static var expandedXDGConfigDirectory: String {
        ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].flatMap { directory in
            guard !directory.isEmpty else { return nil }
            return (directory as NSString).appendingPathComponent(xdgSubdirectory)
        } ?? (fallbackXDGConfigDirectory as NSString).expandingTildeInPath
    }

    /// Only a regular file (or a link to one), as libghostty: a FIFO or a
    /// device would block the read. libghostty reads bytes and skips a byte
    /// order mark, so text that is not UTF-8 does not hide the file.
    static func readFile(_ path: String) throws -> String {
        let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw CocoaError(.fileReadUnknown) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG else {
            throw CocoaError(.fileReadUnknown)
        }
        let text = try String(decoding: file.readToEnd() ?? Data(), as: UTF8.self)
        return text.hasPrefix("\u{FEFF}") ? String(text.unicodeScalars.dropFirst()) : text
    }
}
