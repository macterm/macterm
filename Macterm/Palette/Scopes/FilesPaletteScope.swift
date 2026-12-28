import AppKit
import Foundation
import UniformTypeIdentifiers

/// One entry of a project's file index: a file or directory under the
/// project root, by its path relative to it.
struct FileIndexEntry: Equatable {
    let relativePath: String
    let isDirectory: Bool

    var name: String { (relativePath as NSString).lastPathComponent }
    /// The directory the entry is in, relative to the root; empty at the top.
    var parent: String { (relativePath as NSString).deletingLastPathComponent }
    var depth: Int { relativePath.count(where: { $0 == "/" }) }
}

/// The files and directories under a project root, for the palette's Files
/// screen. Pure over the file system: a temp tree is the whole test.
enum FileIndex {
    /// Directories never descended into: dependency and build trees that
    /// would swamp the index and never hold what the user is looking for.
    /// Hidden entries (`.git`, `.build`, `.venv`) are skipped as hidden.
    static let excludedDirectories: Set<String> = [
        "node_modules", "build", "DerivedData", "target", "dist", "out",
        "vendor", "Pods", "__pycache__", "venv",
    ]
    /// Entries past this many are left out — a tree that large is not
    /// something a palette can show anyway, and the scan has to end.
    static let limit = 20000

    /// The folders of the home folder that macOS guards with a prompt, and
    /// the media folders of the home folder. When the walk asks about one,
    /// macOS can ask the user for access to a folder that the user did not
    /// ask for. `~/Library` and `/Volumes` are hidden, so the walk does not
    /// enter them.
    enum GuardedFolder: String, CaseIterable {
        /// Files and Folders. Full Disk Access includes these.
        case desktop = "Desktop"
        case documents = "Documents"
        case downloads = "Downloads"
        /// Media and Apple Music. A stat of `~/Movies/TV` (the TV app's media
        /// folder) made the Apple Music prompt on a clean Mac (ui-review
        /// 0651), so each media folder is a leaf. Macterm cannot prove that
        /// Full Disk Access includes Media and Apple Music, so the walk never
        /// enters these folders.
        case music = "Music"
        case movies = "Movies"
        case pictures = "Pictures"

        var fullDiskAccessIncludes: Bool { !isMedia }

        var isMedia: Bool {
            switch self {
            case .music,
                 .movies,
                 .pictures: true
            case .desktop,
                 .documents,
                 .downloads: false
            }
        }
    }

    /// The media libraries that macOS guards with a prompt (Apple Music,
    /// TV, Photos), by extension, in any folder.
    static let guardedLibraryExtensions: Set<String> = ["musiclibrary", "tvlibrary", "photoslibrary"]

    static func isGuardedLibrary(_ name: String) -> Bool {
        guardedLibraryExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// A directory by its device and inode, so that a firmlink
    /// (`/System/Volumes/Data/Users/…`) or a link to the home folder is the
    /// home folder.
    struct DirectoryID: Hashable {
        let device: dev_t
        let inode: ino_t

        /// `nil` when `path` is not there.
        init?(path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
        }
    }

    /// The questions that `scan` asks the file system, each with the path it
    /// asks about. A test records the paths.
    struct FileSystem {
        var names: @Sendable (String) -> [String]?
        var values: @Sendable (URL, Set<URLResourceKey>) -> URLResourceValues?
        var identity: @Sendable (String) -> DirectoryID?
        /// The text of the link at the path. It reads the link, not its target.
        var linkDestination: @Sendable (String) -> String?
        /// Whether the path, with links followed, is a directory.
        var isDirectory: @Sendable (String) -> Bool

        static let live = FileSystem(
            names: { try? FileManager.default.contentsOfDirectory(atPath: $0) },
            values: { try? $0.resourceValues(forKeys: $1) },
            identity: { DirectoryID(path: $0) },
            linkDestination: { try? FileManager.default.destinationOfSymbolicLink(atPath: $0) },
            isDirectory: { path in
                var directory: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
            }
        )
    }

    /// The folders that `scan` lists by name and does not enter.
    struct GuardedFolders {
        /// The home folder, found by identity in the walk.
        let home: DirectoryID?
        /// The paths of the home folder, lowercased, to check link text.
        let homePaths: Set<String>
        /// The names of the guarded folders of the home folder, lowercased.
        let names: Set<String>

        static let none = GuardedFolders(home: nil, homePaths: [], names: [])

        /// Each `GuardedFolder` of `home`, except those that Full Disk Access
        /// includes when Macterm has it. `FullDiskAccess` probes it with no
        /// prompt. `nil` (no evidence) counts as no access. macOS has no probe
        /// for a grant to one folder that does not prompt. Only the home
        /// folder itself is read here, never a guarded folder.
        init(home: URL, fullDiskAccess: Bool?) {
            self.home = DirectoryID(path: home.path(percentEncoded: false))
            let paths = [home, home.resolvingSymlinksInPath()].map {
                ($0.path(percentEncoded: false) as NSString).standardizingPath.lowercased()
            }
            let data = "/system/volumes/data"
            homePaths = Set(paths.flatMap { path in
                [path, data + path, path.hasPrefix(data + "/") ? String(path.dropFirst(data.count)) : path]
            })
            names = Set(GuardedFolder.allCases.compactMap { folder in
                fullDiskAccess == true && folder.fullDiskAccessIncludes ? nil : folder.rawValue.lowercased()
            })
        }

        private init(home: DirectoryID?, homePaths: Set<String>, names: Set<String>) {
            self.home = home
            self.homePaths = homePaths
            self.names = names
        }

        /// The guarded folders of this Mac and its Full Disk Access now.
        static func current() -> GuardedFolders {
            GuardedFolders(home: FileManager.default.homeDirectoryForCurrentUser, fullDiskAccess: FullDiskAccess.isGranted())
        }

        /// Whether a standardized absolute path is in a guarded folder or a
        /// media library, from its text alone.
        func contains(path: String) -> Bool {
            let lower = path.lowercased()
            if lower.split(separator: "/").contains(where: { FileIndex.isGuardedLibrary(String($0)) }) { return true }
            return homePaths.contains { home in
                names.contains { name in lower == "\(home)/\(name)" || lower.hasPrefix("\(home)/\(name)/") }
            }
        }
    }

    /// Every entry under `root`, shallow first and alphabetical within a
    /// depth, so the top of the list is the project's own top level.
    ///
    /// Walked a level at a time, so `limit` cuts the tree at its deepest
    /// level reached — never a top-level entry because a depth-first walk
    /// happened to spend the budget in one directory first. A symbolic link
    /// to a directory is listed as a directory and never entered (a link back
    /// up the tree would loop); a package (`.app`) is listed as one entry. An
    /// unreadable directory is skipped, and a cancelled task stops the walk.
    ///
    /// A guarded folder or a media library (`guarded`,
    /// `guardedLibraryExtensions`) is listed as a directory from its name
    /// alone. The walk does not enter it and asks the file system nothing
    /// about it, not even a stat. The walk reads names first. It asks about
    /// an entry only after the name check. A link that ends in a guarded
    /// folder is a directory from its text alone (`linkIsDirectory`). The
    /// root of a different volume is listed and not entered, because a
    /// network or removable disk can need access. The root itself is always
    /// entered, because the user asked for it.
    static func scan(
        root: URL,
        limit: Int = limit,
        guarded: GuardedFolders = .none,
        fileSystem: FileSystem = .live
    ) -> [FileIndexEntry] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .isVolumeKey, .isHiddenKey]
        var entries: [FileIndexEntry] = []
        var level: [(url: URL, relative: String)] = [(root, "")]
        walk: while !level.isEmpty {
            var next: [(url: URL, relative: String)] = []
            for (directory, prefix) in level {
                if Task.isCancelled { break walk }
                let path = directory.path(percentEncoded: false)
                guard let names = fileSystem.names(path) else { continue }
                let inHome = guarded.home != nil && fileSystem.identity(path) == guarded.home
                for name in names.sorted(by: { $0.lowercased() < $1.lowercased() }) where !name.hasPrefix(".") {
                    let relative = prefix.isEmpty ? name : "\(prefix)/\(name)"
                    if (inHome && guarded.names.contains(name.lowercased())) || isGuardedLibrary(name) {
                        entries.append(FileIndexEntry(relativePath: relative, isDirectory: true))
                        if entries.count >= limit { break walk }
                        continue
                    }
                    let child = directory.appendingPathComponent(name)
                    let values = fileSystem.values(child, keys)
                    if values?.isHidden == true { continue }
                    let isLink = values?.isSymbolicLink ?? false
                    var isDirectory = values?.isDirectory ?? false
                    if isLink {
                        isDirectory = linkIsDirectory(child.path(percentEncoded: false), guarded: guarded, fileSystem: fileSystem)
                    }
                    if isDirectory, excludedDirectories.contains(name) { continue }
                    entries.append(FileIndexEntry(relativePath: relative, isDirectory: isDirectory))
                    if entries.count >= limit { break walk }
                    if isDirectory, !isLink, values?.isPackage != true, values?.isVolume != true {
                        next.append((child, relative))
                    }
                }
            }
            level = next
        }
        return entries.sorted { ($0.depth, $0.relativePath.lowercased()) < ($1.depth, $1.relativePath.lowercased()) }
    }

    /// Whether the link at `path` ends at a directory. It follows the link
    /// text one hop at a time, up to 8 hops. A hop whose path is in a guarded
    /// folder is a directory, with no question about it. A link inside the
    /// text of a hop (a folder on the path that is a link) is not followed
    /// by name: the last stat follows it.
    private static func linkIsDirectory(_ path: String, guarded: GuardedFolders, fileSystem: FileSystem) -> Bool {
        var current = path
        for _ in 0 ..< 8 {
            guard let text = fileSystem.linkDestination(current) else { return false }
            let target = text.hasPrefix("/")
                ? text
                : ((current as NSString).deletingLastPathComponent as NSString).appendingPathComponent(text)
            let hop = (target as NSString).standardizingPath
            if guarded.contains(path: hop) { return true }
            guard fileSystem.linkDestination(hop) != nil else { return fileSystem.isDirectory(hop) }
            current = hop
        }
        return false
    }

    /// The search index over `entries` (`Macterm/Search/`, built for long
    /// lists): the name is the title field, the relative path the second, so
    /// `pal/eng` finds `Palette/PaletteEngine.swift` and a match on the name
    /// outranks the same match deep in a path. Of two matches with the same
    /// score, the shallower path comes first (the depth is the tie key).
    /// Prepared once per scan, off the main actor like the scan itself.
    static func searchIndex(for entries: [FileIndexEntry]) -> SearchIndex {
        SearchIndex(entries.map { [$0.name, $0.relativePath] }, tieKeys: entries.map { Int32($0.depth) })
    }

    /// A match: the entry, the engine's score (higher is better) and the
    /// offsets in its name the query matched.
    struct Match: Equatable {
        let entry: FileIndexEntry
        let score: Int32
        let highlights: [Int]
    }

    /// The best `limit` entries for `query`, the engine's order; the first
    /// `limit` entries, in listing order (the top of the project first), for
    /// an empty query. A query whose text before its last `/` names a
    /// directory of the index lists that directory (`folderMatches`). Other
    /// queries are searched through `session`, so a keystroke that narrows
    /// the query searches only the last one's matches.
    static func matches(_ entries: [FileIndexEntry], session: SearchSession, query: String, limit: Int) -> [Match] {
        if let folder = FolderQuery(query, in: entries) {
            return folderMatches(folder, entries: entries, index: session.index, limit: limit)
        }
        let search = SearchQuery(query)
        guard !search.isEmpty else { return entries.prefix(limit).map { Match(entry: $0, score: 0, highlights: []) } }
        return session.search(query, limit: limit).map { match in
            Match(entry: entries[match.index], score: match.score, highlights: session.index.highlights(search, at: match.index))
        }
    }

    /// A query that names a directory of the index before its last `/`
    /// (`inbox/`, `inbox/2`): the entries under the directory, and the text
    /// after the `/`, which searches them. The name of the directory is
    /// matched whole, from the project's top, folded as the engine folds
    /// text. The query is an ordinary search (nil) in two cases. The text
    /// before the `/` names no directory. Or the directory has no entries in
    /// the index: an empty folder, a link or a package, which the scan does
    /// not enter.
    struct FolderQuery {
        /// The entries directly in the directory, in listing order.
        let children: [Int]
        /// The entries deeper in the directory, in listing order.
        let deeper: [Int]
        /// The text after the last `/`.
        let rest: SearchQuery

        init?(_ query: String, in entries: [FileIndexEntry]) {
            guard let slash = query.lastIndex(of: "/") else { return nil }
            let typed = SearchText.foldedScalars(query[..<slash])
            guard !typed.isEmpty,
                  let directory = entries.first(where: { $0.isDirectory && SearchText.foldedScalars($0.relativePath) == typed })
            else { return nil }
            let prefix = directory.relativePath + "/"
            var children: [Int] = []
            var deeper: [Int] = []
            for (index, entry) in entries.enumerated() where entry.relativePath.hasPrefix(prefix) {
                if entry.depth == directory.depth + 1 { children.append(index) } else { deeper.append(index) }
            }
            guard !children.isEmpty else { return nil }
            self.children = children
            self.deeper = deeper
            rest = SearchQuery(String(query[query.index(after: slash)...]))
        }
    }

    /// The entries of a folder query: its direct children first, then the
    /// entries deeper in it. With no text after the `/`, each group is in
    /// listing order. With text, the text searches the names of each group
    /// (the title field), in the engine's order (the shallower path first on
    /// a tie). It does not search the paths: each path has the folder's name,
    /// so every entry would match the letters of the folder.
    static func folderMatches(_ folder: FolderQuery, entries: [FileIndexEntry], index: SearchIndex, limit: Int) -> [Match] {
        guard !folder.rest.isEmpty else {
            return (folder.children + folder.deeper).prefix(limit).map { Match(entry: entries[$0], score: 0, highlights: []) }
        }
        let children = index.search(folder.rest, limit: limit, among: folder.children, fields: 1)
        let deeper = children.count < limit
            ? index.search(folder.rest, limit: limit - children.count, among: folder.deeper, fields: 1)
            : []
        return (children + deeper).map { match in
            Match(entry: entries[match.index], score: match.score, highlights: index.highlights(folder.rest, at: match.index))
        }
    }
}

/// The palette's Files: every file and directory of the active local
/// project, indexed once when the screen opens (`FileIndex.scan`, off the
/// main actor, with `loading` meanwhile) and searched by partial path.
/// Enter opens the pick in a split beside the focused pane (a new tab when
/// the project has none) — a directory as a shell in it, a text file in the
/// terminal editor (`TextFileEditor`, as a ⌘-clicked path opens). Any other
/// file opens with its default app. ⌥↩ opens a directory or a text file with
/// its default app instead.
@MainActor
final class FilesPaletteScope: PaletteScope {
    /// Rows shown at once: the palette draws every row it is given, and a
    /// project has thousands of files.
    static let shownLimit = 50

    let placeholder = String(localized: "Search files by name or path...")
    private(set) var loading: PaletteLoading?
    private(set) var failure: PaletteFailure?
    private var entries: [FileIndexEntry]?
    private var session: SearchSession?
    private var root: URL?
    private var task: Task<Void, Never>?
    private var onChange: (@MainActor () -> Void)?
    private var context: PaletteContext?
    private let scan: @Sendable (URL) -> [FileIndexEntry]

    init(scan: @escaping @Sendable (URL) -> [FileIndexEntry] = {
        FileIndex.scan(root: $0, guarded: .current())
    }) {
        self.scan = scan
    }

    /// The active project and the folder that the screen indexes, or nil
    /// when the project has no Files screen (`filesUnavailableReason`). An
    /// empty path must never reach `URL(fileURLWithPath:)`: that URL is the
    /// app's working directory (`/` for a launch from the Dock).
    private static func projectRoot(_ context: PaletteContext) -> (Project, URL)? {
        guard let projectID = context.appState.activeProjectID,
              let project = context.projectStore.projects.first(where: { $0.id == projectID }),
              AppCommand.filesUnavailableReason(for: project) == nil
        else { return nil }
        return (project, URL(fileURLWithPath: (project.path as NSString).expandingTildeInPath, isDirectory: true))
    }

    /// The notice for a project whose folder is gone (deleted, moved, or a
    /// file now), nil when the folder is there. A scan of a missing folder
    /// finds nothing, so without it the screen is an empty list with no
    /// reason. Not retryable, as every missing path: the user restores the
    /// folder and opens the screen again. A project with no folder (design
    /// 013) is not this case and gets no notice.
    static func folderFailure(of project: Project) -> PaletteFailure? {
        guard project.hasFolder, PathProblem.local(atPath: project.path) != nil else { return nil }
        let path = ProjectPath.homeContracted((project.path as NSString).expandingTildeInPath)
        return PaletteFailure(title: String(localized: "The folder of this project is gone: \(path)"), retryable: false)
    }

    func activate(context: PaletteContext, onChange: @escaping @MainActor () -> Void) {
        self.context = context
        self.onChange = onChange
        guard entries == nil, task == nil, failure == nil else { return }
        startScan()
    }

    func deactivate() {
        task?.cancel()
        task = nil
    }

    func retry() {
        guard task == nil else { return }
        failure = nil
        entries = nil
        session = nil
        startScan()
    }

    private func startScan() {
        guard let context else { return }
        guard let (project, root) = Self.projectRoot(context) else {
            failure = PaletteFailure(title: String(localized: "No local project to search"), detail: nil)
            onChange?()
            return
        }
        if let failure = Self.folderFailure(of: project) {
            self.failure = failure
            onChange?()
            return
        }
        self.root = root
        loading = .indexing(SidebarTree.names(of: project, in: context.projectStore))
        onChange?()
        let scan = scan
        task = Task { @MainActor [weak self] in
            // A detached task doesn't inherit cancellation: hand it on, so
            // closing the palette mid-index stops the walk.
            let indexing = Task.detached(priority: .userInitiated) { () -> ([FileIndexEntry], SearchIndex) in
                let entries = scan(root)
                return (entries, FileIndex.searchIndex(for: entries))
            }
            let (found, index) = await withTaskCancellationHandler {
                await indexing.value
            } onCancel: {
                indexing.cancel()
            }
            guard let self, !Task.isCancelled else { return }
            task = nil
            loading = nil
            entries = found
            session = SearchSession(index: index)
            self.onChange?()
        }
    }

    func sections(for query: PaletteQuery, context: PaletteContext) -> [PaletteSection] {
        self.context = context
        guard let entries, let session, let root, let (project, _) = Self.projectRoot(context) else { return [] }
        let items = FileIndex.matches(entries, session: session, query: query.trimmed, limit: Self.shownLimit).map { match in
            item(for: match, root: root, project: project, context: context)
        }
        return items.isEmpty ? [] : [PaletteSection(header: nil, items: items)]
    }

    private func item(for match: FileIndex.Match, root: URL, project: Project, context: PaletteContext) -> PaletteItem {
        let entry = match.entry
        let url = root.appendingPathComponent(entry.relativePath, isDirectory: entry.isDirectory)
        let appState = context.appState
        let projects = context.projectStore.projects
        return PaletteItem(
            id: "file:\(entry.relativePath)",
            title: entry.name,
            subtitle: entry.parent.isEmpty ? nil : entry.parent,
            score: -Int(match.score),
            icon: entry.isDirectory ? "folder" : "doc",
            alt: alt(for: url, isDirectory: entry.isDirectory),
            highlights: match.highlights
        ) {
            FilesPaletteActions.open(url, isDirectory: entry.isDirectory, project: project, appState: appState, projects: projects)
        }
    }

    /// ⌥↩ and ⌥-click. A directory or a text file, a Markdown file too
    /// (Ethan, issue 1039), opens with its default app. A file that Return
    /// already opens with its default app has no alt.
    private func alt(for url: URL, isDirectory: Bool) -> PaletteAltAction? {
        FilesPaletteActions.opensWithDefaultApp(url, isDirectory: isDirectory) ? nil : defaultAppAlt(url)
    }

    private func defaultAppAlt(_ url: URL) -> PaletteAltAction {
        PaletteAltAction(title: String(localized: "Open with Default App")) {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Opening a Files pick: a split beside the project's focused pane (a new
/// tab when it has none), as a shell in the directory or the terminal editor
/// on a text file. With `Preferences.previewMarkdownFiles` on, a Markdown file
/// shows in a Markdown pane (`AppState.openPreviewedMarkdown`). Any other file opens
/// with its default app.
@MainActor
enum FilesPaletteActions {
    /// Whether Return opens the file with its default app, not in the editor.
    /// A file is text when Info.plist claims its extension as source text
    /// (`TextFileDefaults.declaredExtensions`: `ts`, which macOS types as
    /// video) or its type is eligible text (`TextFileDefaults.isEligible`,
    /// the test of "text files open in Macterm"). A name with no extension
    /// (`Makefile`, `.env`) has no type, so it is text, as a dynamic type is.
    /// A directory, a package and a link to a directory open as a shell, so
    /// they are never this case.
    nonisolated static func opensWithDefaultApp(
        _ url: URL,
        isDirectory: Bool,
        info: [String: Any]? = Bundle.main.infoDictionary
    ) -> Bool {
        guard !isDirectory else { return false }
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty, !TextFileDefaults.declaredExtensions(in: info).contains(ext),
              let type = UTType(filenameExtension: ext)
        else { return false }
        return !TextFileDefaults.isEligible(type)
    }

    static func open(_ url: URL, isDirectory: Bool, project: Project, appState: AppState, projects: [Project]) {
        if opensWithDefaultApp(url, isDirectory: isDirectory) {
            NSWorkspace.shared.open(url)
        } else {
            openInSplit(url, isDirectory: isDirectory, project: project, appState: appState, projects: projects)
        }
    }

    static func openInSplit(_ url: URL, isDirectory: Bool, project: Project, appState: AppState, projects: [Project]) {
        // A directory URL's path ends in `/`; stored as every project path
        // is, without it (a trailing slash in `$PWD` is fatal to nushell).
        let path = ProjectPath.normalizedForStorage(url.path(percentEncoded: false))
        // With `Preferences.previewMarkdownFiles` on, a Markdown file shows
        // in a Markdown pane, as one that Finder opens with Macterm.
        if !isDirectory, appState.openPreviewedMarkdown(path, inProject: project.id) != nil { return }
        let command: PaneStartCommand? = isDirectory ? nil : .script(TextFileEditor.typedCommand)
        let env: [String: String]? = isDirectory ? nil : TextFileEditor.environment(path: path, line: nil)
        let directory = isDirectory ? path : nil
        guard let pane = appState.focusedPane(for: project.id) else {
            if let directory {
                appState.createTab(projectID: project.id, projects: projects, workingDirectory: directory)
            } else {
                appState.createTab(projectID: project.id, projects: projects, command: command, env: env)
            }
            return
        }
        appState.splitPane(
            pane.id,
            direction: .auto(for: SurfaceRegistry.shared.view(of: pane)?.bounds.size ?? .zero),
            projectID: project.id,
            command: command,
            env: env,
            newPaneWorkingDirectory: directory ?? pane.liveLocalWorkingDirectory() ?? project.path
        )
    }
}
