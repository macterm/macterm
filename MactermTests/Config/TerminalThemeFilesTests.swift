import Foundation
@testable import Macterm
import Testing

@MainActor
struct TerminalThemeFilesTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("theme-files-\(UUID().uuidString)")

    private func files(_ themes: [String: String]) throws -> TerminalThemeFiles {
        let folder = root.appendingPathComponent("own", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text) in themes {
            try Data(text.utf8).write(to: folder.appendingPathComponent(name))
        }
        return TerminalThemeFiles(directories: [folder.path], copies: root.appendingPathComponent("copies", isDirectory: true))
    }

    /// A theme file can come from a site, so libghostty must never see a key
    /// such as `command`.
    @Test
    func the_copy_has_the_color_lines_only() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try files(["Mine": "background = #102030\ncommand = /bin/evil\npalette = 1=#ff0000\nconfig-file = other\n"])
        let path = try #require(files.path(of: "Mine"))
        #expect(path.hasPrefix("/"))
        let text = try String(contentsOfFile: path, encoding: .utf8)
        #expect(text.contains("background = #102030"))
        #expect(text.contains("palette = 1=#ff0000"))
        #expect(!text.contains("command"))
        #expect(!text.contains("config-file"))
    }

    @Test
    func a_changed_theme_file_changes_the_copy_and_keeps_its_path() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let path = try files(["Mine": "background = #102030\n"]).path(of: "Mine")
        let changed = try files(["Mine": "background = #405060\n"])
        #expect(changed.path(of: "Mine") == path)
        #expect(try String(contentsOfFile: #require(path), encoding: .utf8).contains("#405060"))
    }

    /// A settings file names a theme, never a file somewhere else.
    @Test(arguments: ["../own/Mine", "/not/here", ".hidden", "Not Here", ""])
    func a_name_that_is_not_a_theme_has_no_file(name: String) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try files(["Mine": "background = #102030\n", ".hidden": ""]).path(of: name) == nil)
    }

    @Test
    func a_theme_with_no_file_shows_the_theme_of_macterm_and_never_its_name() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var settings = TerminalSettings.defaults
        settings.lightTheme = "Mine"
        settings.darkTheme = "Not Here"
        var files = try files(["Mine": "background = #102030\n"])
        files.bundled = "/bundled"
        let shown = settings.withThemeFiles(files)
        #expect(shown.lightTheme.hasSuffix("/copies/Mine"))
        #expect(shown.darkTheme == "/bundled/eyesclosed")
    }

    /// A build before `settings.yaml` could store a path.
    @Test
    func a_stored_path_gives_a_copy_with_the_color_lines() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try files(["Mine": "background = #102030\ncommand = /bin/evil\n"])
        let path = try #require(files.path(of: root.appendingPathComponent("own/Mine").path))
        #expect(path.hasPrefix(root.appendingPathComponent("copies").path))
        #expect(try String(contentsOfFile: path, encoding: .utf8) == "background = #102030\n")
    }
}
