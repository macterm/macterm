import AppKit

/// The themes that the theme menus of Settings → Appearance → Terminal list:
/// the theme files of the user's ghostty themes folder and of the bundle,
/// where libghostty looks for a theme name, in its order (`src/config/theme.zig`).
/// A name in both folders is the user's, as libghostty loads it.
///
/// Each theme is light or dark by the `background` line of its file, the
/// same test as `window-theme = auto` (`prefersDarkForeground`). A file with
/// no `background` line has ghostty's default background, which is dark.
struct TerminalThemeCatalog: Equatable {
    struct Theme: Equatable {
        var name: String
        var colors: Colors

        var isLight: Bool {
            colors.isLight
        }
    }

    /// The colors of a theme file that its swatch in the menus shows
    /// (`TerminalThemeSwatch`): the background, and the palette colors 1 to 6.
    /// A color that the file does not set, or sets to a value that is not
    /// `#rrggbb`, is ghostty's default for it (`ghosttyDefault`).
    struct Colors: Equatable {
        /// `0xRRGGBB`.
        var background: UInt32
        /// `0xRRGGBB` of palette colors 1 to 6, in order.
        var palette: [UInt32]

        /// ghostty's defaults: `background` of `src/config/Config.zig`, and
        /// red to cyan of `Name.default` in `src/terminal/color.zig`.
        static let ghosttyDefault = Colors(
            background: 0x282C34,
            palette: [0xCC6666, 0xB5BD68, 0xF0C674, 0x81A2BE, 0xB294BB, 0x8ABEB7]
        )

        /// The palette indexes that the swatch shows.
        static let paletteIndexes = 1 ... 6

        /// The colors of the text of a theme file. A `palette = N=#rrggbb`
        /// line sets one index, the last line for an index wins, and an empty
        /// `palette =` resets all of them, as libghostty reads them.
        init(themeText: String) {
            var colors = Self.ghosttyDefault
            if let value = GhosttyConfigText.lastValue(of: "background", inConfigText: themeText),
               let rgb = TerminalThemeCatalog.rgb(hex: value)
            {
                colors.background = rgb
            }
            for value in GhosttyConfigText.values(of: "palette", inConfigText: themeText) {
                guard !value.isEmpty else {
                    colors.palette = Self.ghosttyDefault.palette
                    continue
                }
                let parts = value.split(separator: "=", maxSplits: 1)
                guard parts.count == 2,
                      let index = Int(parts[0].trimmingCharacters(in: .whitespaces)),
                      Self.paletteIndexes.contains(index),
                      let rgb = TerminalThemeCatalog.rgb(hex: String(parts[1]))
                else { continue }
                colors.palette[index - Self.paletteIndexes.lowerBound] = rgb
            }
            self = colors
        }

        init(background: UInt32, palette: [UInt32]) {
            self.background = background
            self.palette = palette
        }

        /// Whether the background asks for dark text.
        var isLight: Bool {
            TerminalThemeCatalog.color(rgb: background).prefersDarkForeground
        }
    }

    var themes: [Theme]

    /// The themes of `side` first, then the others, each part in name order.
    func grouped(lightFirst: Bool) -> (fitting: [Theme], other: [Theme]) {
        (themes.filter { $0.isLight == lightFirst }, themes.filter { $0.isLight != lightFirst })
    }

    /// The themes of `directories`, the first folder winning for a name.
    static func load(directories: [String]) -> TerminalThemeCatalog {
        var byName: [String: Theme] = [:]
        for directory in directories.reversed() {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
            for name in names where !name.hasPrefix(".") && canWrite(name) {
                let path = (directory as NSString).appendingPathComponent(name)
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue,
                      let text = try? String(contentsOfFile: path, encoding: .utf8)
                else { continue }
                byName[name] = Theme(name: name, colors: Colors(themeText: text))
            }
        }
        let sorted = byName.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return TerminalThemeCatalog(themes: sorted)
    }

    /// A name with a comma would split the `theme` pair, and a line break
    /// would start a new line: such a file is not listed.
    static func canWrite(_ name: String) -> Bool {
        !name.contains(",") && !name.contains(where: \.isNewline)
    }

    /// The colors of the theme file at `path`, or nil when it cannot be read.
    /// A `theme` value can be the path of a file that is in no themes folder.
    static func colors(ofFile path: String) -> Colors? {
        let path = (path as NSString).expandingTildeInPath
        guard path.hasPrefix("/"), let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        return Colors(themeText: text)
    }

    /// `#rrggbb` or `rrggbb`, the form of the theme files, as `0xRRGGBB`.
    static func rgb(hex: String) -> UInt32? {
        var digits = hex.trimmingCharacters(in: .whitespaces)
        if digits.hasPrefix("#") { digits.removeFirst() }
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        return value
    }

    /// The sRGB color of `0xRRGGBB`.
    static func color(rgb value: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }

    /// The folders where libghostty looks for a theme name, user first.
    @MainActor
    static var directories: [String] {
        [GhosttyConfigSource.userThemesDirectory] + (GhosttyApp.shared.themesDirectory.map { [$0] } ?? [])
    }
}
