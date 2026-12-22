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

    private func isLight(_ text: String) -> Bool {
        TerminalThemeCatalog.Colors(themeText: text).isLight
    }

    private func theme(_ name: String, background: UInt32) -> TerminalThemeCatalog.Theme {
        var colors = TerminalThemeCatalog.Colors.ghosttyDefault
        colors.background = background
        return .init(name: name, colors: colors)
    }

    @Test
    func a_theme_is_light_by_its_background() {
        #expect(isLight("background = #fdf6e3\nforeground = #111111\n"))
        #expect(!isLight("background = #111214\n"))
        // No background: ghostty's default background, which is dark.
        #expect(!isLight("foreground = #ffffff\n"))
        #expect(!isLight("background = nonsense\n"))
    }

    /// Each `palette = N=#rrggbb` line sets its index, the last line for an
    /// index wins, and indexes outside 1 to 6 do not show.
    @Test
    func the_swatch_has_the_background_and_palette_colors_1_to_6() {
        let colors = TerminalThemeCatalog.Colors(themeText: """
        background = #21222c
        palette = 0=#000000
        palette = 1=#ff5555
        palette = 2 = #50fa7b
        palette = 3=#f1fa8c
        palette = 4=bd93f9
        palette = 5=#ff79c6
        palette = 6=#000000
        palette = 6=#8be9fd
        palette = 7=#f8f8f2
        """)
        #expect(colors == .init(
            background: 0x21222C,
            palette: [0xFF5555, 0x50FA7B, 0xF1FA8C, 0xBD93F9, 0xFF79C6, 0x8BE9FD]
        ))
    }

    /// A color that the file does not set, or does not set as `#rrggbb`, is
    /// ghostty's default, and an empty `palette =` resets the palette.
    @Test
    func a_missing_color_is_ghosttys_default() {
        let defaults = TerminalThemeCatalog.Colors.ghosttyDefault
        #expect(TerminalThemeCatalog.Colors(themeText: "foreground = #ffffff\n") == defaults)
        let partial = TerminalThemeCatalog.Colors(themeText: "background = red\npalette = 2=#123456\npalette = 3=blue\n")
        #expect(partial.background == defaults.background)
        #expect(partial.palette == [defaults.palette[0], 0x123456] + Array(defaults.palette[2...]))
        #expect(TerminalThemeCatalog.Colors(themeText: "palette = 1=#123456\npalette =\n") == defaults)
    }

    /// A theme path that is in no folder has the colors of its file, and
    /// none when the file cannot be read.
    @Test
    func a_theme_path_has_the_colors_of_its_file() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let user = try folder("user", ["Mine": "background = #fdf6e3\n"])
        let path = (user as NSString).appendingPathComponent("Mine")
        #expect(TerminalThemeCatalog.colors(ofFile: path)?.background == 0xFDF6E3)
        #expect(TerminalThemeCatalog.colors(ofFile: path + "-missing") == nil)
        #expect(TerminalThemeCatalog.colors(ofFile: "Mine") == nil)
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
            theme("alpha", background: 0xEEEEEE),
            theme("Mine", background: 0x000000),
            theme("Shared", background: 0xFFFFFF),
        ])
        #expect(catalog.themes.map(\.isLight) == [true, false, true])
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
            theme("a", background: 0xFFFFFF), theme("b", background: 0x000000), theme("c", background: 0xFFFFFF),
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
        #expect(catalog.themes.contains { $0.name == "eyesclosed" && !$0.isLight })
        #expect(catalog.themes.contains { $0.isLight })
    }
}
