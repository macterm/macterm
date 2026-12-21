import Foundation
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
        var includes: [String] = []
        let text = "config-file = ~/x.ghostty\nconfig-file = ?\nconfig-file = ?\"../y z\""
        GhosttyConfigSource.addIncludes(of: text, in: "/c/d/root", to: &includes)
        #expect(includes == [(home as NSString).appendingPathComponent("x.ghostty"), "/c/d/../y z"])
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
