import Foundation
import GhosttyKit
@testable import Macterm
import Testing

struct GhosttyConfigSourceTests {
    private let appSupport = "/Library/Application Support/com.mitchellh.ghostty"
    private let xdg = "/xdg/ghostty"

    @Test
    func automatic_paths_match_ghostty_root_file_load_order() {
        let source = GhosttyConfigSource(
            selection: .automatic,
            applicationSupportConfigDirectory: appSupport,
            xdgConfigDirectory: xdg
        )

        #expect(source.pathsForRawInspection == [
            "/xdg/ghostty/config",
            "/xdg/ghostty/config.ghostty",
            "/Library/Application Support/com.mitchellh.ghostty/config",
            "/Library/Application Support/com.mitchellh.ghostty/config.ghostty",
        ])
    }

    @Test
    func automatic_loading_delegates_to_libghostty_seam() {
        let source = GhosttyConfigSource(
            selection: .automatic,
            applicationSupportConfigDirectory: appSupport,
            xdgConfigDirectory: xdg
        )
        var defaultLoadCount = 0
        var customPaths: [String] = []

        let missing = source.load(
            loadDefaultFiles: { defaultLoadCount += 1 },
            loadCustomFile: {
                customPaths.append($0)
                return true
            }
        )

        #expect(missing.isEmpty)
        #expect(defaultLoadCount == 1)
        #expect(customPaths.isEmpty)
    }

    @Test
    func raw_text_merges_readable_files_in_load_order() {
        let source = GhosttyConfigSource(
            selection: .automatic,
            applicationSupportConfigDirectory: appSupport,
            xdgConfigDirectory: xdg
        )
        let textByPath = [
            "/xdg/ghostty/config": "theme = xdg-legacy",
            "/xdg/ghostty/config.ghostty": "theme = xdg-current",
            "/Library/Application Support/com.mitchellh.ghostty/config.ghostty": "theme = app-current",
        ]

        let text = source.mergedText { path in
            guard let text = textByPath[path] else { throw CocoaError(.fileNoSuchFile) }
            return text
        }

        #expect(text == "theme = xdg-legacy\ntheme = xdg-current\ntheme = app-current")
    }

    @Test
    func custom_files_load_after_defaults_and_report_every_missing_path() {
        let source = GhosttyConfigSource(
            selection: GhosttyConfigSelection(
                loadsDefaultFiles: true,
                customPaths: ["/custom/first.ghostty", "/custom/second.ghostty"]
            ),
            applicationSupportConfigDirectory: appSupport,
            xdgConfigDirectory: xdg
        )
        var defaultLoadCount = 0
        var loadedPaths: [String] = []

        let missing = source.load(
            loadDefaultFiles: { defaultLoadCount += 1 },
            loadCustomFile: { path in
                loadedPaths.append(path)
                return false
            }
        )

        #expect(defaultLoadCount == 1)
        #expect(loadedPaths == ["/custom/first.ghostty", "/custom/second.ghostty"])
        #expect(missing == loadedPaths)
        #expect(source.pathsForRawInspection == [
            "/xdg/ghostty/config",
            "/xdg/ghostty/config.ghostty",
            "/Library/Application Support/com.mitchellh.ghostty/config",
            "/Library/Application Support/com.mitchellh.ghostty/config.ghostty",
            "/custom/first.ghostty",
            "/custom/second.ghostty",
        ])
    }

    @Test
    func custom_files_load_without_defaults_when_the_default_layer_is_disabled() {
        let source = GhosttyConfigSource(
            selection: GhosttyConfigSelection(
                loadsDefaultFiles: false,
                customPaths: ["/custom/first.ghostty", "/custom/second.ghostty"]
            ),
            applicationSupportConfigDirectory: appSupport,
            xdgConfigDirectory: xdg
        )
        var defaultLoadCount = 0
        var loadedPaths: [String] = []

        let missing = source.load(
            loadDefaultFiles: { defaultLoadCount += 1 },
            loadCustomFile: { path in
                loadedPaths.append(path)
                return false
            }
        )

        #expect(defaultLoadCount == 0)
        #expect(loadedPaths == ["/custom/first.ghostty", "/custom/second.ghostty"])
        #expect(missing == loadedPaths)
        #expect(source.pathsForRawInspection == loadedPaths)
    }

    /// How `~/.config/macterm/config.ghostty` joins the list at first launch:
    /// appended last, so it loads after everything else, and never twice —
    /// a `~` path and its expansion are the same file.
    @Test
    func adding_a_custom_path_appends_it_once() {
        let home = NSHomeDirectory()
        let added = GhosttyConfigSelection(loadsDefaultFiles: false, customPaths: ["/custom/first.ghostty"])
            .adding(customPath: "~/.config/macterm/config.ghostty")
        #expect(added == GhosttyConfigSelection(
            loadsDefaultFiles: false,
            customPaths: ["/custom/first.ghostty", "~/.config/macterm/config.ghostty"]
        ))
        #expect(added.adding(customPath: "~/.config/macterm/config.ghostty") == added)
        #expect(added.adding(customPath: home + "/.config/macterm/config.ghostty") == added)
        #expect(GhosttyConfigSelection.automatic.adding(customPath: "/a.ghostty").customPaths == ["/a.ghostty"])
    }

    @Test
    func disabled_loading_has_no_paths_or_callbacks() {
        let source = GhosttyConfigSource(
            selection: .disabled,
            applicationSupportConfigDirectory: appSupport,
            xdgConfigDirectory: xdg
        )
        var callbackCount = 0

        let missing = source.load(
            loadDefaultFiles: { callbackCount += 1 },
            loadCustomFile: { _ in
                callbackCount += 1
                return true
            }
        )

        #expect(missing.isEmpty)
        #expect(callbackCount == 0)
        #expect(source.pathsForRawInspection.isEmpty)
        #expect(source.mergedText(read: { _ in "unexpected" }) == nil)
    }

    @Test
    func default_locations_report_checked_and_resolved_paths_in_load_order() {
        let locations = GhosttyConfigSource.defaultFileLocations(
            applicationSupportConfigDirectory: appSupport,
            xdgConfigDirectory: xdg,
            resolveRegularFile: { path in
                if path == "/xdg/ghostty/config.ghostty" {
                    return "/dotfiles/config.ghostty"
                }
                if path == "/Library/Application Support/com.mitchellh.ghostty/config" {
                    return path
                }
                return nil
            }
        )

        #expect(locations == [
            .init(searchedPath: "/xdg/ghostty/config", resolvedPath: nil),
            .init(searchedPath: "/xdg/ghostty/config.ghostty", resolvedPath: "/dotfiles/config.ghostty"),
            .init(
                searchedPath: "/Library/Application Support/com.mitchellh.ghostty/config",
                resolvedPath: "/Library/Application Support/com.mitchellh.ghostty/config"
            ),
            .init(
                searchedPath: "/Library/Application Support/com.mitchellh.ghostty/config.ghostty",
                resolvedPath: nil
            ),
        ])
    }

    @Test
    func symlinked_default_paths_show_the_target_but_load_through_the_original_path() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-ghostty-config-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let xdgDirectory = root.appendingPathComponent("xdg", isDirectory: true)
        let appSupportDirectory = root.appendingPathComponent("app-support", isDirectory: true)
        let target = root.appendingPathComponent("dotfiles/config.ghostty")
        let link = xdgDirectory.appendingPathComponent("config.ghostty")
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(at: xdgDirectory, withIntermediateDirectories: true)
        try "theme = test".write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let locations = GhosttyConfigSource.defaultFileLocations(
            applicationSupportConfigDirectory: appSupportDirectory.path,
            xdgConfigDirectory: xdgDirectory.path
        )

        let current = try #require(locations.first { $0.searchedPath == link.path })
        #expect(current.resolvedPath == target.resolvingSymlinksInPath().path)
        let source = GhosttyConfigSource(
            selection: .automatic,
            applicationSupportConfigDirectory: appSupportDirectory.path,
            xdgConfigDirectory: xdgDirectory.path
        )
        #expect(source.pathsForRawInspection.contains(link.path))
        #expect(source.mergedText() == "theme = test")

        var loadedPaths: [String] = []
        let customSource = GhosttyConfigSource(
            selection: GhosttyConfigSelection(loadsDefaultFiles: false, customPaths: [link.path]),
            applicationSupportConfigDirectory: appSupportDirectory.path,
            xdgConfigDirectory: xdgDirectory.path
        )
        let missing = customSource.load(
            loadDefaultFiles: {},
            loadCustomFile: { path in
                loadedPaths.append(path)
                return (try? String(contentsOfFile: path, encoding: .utf8)) == "theme = test"
            }
        )
        #expect(loadedPaths == [link.path])
        #expect(missing.isEmpty)
    }

    // MARK: - Includes (1105)

    private func text(of source: GhosttyConfigSource, files: [String: String]) -> String? {
        source.mergedText { path in
            guard let text = files[path] else { throw CocoaError(.fileNoSuchFile) }
            return text
        }
    }

    /// The includes of every root file load after the last root file, in
    /// order, and an include adds its own includes at the end.
    @Test
    func includes_load_after_every_root_file_in_libghosttys_order() {
        let source = GhosttyConfigSource(
            selection: GhosttyConfigSelection(loadsDefaultFiles: true, customPaths: ["/custom/macterm.ghostty"]),
            applicationSupportConfigDirectory: appSupport,
            xdgConfigDirectory: xdg
        )
        let files = [
            "/xdg/ghostty/config.ghostty": "font-size = 1\nconfig-file = fonts.ghostty\nconfig-file = ?\"/abs/colors\"",
            "/custom/macterm.ghostty": "font-size = 2\nconfig-file = ?missing",
            "/xdg/ghostty/fonts.ghostty": "font-size = 3\nconfig-file = nested/more",
            "/abs/colors": "font-size = 4",
            "/xdg/ghostty/nested/more": "font-size = 5",
        ]
        let merged = text(of: source, files: files)
        #expect(merged.map { GhosttyConfigText.values(of: "font-size", inConfigText: $0) } == ["1", "2", "3", "4", "5"])
    }

    /// Each file loads one time, so a cycle ends.
    @Test
    func an_include_cycle_loads_each_file_once() {
        let source = GhosttyConfigSource(
            selection: GhosttyConfigSelection(loadsDefaultFiles: false, customPaths: ["/c/root"]),
            applicationSupportConfigDirectory: appSupport,
            xdgConfigDirectory: xdg
        )
        let files = [
            "/c/root": "font-size = 1\nconfig-file = a",
            "/c/a": "font-size = 2\nconfig-file = /c/root\nconfig-file = a",
        ]
        #expect(text(of: source, files: files) ==
            "font-size = 1\nconfig-file = a\nfont-size = 2\nconfig-file = /c/root\nconfig-file = a\nfont-size = 1\nconfig-file = a")
    }

    /// An empty value clears the list, as in libghostty: an entry before it
    /// does not load.
    @Test
    func an_empty_config_file_value_clears_the_list() {
        let source = GhosttyConfigSource(
            selection: GhosttyConfigSelection(loadsDefaultFiles: false, customPaths: ["/c/first", "/c/second"]),
            applicationSupportConfigDirectory: appSupport,
            xdgConfigDirectory: xdg
        )
        let files = [
            "/c/first": "config-file = dropped",
            "/c/second": "config-file =\nconfig-file = kept",
            "/c/dropped": "font-size = 1",
            "/c/kept": "font-size = 2",
        ]
        let merged = text(of: source, files: files)
        #expect(merged.map { GhosttyConfigText.values(of: "font-size", inConfigText: $0) } == ["2"])
    }

    /// `~/` starts at `$HOME`. A value that is empty after its `?` is not a
    /// clear: libghostty ignores it. `?` comes before the quotes.
    @Test
    func a_tilde_include_starts_at_the_home_directory() throws {
        let home = try #require(ProcessInfo.processInfo.environment["HOME"])
        var includes: [GhosttyConfigSource.Include] = []
        let text = "config-file = ~/x.ghostty\nconfig-file = ?\nconfig-file = ?\"../y z\""
        GhosttyConfigSource.addIncludes(of: text, in: "/c/d/root", to: &includes)
        #expect(includes == [
            .init(path: (home as NSString).appendingPathComponent("x.ghostty"), isOptional: false),
            .init(path: "/c/y z", isOptional: true),
        ])
    }

    /// A clear in an include stops the loading: the entries after it go
    /// in below the index that loads next.
    @Test
    func a_clear_in_an_include_stops_the_loading() {
        let source = GhosttyConfigSource(
            selection: GhosttyConfigSelection(loadsDefaultFiles: false, customPaths: ["/c/root"]),
            applicationSupportConfigDirectory: appSupport,
            xdgConfigDirectory: xdg
        )
        let files = [
            "/c/root": "config-file = a\nconfig-file = b",
            "/c/a": "font-size = 1\nconfig-file =\nconfig-file = c",
            "/c/b": "font-size = 2",
            "/c/c": "font-size = 3",
        ]
        let merged = text(of: source, files: files)
        #expect(merged.map { GhosttyConfigText.values(of: "font-size", inConfigText: $0) } == ["1"])
    }
}

/// `GhosttyConfigSource.mergedText` is a copy in Swift of libghostty's
/// `loadRecursiveFiles`. Each test loads a tree of real files through both
/// and compares the order that the files load in, so a change of libghostty
/// fails here.
@MainActor
struct GhosttyConfigSourceIncludesTests {
    /// The names of `files` are paths under the test's directory.
    struct Tree: CustomTestStringConvertible {
        let testDescription: String
        var roots = ["root"]
        /// In a text, `DIR` is the directory of the test, and `HOMEDIR` is
        /// its path from the home directory.
        let files: [String: String]
        /// Link to target, both under the test's directory.
        var links: [String: String] = [:]
        /// The files that load, each at its last load.
        let order: [String]
    }

    nonisolated static let trees = [
        Tree(
            testDescription: "the includes of every root load after the last root",
            roots: ["one/root", "two/root"],
            files: [
                "one/root": "config-file = a\nconfig-file = ?\"b c\"",
                "two/root": "config-file = ?missing\nconfig-file = a",
                "one/a": "config-file = nested/d",
                "one/b c": "",
                "one/nested/d": "config-file = e",
                "one/nested/e": "",
                "two/a": "",
            ],
            order: ["one/root", "two/root", "one/a", "one/b c", "two/a", "one/nested/d", "one/nested/e"]
        ),
        Tree(
            testDescription: "a cycle loads each file one time",
            files: [
                "root": "config-file = a\nconfig-file = b",
                "a": "config-file = b\nconfig-file = root\nconfig-file = a",
                "b": "config-file = a",
            ],
            order: ["a", "b", "root"]
        ),
        Tree(
            testDescription: "a clear in a root drops the entries before it",
            roots: ["root", "second"],
            files: [
                "root": "config-file = a",
                "second": "config-file = b\nconfig-file =\nconfig-file = c",
                "a": "", "b": "", "c": "",
            ],
            order: ["root", "second", "c"]
        ),
        Tree(
            testDescription: "a clear in the first include skips one entry after it",
            files: [
                "root": "config-file = a\nconfig-file = b",
                "a": "config-file = \"\"\nconfig-file = c\nconfig-file = d",
                "b": "", "c": "", "d": "",
            ],
            order: ["root", "a", "d"]
        ),
        Tree(
            testDescription: "only an empty value is a clear",
            files: [
                "root": "config-file = a\nconfig-file = ?\nconfig-file = ?\"\"\nconfig-file\n# config-file =\nconfig-file = \"?b\"",
                "a": "", "b": "",
            ],
            order: ["root", "a", "b"]
        ),
        Tree(
            testDescription: "two spellings of a relative path are one file",
            files: [
                "root": "config-file = a\nconfig-file = sub/b\nconfig-file = ./sub/../a",
                "sub/b": "config-file = ../a",
                "a": "",
            ],
            order: ["root", "a", "sub/b"]
        ),
        Tree(
            testDescription: "an absolute path keeps its spelling",
            files: [
                "root": "config-file = DIR/a\nconfig-file = b\nconfig-file = DIR/./a",
                "a": "", "b": "",
            ],
            order: ["root", "b", "a"]
        ),
        Tree(
            testDescription: "a relative path in a linked include starts at the folder of the target",
            files: [
                "root": "config-file = linked",
                "dotfiles/real": "config-file = more",
                "dotfiles/more": "", "more": "",
            ],
            links: ["linked": "dotfiles/real"],
            order: ["root", "dotfiles/real", "dotfiles/more"]
        ),
        Tree(
            testDescription: "a relative path in a linked root starts at the folder of the link",
            roots: ["linked"],
            files: ["dotfiles/real": "config-file = more", "dotfiles/more": "", "more": ""],
            links: ["linked": "dotfiles/real"],
            order: ["dotfiles/real", "more"]
        ),
        Tree(
            testDescription: "a path from the home directory keeps its spelling, and a folder does not load",
            files: [
                "root": "config-file = sub\nconfig-file = ~/HOMEDIR/sub/a\nconfig-file = b\nconfig-file = ~//HOMEDIR/sub/a",
                "sub/a": "", "b": "",
            ],
            order: ["root", "b", "sub/a"]
        ),
        Tree(
            testDescription: "a relative path goes up from a missing folder, and not from a file",
            files: [
                "root": "config-file = gone/../a\nconfig-file = a/../b\nconfig-file = DIR/a/../b\nconfig-file = c",
                "a": "", "b": "", "c": "",
            ],
            order: ["root", "a", "c"]
        ),
        Tree(
            testDescription: "a root that is missing or a folder does not stop the others",
            roots: ["gone", "sub", "root"],
            files: ["root": "config-file = sub/a", "sub/a": ""],
            order: ["root", "sub/a"]
        ),
        Tree(
            testDescription: "Windows line ends and a byte order mark",
            files: [
                "root": "\u{FEFF}config-file = a\r\nconfig-file = b\r\n",
                "a": "\u{FEFF}config-file = c\r\n", "b": "", "c": "",
            ],
            order: ["root", "a", "b", "c"]
        ),
    ]

    @Test(arguments: trees)
    func mergedTextLoadsTheFilesThatLibghosttyLoadsInTheSameOrder(tree: Tree) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-includes-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let names = tree.files.keys.sorted()
        for (index, name) in names.enumerated() {
            try write(Data(text(of: name, at: index, in: tree, directory: directory).utf8), to: name, in: directory)
        }
        for (link, target) in tree.links {
            try FileManager.default.createSymbolicLink(
                at: directory.appendingPathComponent(link),
                withDestinationURL: directory.appendingPathComponent(target)
            )
        }

        let source = source(roots: tree.roots, in: directory)
        #expect(try libghosttyOrder(source, names: names) == tree.order)
        #expect(mergedOrder(source) == tree.order)
    }

    /// libghostty reads bytes: a comment that is not UTF-8 does not hide the
    /// file.
    @Test
    func aFileThatIsNotUTF8Loads() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-includes-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let text = Data("# caf".utf8) + [0xE9] + Data("\n\(Self.marker(name: "root", index: 0, count: 1))".utf8)
        try write(text, to: "root", in: directory)

        let source = source(roots: ["root"], in: directory)
        #expect(try libghosttyOrder(source, names: ["root"]) == ["root"])
        #expect(mergedOrder(source) == ["root"])
    }

    private func source(roots: [String], in directory: URL) -> GhosttyConfigSource {
        GhosttyConfigSource(selection: GhosttyConfigSelection(
            loadsDefaultFiles: false,
            customPaths: roots.map { directory.appendingPathComponent($0).path }
        ))
    }

    private func write(_ data: Data, to name: String, in directory: URL) throws {
        let url = directory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    private func text(of name: String, at index: Int, in tree: Tree, directory: URL) -> String {
        // The way from the home directory up to `/`, then down to the test's.
        let home = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
        let up = String(repeating: "../", count: URL(fileURLWithPath: home).pathComponents.count - 1)
        let includes = (tree.files[name] ?? "")
            .replacingOccurrences(of: "HOMEDIR", with: up + directory.path.dropFirst())
            .replacingOccurrences(of: "DIR", with: directory.path)
        return includes + "\n" + Self.marker(name: name, index: index, count: tree.files.count)
    }

    /// The lines that show the load order. `mergedOrder` reads the names from
    /// `title`. libghostty's API gives only the last value of a key, so
    /// each pair of files has one palette entry that both set: the file that
    /// loads later wins it. The entry of a file with itself says that it
    /// loaded.
    private static func marker(name: String, index: Int, count: Int) -> String {
        let entries = (0 ..< count).map { other in
            "palette = \(entry(index, other))=\(String(format: "#ab00%02x", index))"
        }
        return (["title = \(name)"] + entries).joined(separator: "\n") + "\n"
    }

    private static func entry(_ a: Int, _ b: Int) -> Int {
        min(a, b) * 16 + max(a, b)
    }

    private func libghosttyOrder(_ source: GhosttyConfigSource, names: [String]) throws -> [String] {
        let config = try #require(ghostty_config_new())
        defer { ghostty_config_free(config) }
        _ = source.load(loadDefaultFiles: {}, loadCustomFile: {
            ghostty_config_load_file(config, $0)
            return true
        })
        ghostty_config_load_recursive_files(config)
        ghostty_config_finalize(config)

        var palette = ghostty_config_palette_s()
        try #require(ghostty_config_get(config, &palette, "palette", UInt("palette".utf8.count)))
        let colors = withUnsafeBytes(of: palette.colors) { Array($0.bindMemory(to: ghostty_config_color_s.self)) }
        func wins(_ file: Int, over other: Int) -> Bool {
            let color = colors[Self.entry(file, other)]
            return color.r == 0xAB && color.g == 0 && Int(color.b) == file
        }
        let loaded = names.indices.filter { wins($0, over: $0) }
        return loaded.sorted { wins($1, over: $0) }.map { names[$0] }
    }

    /// The names in the text, each at its last place.
    private func mergedOrder(_ source: GhosttyConfigSource) -> [String] {
        let titles = GhosttyConfigText.values(of: "title", inConfigText: source.mergedText() ?? "")
        return titles.enumerated().filter { !titles[($0.offset + 1)...].contains($0.element) }.map(\.element)
    }
}
