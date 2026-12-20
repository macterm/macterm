import Foundation
@testable import Macterm
import Testing

@MainActor
struct TerminalThemeCatalogTests {
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("macterm-themes-\(UUID().uuidString)", isDirectory: true)

    private func folder(_ name: String, _ files: [String: String]) throws -> String {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for (file, text) in files {
            try text.write(to: url.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        return url.path
    }

    @Test
    func a_theme_is_light_by_its_background() {
        #expect(TerminalThemeCatalog.isLight(themeText: "background = #fdf6e3\nforeground = #111111\n"))
        #expect(!TerminalThemeCatalog.isLight(themeText: "background = #111214\n"))
        // No background: ghostty's default background, which is dark.
        #expect(!TerminalThemeCatalog.isLight(themeText: "foreground = #ffffff\n"))
        #expect(!TerminalThemeCatalog.isLight(themeText: "background = nonsense\n"))
    }

    /// The user's folder comes first in libghostty's search, so its file
    /// wins for a name that is in both folders.
    @Test
    func a_name_in_both_folders_is_the_users() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let user = try folder("user", ["Shared": "background = #ffffff\n", "Mine": "background = #000000\n"])
        let bundle = try folder("bundle", ["Shared": "background = #000000\n", "alpha": "background = #eeeeee\n"])
        let catalog = TerminalThemeCatalog.load(directories: [user, bundle, root.appendingPathComponent("none").path])
        #expect(catalog.themes == [
            .init(name: "alpha", isLight: true),
            .init(name: "Mine", isLight: false),
            .init(name: "Shared", isLight: true),
        ])
    }

    /// A name that cannot be written in the `theme` pair is not listed.
    @Test
    func a_name_with_a_comma_is_not_listed() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let user = try folder("user", ["A, B": "background = #ffffff\n", "C: D": "background = #000000\n"])
        #expect(TerminalThemeCatalog.load(directories: [user]).themes.map(\.name) == ["C: D"])
    }

    /// Each menu lists the themes of its side first.
    @Test
    func each_side_lists_its_own_themes_first() {
        let catalog = TerminalThemeCatalog(themes: [
            .init(name: "a", isLight: true), .init(name: "b", isLight: false), .init(name: "c", isLight: true),
        ])
        #expect(catalog.grouped(lightFirst: true).fitting.map(\.name) == ["a", "c"])
        #expect(catalog.grouped(lightFirst: true).other.map(\.name) == ["b"])
        #expect(catalog.grouped(lightFirst: false).fitting.map(\.name) == ["b"])
    }

    /// The bundle has its themes and eyesclosed, the default, among them.
    @Test
    func the_bundle_has_the_default_theme() throws {
        let directory = try #require(GhosttyApp.shared.themesDirectory)
        let catalog = TerminalThemeCatalog.load(directories: [directory])
        try #require(catalog.themes.count > 100, "the bundle has no themes before setup")
        #expect(catalog.themes.contains(.init(name: "eyesclosed", isLight: false)))
        #expect(catalog.themes.contains { $0.isLight })
    }
}
