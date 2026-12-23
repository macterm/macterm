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
        TerminalThemeCatalog.Theme(name: "t", themeText: text).isLight
    }

    private func colors(_ text: String) -> TerminalThemeCatalog.Colors? {
        TerminalThemeCatalog.Colors(themeText: text)
    }

    private func theme(_ name: String, background: UInt32) -> TerminalThemeCatalog.Theme {
        var colors = TerminalThemeCatalog.Colors.ghosttyDefault
        colors.background = background
        return .init(name: name, isLight: colors.isLight, colors: colors)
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
        let colors = colors("""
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

    /// A color that the file does not set is ghostty's default, and an empty
    /// `palette =` resets the palette.
    @Test
    func a_missing_color_is_ghosttys_default() {
        let defaults = TerminalThemeCatalog.Colors.ghosttyDefault
        #expect(colors("foreground = #ffffff\n") == defaults)
        let partial = colors("palette = 2=#123456\n")
        #expect(partial?.background == defaults.background)
        #expect(partial?.palette == [defaults.palette[0], 0x123456] + Array(defaults.palette[2...]))
        #expect(colors("palette = 1=#123456\npalette =\n") == defaults)
    }

    /// The hex forms of ghostty's `RGB.parse`, with 1 to 4 digits for each
    /// part, scaled to 8 bits.
    @Test
    func the_swatch_reads_each_hex_form_of_ghostty() {
        let rgb = TerminalThemeCatalog.rgb
        #expect(rgb("#ff5555") == 0xFF5555)
        #expect(rgb("ff5555") == 0xFF5555)
        #expect(rgb(" #F0a \t") == 0xFF00AA)
        #expect(rgb("f0a") == 0xFF00AA)
        #expect(rgb("#fff000aaa") == 0xFF00AA)
        #expect(rgb("#ffff0000aaaa") == 0xFF00AA)
        #expect(rgb("rgb:ff/0/aaaa") == 0xFF00AA)
        #expect(rgb("rgb:f/80/7fff") == 0xFF807F)
        for refused in ["", "#ff55", "#gggggg", "ff55", "rgb:ff/00", "rgb:fffff/0/0", "rgb:/0/0"] {
            #expect(rgb(refused) == nil, "\(refused)")
        }
    }

    /// A palette index has the forms of ghostty's `parseInt` with base 0, and
    /// a line whose index ghostty refuses changes nothing.
    @Test
    func a_palette_index_is_read_as_ghostty_reads_it() {
        let palette = colors("palette = 0x1=#111111\npalette = 0b10=#222222\npalette = 0o3=#333333\npalette = x=#444444\n")?.palette
        #expect(palette?.prefix(3) == [0x111111, 0x222222, 0x333333])
        #expect(palette?[3] == TerminalThemeCatalog.Colors.ghosttyDefault.palette[3])
    }

    /// A color in a form that Macterm does not read (an X11 name, `rgbi:`, a
    /// value that ghostty refuses) gives no swatch, never a color that the
    /// theme does not have. Light or dark still reads the background.
    @Test
    func a_color_that_macterm_cannot_read_gives_no_swatch() {
        #expect(colors("background = red\n") == nil)
        #expect(colors("background = #fdf6e3\npalette = 3=blue\n") == nil)
        #expect(colors("palette = 4=rgbi:1/0/0\n") == nil)
        // An index that the swatch does not show needs no color that Macterm reads.
        #expect(colors("palette = 9=blue\n") == .ghosttyDefault)
        #expect(isLight("background = #fdf6e3\npalette = 3=blue\n"))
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
        // A folder or a FIFO is not read: a FIFO would block.
        #expect(TerminalThemeCatalog.colors(ofFile: user) == nil)
        let fifo = (user as NSString).appendingPathComponent("fifo")
        try #require(mkfifo(fifo, 0o600) == 0)
        #expect(TerminalThemeCatalog.colors(ofFile: fifo) == nil)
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
