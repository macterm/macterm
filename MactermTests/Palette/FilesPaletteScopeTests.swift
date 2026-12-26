import Foundation
@testable import Macterm
import Testing

/// The palette's Files: the index of a project's files and directories and
/// the screen over it.
@MainActor
struct FilesPaletteScopeTests {
    /// Counts calls from the scan closure, which runs off the main actor.
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func increment() {
            lock.withLock { count += 1 }
        }
    }

    /// A small project tree: files at two depths, a hidden entry, and an
    /// excluded dependency directory.
    private func makeTree() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-files-tests-\(UUID().uuidString)", isDirectory: true)
        let files = [
            "README.md", "Makefile", "src/main.swift", "src/palette/engine.swift", "src/palette/scope.swift",
            "docs/guide.md", ".git/HEAD", ".hidden", "node_modules/left-pad/index.js", "build/out.o",
        ]
        for file in files {
            let url = root.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "x".write(to: url, atomically: true, encoding: .utf8)
        }
        return root
    }

    private func makeContext(path: String, remote: Bool = false) -> PaletteContext {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(
            "macterm-files-ctx-\(UUID().uuidString)",
            isDirectory: true
        )
        let state = TestModel.appState(
            projectFiles: ProjectFileStore(directoryURL: base.appendingPathComponent("projects", isDirectory: true))
        )
        let store = TestModel.projectStore(state)
        store.onAdd = { [weak state] in state?.projectAdded($0) }
        let project = Project(name: "proj", path: remote ? "devbox:~/proj" : path, sortOrder: 0)
        store.add(project)
        state.selectProject(project)
        return PaletteContext(appState: state, projectStore: store)
    }

    @Test
    func the_index_is_shallow_first_skips_hidden_and_dependency_trees_and_keeps_directories() throws {
        let root = try makeTree()
        let entries = FileIndex.scan(root: root)
        #expect(entries.map(\.relativePath) == [
            "docs", "Makefile", "README.md", "src",
            "docs/guide.md", "src/main.swift", "src/palette",
            "src/palette/engine.swift", "src/palette/scope.swift",
        ])
        #expect(entries.first { $0.relativePath == "src" }?.isDirectory == true)
        #expect(entries.first { $0.relativePath == "Makefile" }?.isDirectory == false)
        #expect(FileIndex.scan(root: root, limit: 3).count == 3, "a huge tree is cut off")
        #expect(FileIndex.scan(root: root.appendingPathComponent("nope")).isEmpty)
    }

    /// The cap cuts the tree at its deepest level reached, never a top-level
    /// entry: a depth-first walk spent the budget in whichever directory it
    /// met first, leaving later top-level directories out entirely.
    @Test
    func the_cap_keeps_every_shallower_level_whole() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-files-cap-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for file in (0 ..< 30).map({ "aaa/deep/f\($0).txt" }) + ["zzz/one.txt", "top.txt"] {
            let url = root.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "x".write(to: url, atomically: true, encoding: .utf8)
        }
        let capped = FileIndex.scan(root: root, limit: 6).map(\.relativePath)
        #expect(Array(capped.prefix(3)) == ["aaa", "top.txt", "zzz"], "the whole top level, first")
        #expect(capped.contains("aaa/deep") && capped.contains("zzz/one.txt"), "then the next level, whole")
        #expect(capped.count == 6)
    }

    /// A link to a directory is a directory to open, never one to enter (a
    /// link back up the tree would loop), and a directory that can't be read
    /// is skipped rather than ending the walk.
    @Test
    func a_linked_directory_is_listed_unentered_and_an_unreadable_one_is_skipped() throws {
        let root = try makeTree()
        let locked = root.appendingPathComponent("locked")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("current"),
            withDestinationURL: root.appendingPathComponent("src")
        )
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("src/up"), withDestinationURL: root)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try "x".write(to: locked.appendingPathComponent("secret.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)

        let entries = FileIndex.scan(root: root)
        let byPath = Dictionary(uniqueKeysWithValues: entries.map { ($0.relativePath, $0) })
        #expect(byPath["current"]?.isDirectory == true, "a linked directory opens as a directory")
        #expect(byPath["src/up"]?.isDirectory == true)
        #expect(!entries.contains { $0.relativePath.hasPrefix("current/") || $0.relativePath.hasPrefix("src/up/") }, "and is never entered")
        #expect(byPath["locked"]?.isDirectory == true)
        #expect(byPath["locked/secret.txt"] == nil)
        #expect(byPath["src/palette/engine.swift"] != nil, "the walk went on past the unreadable directory")
    }

    /// A fake home folder under `Users/me`: the folders macOS guards, a
    /// folder it does not guard, and a project.
    private func makeHome() throws -> (users: URL, home: URL) {
        let users = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-files-home-\(UUID().uuidString)/Users", isDirectory: true)
        let home = users.appendingPathComponent("me", isDirectory: true)
        let files = [
            "Desktop/note.txt", "Documents/report.txt", "Downloads/setup.dmg", "Music/song.mp3",
            "Movies/clip.mov", "Pictures/photo.jpg", "dev/proj/main.swift",
        ]
        for file in files {
            let url = home.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "x".write(to: url, atomically: true, encoding: .utf8)
        }
        return (users, home)
    }

    /// An index of the home folder lists the folders macOS guards and does
    /// not enter them: entering one makes macOS ask for access.
    @Test
    func the_index_lists_the_guarded_home_folders_and_does_not_enter_them() throws {
        let (users, home) = try makeHome()
        defer { try? FileManager.default.removeItem(at: users.deletingLastPathComponent()) }
        let skipping = FileIndex.GuardedFolders(home: home, fullDiskAccess: false)
        let paths = Set(FileIndex.scan(root: home, guarded: skipping).map(\.relativePath))
        for folder in FileIndex.GuardedFolder.allCases.map(\.rawValue) {
            #expect(paths.contains(folder), "\(folder) is listed, so its row opens a shell in it")
            #expect(!paths.contains { $0.hasPrefix("\(folder)/") }, "\(folder) is not entered")
        }
        #expect(paths.contains("dev/proj/main.swift"), "other folders are entered")

        let fromAbove = Set(FileIndex.scan(root: users, guarded: skipping).map(\.relativePath))
        #expect(fromAbove.contains("me/Documents") && !fromAbove.contains("me/Documents/report.txt"), "skipped from above home too")

        // Another path to the same folders, as the firmlink
        // `/System/Volumes/Data/Users/me` is to `/Users/me`.
        let alias = users.deletingLastPathComponent().appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: users)
        let viaAlias = Set(FileIndex.scan(root: alias.appendingPathComponent("me"), guarded: skipping).map(\.relativePath))
        #expect(viaAlias.contains("Documents") && !viaAlias.contains("Documents/report.txt"), "skipped by identity, not by path")

        let unsure = FileIndex.GuardedFolders(home: home, fullDiskAccess: nil)
        #expect(!FileIndex.scan(root: home, guarded: unsure).contains { $0.relativePath == "Documents/report.txt" }, "no evidence skips")
    }

    /// Records each path that a scan asks the file system about.
    private final class PathLog: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        var paths: [String] { lock.withLock { all } }
        func add(_ path: String) {
            lock.withLock { all.append((path as NSString).standardizingPath) }
        }

        var fileSystem: FileIndex.FileSystem {
            let live = FileIndex.FileSystem.live
            return FileIndex.FileSystem(
                names: { self.add($0)
                    return live.names($0)
                },
                values: { self.add($0.path(percentEncoded: false))
                    return live.values($0, $1)
                },
                identity: { self.add($0)
                    return live.identity($0)
                },
                linkDestination: { self.add($0)
                    return live.linkDestination($0)
                },
                isDirectory: { self.add($0)
                    return live.isDirectory($0)
                }
            )
        }
    }

    /// A guarded folder or a media library is listed from its name alone: the
    /// scan asks the file system nothing about it, not even a stat, because
    /// any question can make macOS ask for access (ui-review 0635: the Apple
    /// Music prompt; ui-review 0651: a stat of `~/Movies/TV`). A link under another name that ends in one is a
    /// directory from its text alone. The log of every path the scan asks
    /// about proves it, with Full Disk Access and without.
    @Test
    func the_scan_asks_nothing_about_a_guarded_folder_or_a_media_library() throws {
        let (users, home) = try makeHome()
        defer { try? FileManager.default.removeItem(at: users.deletingLastPathComponent()) }
        let tvLibrary = home.appendingPathComponent("Movies/TV/TV Library.tvlibrary")
        let photos = home.appendingPathComponent("dev/Photos Library.photoslibrary")
        for library in [tvLibrary, photos] {
            try FileManager.default.createDirectory(at: library.appendingPathComponent("database"), withIntermediateDirectories: true)
        }
        let dev = home.appendingPathComponent("dev")
        try FileManager.default.createSymbolicLink(atPath: dev.appendingPathComponent("tunes").path, withDestinationPath: "../Music")
        try FileManager.default.createSymbolicLink(at: dev.appendingPathComponent("shows"), withDestinationURL: tvLibrary)
        try FileManager.default.createSymbolicLink(
            at: dev.appendingPathComponent("hop"),
            withDestinationURL: dev.appendingPathComponent("tunes")
        )

        for fullDiskAccess in [false, true] {
            let guarded = FileIndex.GuardedFolders(home: home, fullDiskAccess: fullDiskAccess)
            let log = PathLog()
            let entries = FileIndex.scan(root: home, guarded: guarded, fileSystem: log.fileSystem)
            let byPath = Dictionary(uniqueKeysWithValues: entries.map { ($0.relativePath, $0) })

            var untouched = ["Music", "Movies", "Pictures"].map { home.appendingPathComponent($0) } + [photos]
            if !fullDiskAccess {
                untouched += ["Desktop", "Documents", "Downloads"].map { home.appendingPathComponent($0) }
            }
            for folder in untouched.map({ ($0.path as NSString).standardizingPath }) {
                let asked = log.paths.filter { $0 == folder || $0.hasPrefix(folder + "/") }
                #expect(asked.isEmpty, "the scan asked about \(asked) (Full Disk Access: \(fullDiskAccess))")
            }
            for folder in ["Music", "Movies", "Pictures"] {
                #expect(byPath[folder]?.isDirectory == true, "\(folder) is listed by name")
            }
            #expect(byPath["dev/Photos Library.photoslibrary"]?.isDirectory == true, "a media library anywhere")
            #expect(byPath["dev/tunes"]?.isDirectory == true && byPath["dev/shows"]?.isDirectory == true)
            #expect(byPath["dev/hop"]?.isDirectory == true, "a link to a link to Music")
            #expect(!byPath.keys.contains { $0.hasPrefix("Movies/") || $0.hasPrefix("Pictures/") }, "media folders are leaves")
        }
    }

    /// An entry with the hidden flag (as `~/Library` has) is skipped like a
    /// dot name.
    @Test
    func an_entry_with_the_hidden_flag_is_skipped() throws {
        let (users, home) = try makeHome()
        defer { try? FileManager.default.removeItem(at: users.deletingLastPathComponent()) }
        var library = home.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: library.appendingPathComponent("Caches"), withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isHidden = true
        try library.setResourceValues(values)
        let paths = FileIndex.scan(root: home).map(\.relativePath)
        #expect(!paths.contains { $0 == "Library" || $0.hasPrefix("Library/") })
        #expect(paths.contains("dev/proj/main.swift"))
    }

    /// With Full Disk Access the index enters the folders it includes, not
    /// the media folders. A project inside a guarded folder is the folder the user asked
    /// for, so its index enters it. A project that touches none of them is
    /// unchanged.
    @Test
    func the_guarded_folders_are_entered_with_full_disk_access_or_as_the_project_root() throws {
        let (users, home) = try makeHome()
        defer { try? FileManager.default.removeItem(at: users.deletingLastPathComponent()) }
        let granted = Set(FileIndex.scan(root: home, guarded: FileIndex.GuardedFolders(home: home, fullDiskAccess: true))
            .map(\.relativePath))
        #expect(granted.contains("Documents/report.txt") && granted.contains("Desktop/note.txt"))
        for (folder, file) in [("Music", "song.mp3"), ("Movies", "clip.mov"), ("Pictures", "photo.jpg")] {
            #expect(granted.contains(folder) && !granted.contains("\(folder)/\(file)"), "Full Disk Access does not prove \(folder)")
        }

        let skipping = FileIndex.GuardedFolders(home: home, fullDiskAccess: false)
        let documents = home.appendingPathComponent("Documents", isDirectory: true)
        #expect(FileIndex.scan(root: documents, guarded: skipping).map(\.relativePath) == ["report.txt"])
        let project = home.appendingPathComponent("dev/proj", isDirectory: true)
        #expect(FileIndex.scan(root: project, guarded: skipping).map(\.relativePath) == ["main.swift"])
    }

    @Test
    func a_partial_path_finds_a_file_and_a_name_prefix_ranks_first() throws {
        let entries = try FileIndex.scan(root: makeTree())
        // One session, as the screen keeps: queries that narrow the last and
        // queries that don't must both see every entry they should.
        let session = SearchSession(index: FileIndex.searchIndex(for: entries))
        func paths(_ query: String, limit: Int = 50) -> [String] {
            FileIndex.matches(entries, session: session, query: query, limit: limit).map(\.entry.relativePath)
        }
        #expect(paths("pal/eng") == ["src/palette/engine.swift"])
        #expect(paths("scope") == ["src/palette/scope.swift"])
        let engine = FileIndex.matches(entries, session: session, query: "eng", limit: 1).first
        #expect(engine?.highlights == [0, 1, 2], "the name's matched characters, for the row's emphasis")
        // "s" starts src and scope.swift's name alike; the shorter title wins
        // the tie, and a name match beats the same match deep in a path.
        #expect(paths("s", limit: 2) == ["src", "src/palette/scope.swift"])
        #expect(paths("", limit: 3) == ["docs", "Makefile", "README.md"], "empty: the top of the tree")
        #expect(paths("zzz").isEmpty)
    }

    /// A tree with a folder of new files and a subfolder of old files, as
    /// the pm folder's `inbox/` (issue 1089).
    private func makeInboxTree() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-files-inbox-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("empty"), withIntermediateDirectories: true)
        let files = [
            "notes.md", "x-long.md", "inbox/2026-12-21-new.md", "inbox/2026-12-21-new-1.png", "inbox2/2026-12-01.md",
            "inbox/resolved/2026-11-06-help.md", "inbox/resolved/2026-11-07-help.md", "inbox/resolved/x.md",
        ]
        for file in files {
            let url = root.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "x".write(to: url, atomically: true, encoding: .utf8)
        }
        return root
    }

    @Test
    func a_query_that_ends_in_a_slash_lists_the_folder_with_its_direct_children_first() throws {
        let entries = try FileIndex.scan(root: makeInboxTree())
        let session = SearchSession(index: FileIndex.searchIndex(for: entries))
        func paths(_ query: String, limit: Int = 50) -> [String] {
            FileIndex.matches(entries, session: session, query: query, limit: limit).map(\.entry.relativePath)
        }
        let inbox = [
            "inbox/2026-12-21-new-1.png", "inbox/2026-12-21-new.md", "inbox/resolved",
            "inbox/resolved/2026-11-06-help.md", "inbox/resolved/2026-11-07-help.md", "inbox/resolved/x.md",
        ]
        #expect(paths("inbox/") == inbox)
        #expect(paths("INBOX/") == inbox, "the folder's name is folded as the engine folds text")
        #expect(paths("inbox/", limit: 2) == Array(inbox.prefix(2)))
        #expect(paths("inbox/resolved/") == Array(inbox.suffix(3)))
        #expect(paths("inbox/resolved") == ["inbox/resolved"], "no slash at the end: a search in inbox")
    }

    @Test
    func text_after_the_slash_searches_the_folder_with_its_direct_children_first() throws {
        let entries = try FileIndex.scan(root: makeInboxTree())
        let session = SearchSession(index: FileIndex.searchIndex(for: entries))
        func paths(_ query: String, limit: Int = 50) -> [String] {
            FileIndex.matches(entries, session: session, query: query, limit: limit).map(\.entry.relativePath)
        }
        let found = [
            "inbox/2026-12-21-new.md", "inbox/2026-12-21-new-1.png",
            "inbox/resolved/2026-11-06-help.md", "inbox/resolved/2026-11-07-help.md",
        ]
        #expect(paths("inbox/2") == found, "not inbox2, whose name only starts with the folder's name")
        #expect(paths("inbox/2", limit: 2) == Array(found.prefix(2)))
        #expect(paths("inbox/2", limit: 3) == Array(found.prefix(3)), "the limit ends in the deeper entries")
        #expect(paths("inbox/x") == ["inbox/resolved/x.md"], "the names in the folder, not the folder's own name in each path")
        let match = FileIndex.matches(entries, session: session, query: "inbox/help", limit: 1).first
        #expect(match?.highlights == [11, 12, 13, 14], "the text after the slash, in the name")
    }

    @Test
    func a_query_whose_folder_part_names_no_folder_is_an_ordinary_search() throws {
        let entries = try FileIndex.scan(root: makeInboxTree())
        let index = FileIndex.searchIndex(for: entries)
        let session = SearchSession(index: index)
        for query in ["inb/2", "notes.md/", "/", "nope/x", "empty/", "empty/x"] {
            let found = FileIndex.matches(entries, session: session, query: query, limit: 50).map(\.entry.relativePath)
            let plain = index.search(SearchQuery(query), limit: 50).map { entries[$0.index].relativePath }
            #expect(found == plain, "\(query)")
        }
    }

    @Test
    func folder_queries_and_plain_queries_share_one_session() throws {
        let entries = try FileIndex.scan(root: makeInboxTree())
        let index = FileIndex.searchIndex(for: entries)
        let session = SearchSession(index: index)
        for query in ["inbo", "inbox/", "inbox", "inbox/2", "inbox/20", "inbox2", "new"] {
            let found = FileIndex.matches(entries, session: session, query: query, limit: 50).map(\.entry.relativePath)
            let fresh = FileIndex.matches(entries, session: SearchSession(index: index), query: query, limit: 50)
                .map(\.entry.relativePath)
            #expect(found == fresh, "\(query)")
        }
    }

    @Test
    func the_shallower_path_wins_a_tie_of_score() throws {
        let entries = try FileIndex.scan(root: makeInboxTree())
        let session = SearchSession(index: FileIndex.searchIndex(for: entries))
        let found = FileIndex.matches(entries, session: session, query: "x", limit: 2).map(\.entry.relativePath)
        // The two names start with x and score the same; the shorter name
        // is deeper, so the depth decides before the length.
        #expect(found == ["x-long.md", "inbox/resolved/x.md"])
    }

    @Test
    func the_screen_indexes_once_shows_rows_with_an_alt_action_and_filters_by_path() async throws {
        let root = try makeTree()
        let context = makeContext(path: root.path(percentEncoded: false))
        let scans = Counter()
        let scope = FilesPaletteScope(scan: { url in
            scans.increment()
            return FileIndex.scan(root: url)
        })
        var redraws = 0
        scope.activate(context: context) { redraws += 1 }
        #expect(scope.loading?.message == "Indexing proj…")
        #expect(scope.sections(for: PaletteQuery(raw: ""), context: context).isEmpty)
        for _ in 0 ..< 100 where scope.loading != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(scope.loading == nil)
        #expect(scans.value == 1)
        #expect(redraws == 2)

        let all = scope.sections(for: PaletteQuery(raw: ""), context: context).flatMap(\.items)
        #expect(all.map(\.title) == [
            "docs",
            "Makefile",
            "README.md",
            "src",
            "guide.md",
            "main.swift",
            "palette",
            "engine.swift",
            "scope.swift",
        ])
        #expect(all.map(\.subtitle) == [nil, nil, nil, nil, "docs", "src", "src", "src/palette", "src/palette"])
        #expect(all.map(\.icon) == ["folder", "doc", "doc", "folder", "doc", "doc", "folder", "doc", "doc"])
        // A Markdown file is a text file like any other (issue 1039).
        #expect(all.map(\.alt?.title) == [
            "Open with Default App",
            "Open with Default App",
            "Open with Default App",
            "Open with Default App",
            "Open with Default App",
            "Open with Default App",
            "Open with Default App",
            "Open with Default App",
            "Open with Default App",
        ])
        #expect(all.allSatisfy { $0.opensScope == nil })

        let engine = scope.sections(for: PaletteQuery(raw: "pal/eng"), context: context).flatMap(\.items)
        #expect(engine.map(\.title) == ["engine.swift"])
        #expect(scans.value == 1, "keystrokes filter the index; nothing is scanned again")

        scope.activate(context: context) { redraws += 1 }
        #expect(scans.value == 1, "told again on top of the stack, nothing restarts")
    }

    /// A deleted project folder shows one notice with its path, with no
    /// Retry and no scan: an empty list would give no reason.
    @Test
    func a_deleted_project_folder_shows_the_notice_and_does_not_scan() throws {
        let root = try makeTree()
        try FileManager.default.removeItem(at: root)
        let context = makeContext(path: root.path(percentEncoded: false))
        let scans = Counter()
        let scope = FilesPaletteScope(scan: { _ in
            scans.increment()
            return []
        })
        var redraws = 0
        scope.activate(context: context) { redraws += 1 }
        let stored = try #require(context.projectStore.projects.first).path
        #expect(!stored.hasSuffix("/"))
        let path = ProjectPath.homeContracted(stored)
        #expect(scope.failure == PaletteFailure(title: "The folder of this project is gone: \(path)", retryable: false))
        #expect(scope.loading == nil)
        #expect(scope.sections(for: PaletteQuery(raw: ""), context: context).isEmpty)
        #expect(redraws == 1)
        #expect(scans.value == 0)
    }

    /// A file where the folder was is the same notice.
    @Test
    func a_file_in_place_of_the_project_folder_shows_the_notice() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("macterm-files-file-\(UUID().uuidString)")
        try "x".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let project = Project(name: "proj", path: file.path, sortOrder: 0)
        #expect(FilesPaletteScope.folderFailure(of: project)?.title == "The folder of this project is gone: \(file.path)")
    }

    /// An empty folder that exists is a list with no rows and no notice,
    /// and a project with no folder (design 013) is not a gone folder.
    @Test
    func an_empty_folder_and_a_project_with_no_folder_get_no_notice() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-files-empty-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let context = makeContext(path: root.path(percentEncoded: false))
        let scope = FilesPaletteScope()
        scope.activate(context: context) {}
        for _ in 0 ..< 100 where scope.loading != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(scope.loading == nil)
        #expect(scope.failure == nil)
        #expect(scope.sections(for: PaletteQuery(raw: ""), context: context).isEmpty)
        #expect(PaletteNotice
            .resolve(failure: scope.failure, loading: scope.loading, hasRows: false, isInput: false, queryIsEmpty: true) == nil)

        #expect(FilesPaletteScope.folderFailure(of: Project(name: "group", path: "", sortOrder: 0)) == nil)
        #expect(FilesPaletteScope.folderFailure(of: Project(name: "proj", path: root.path, sortOrder: 0)) == nil)
    }

    /// Return opens eligible text in the editor and any other file with its
    /// default app: the test of "text files open in Macterm", by the name.
    /// `ts` is MPEG-2 video to macOS, and Info.plist claims it as text.
    @Test(arguments: [
        ("clip.mp4", false, true),
        ("shot.png", false, true),
        ("paper.pdf", false, true),
        ("page.html", false, true),
        ("main.swift", false, false),
        ("index.ts", false, false),
        ("main.go", false, false),
        ("README.md", false, false),
        ("notes.txt", false, false),
        ("data.json", false, false),
        ("file.xyzzy", false, false),
        ("Makefile", false, false),
        (".env", false, false),
        ("src", true, false),
        ("Tool.app", true, false),
    ])
    func return_opens_a_file_that_is_not_text_with_its_default_app(name: String, isDirectory: Bool, defaultApp: Bool) {
        let url = URL(fileURLWithPath: "/tmp/proj").appendingPathComponent(name, isDirectory: isDirectory)
        #expect(FilesPaletteActions.opensWithDefaultApp(url, isDirectory: isDirectory) == defaultApp)
    }

    /// A row that Return opens with the default app has no ⌥ action: the
    /// default app is already its action.
    @Test
    func a_file_that_is_not_text_has_no_alt_action() async throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        try "x".write(to: root.appendingPathComponent("clip.mp4"), atomically: true, encoding: .utf8)
        let context = makeContext(path: root.path(percentEncoded: false))
        let scope = FilesPaletteScope()
        scope.activate(context: context) {}
        for _ in 0 ..< 100 where scope.loading != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let rows = scope.sections(for: PaletteQuery(raw: ""), context: context).flatMap(\.items)
        let clip = try #require(rows.first { $0.title == "clip.mp4" })
        let readme = try #require(rows.first { $0.title == "README.md" })
        let src = try #require(rows.first { $0.title == "src" })
        #expect(clip.alt == nil)
        #expect(readme.alt?.title == "Open with Default App")
        #expect(src.alt?.title == "Open with Default App")
    }

    /// Return on a Markdown file in Files follows
    /// `Preferences.previewMarkdownFiles` (issue 1079): a Markdown pane with the setting on, the editor with
    /// it off.
    @Test(arguments: [true, false])
    func a_markdown_pick_follows_preview_markdown_files(preview: Bool) throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let context = makeContext(path: root.path)
        let state = context.appState
        state.previewsMarkdownFiles = { preview }
        let project = try #require(context.projectStore.projects.first)
        let before = try #require(state.focusedPane(for: project.id))

        let readme = root.appendingPathComponent("README.md")
        let path = ProjectPath.normalizedForStorage(readme.path(percentEncoded: false))
        FilesPaletteActions.open(readme, isDirectory: false, project: project, appState: state, projects: context.projectStore.projects)

        let pane = try #require(state.focusedPane(for: project.id))
        #expect(pane.id != before.id)
        if preview {
            #expect(pane.markdownFile == path)
            #expect(pane.env == nil)
        } else {
            #expect(pane.markdownFile == nil)
            #expect(pane.env == [TextFileEditor.fileVariable: path])
        }
    }

    /// With no pane to split beside, a directory still opens where it was
    /// picked — a new tab in it, not one at the project root.
    @Test
    func a_directory_pick_with_no_open_pane_opens_a_tab_in_that_directory() throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let context = makeContext(path: root.path)
        let state = context.appState
        let project = try #require(context.projectStore.projects.first)
        for tab in state.model.tabs(of: project.id) {
            state.writer.tabClose(tab.id)
        }
        #expect(state.focusedPane(for: project.id) == nil)

        let src = root.appendingPathComponent("src", isDirectory: true)
        FilesPaletteActions.openInSplit(src, isDirectory: true, project: project, appState: state, projects: context.projectStore.projects)
        let pane = try #require(state.focusedPane(for: project.id))
        #expect(pane.projectPath == ProjectPath.normalizedForStorage(src.path(percentEncoded: false)))
        #expect(pane.start == nil)
    }

    @Test
    func files_is_a_palettes_command_unavailable_for_a_remote_project() {
        let local = makeContext(path: "/tmp")
        let ctx = AppCommandContext(appState: local.appState, projectStore: local.projectStore)
        #expect(AppCommand.files.category == .palettes)
        #expect(AppCommand.files.paletteScope == .files)
        #expect(AppCommand.files.hotkeyAction == .files)
        #expect(HotkeyAction.files.defaultShortcut == "none")
        #expect(AppCommand.files.action(in: ctx) != nil)
        #expect(AppCommand.files.unavailableNotice(in: ctx) == nil)

        let remote = makeContext(path: "", remote: true)
        let remoteCtx = AppCommandContext(appState: remote.appState, projectStore: remote.projectStore)
        #expect(AppCommand.files.action(in: remoteCtx) == nil)
        #expect(AppCommand.files.unavailableNotice(in: remoteCtx) == "The Files screen is not available for remote projects")
        #expect(AppCommand.files.paletteDisabledHint(in: remoteCtx) == "The Files screen is not available for remote projects")
        #expect(PaletteScopeID.files.pill.title == "Files")
        #expect(CommandSource().emptyItems(context: local)?.first { $0.title == "Files" }?.opensScope == .files)
    }

    /// A project with no folder (design 013) has no Files screen: the
    /// command is muted with the reason, and a screen opened anyway never
    /// scans. An empty path as a file URL is the app's working directory.
    @Test
    func a_project_with_no_folder_has_no_files_screen_and_never_scans() {
        let context = makeContext(path: "")
        let ctx = AppCommandContext(appState: context.appState, projectStore: context.projectStore)
        let reason = "The Files screen is not available for a project with no folder"
        #expect(AppCommand.files.action(in: ctx) == nil)
        #expect(AppCommand.files.unavailableNotice(in: ctx) == reason)
        #expect(AppCommand.files.paletteDisabledHint(in: ctx) == reason)

        let scans = Counter()
        let scope = FilesPaletteScope(scan: { _ in
            scans.increment()
            return []
        })
        scope.activate(context: context) {}
        #expect(scope.failure?.title == "No local project to search")
        #expect(scope.loading == nil)
        #expect(scope.sections(for: PaletteQuery(raw: ""), context: context).isEmpty)
        #expect(scans.value == 0)
    }
}
