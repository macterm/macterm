import AppKit

/// The themes that the theme menus of Settings → Appearance → Terminal list:
/// the theme files of `~/.config/macterm/themes/` and of the bundle. A name
/// in both folders is the user's (`TerminalThemeFiles`).
///
/// Each theme is light or dark by the `background` line of its file, the
/// same test as `window-theme = auto` (`prefersDarkForeground`). A file with
/// no `background` line has ghostty's default background, which is dark.
struct TerminalThemeCatalog: Equatable {
    struct Theme: Equatable {
        var name: String
        var isLight: Bool
        /// The colors of the swatch, or nil when the file has a color in a
        /// form that Macterm does not read (`Colors.init?(themeText:)`).
        var colors: Colors?

        init(name: String, isLight: Bool, colors: Colors?) {
            self.name = name
            self.isLight = isLight
            self.colors = colors
        }

        init(name: String, themeText: String) {
            self.init(
                name: name,
                isLight: Colors.isLight(background: Colors.background(themeText: themeText)),
                colors: Colors(themeText: themeText)
            )
        }
    }

    /// The colors of a theme file that its swatch in the menus shows
    /// (`TerminalThemeSwatch`): the background and the text color. A color
    /// that the file does not set is ghostty's default for it
    /// (`ghosttyDefault`).
    struct Colors: Equatable {
        /// `0xRRGGBB`.
        var background: UInt32
        /// `0xRRGGBB`.
        var foreground: UInt32

        /// ghostty's defaults: `background` and `foreground` of
        /// `src/config/Config.zig`.
        static let ghosttyDefault = Colors(background: 0x282C34, foreground: 0xFFFFFF)

        /// The colors of the text of a theme file, as ghostty reads them: the
        /// last `background` line and the last `foreground` line.
        ///
        /// Nil when one of them is not in a form of
        /// `TerminalThemeCatalog.rgb(_:)`: an X11 color name or `rgbi:`,
        /// which ghostty reads, or a value that ghostty refuses (ghostty then
        /// keeps the value of an earlier line). Macterm then shows no swatch,
        /// never a color that the theme does not have.
        init?(themeText: String) {
            var colors = Self.ghosttyDefault
            if let value = GhosttyConfigText.lastValue(of: "background", inConfigText: themeText) {
                guard let rgb = TerminalThemeCatalog.rgb(value) else { return nil }
                colors.background = rgb
            }
            if let value = GhosttyConfigText.lastValue(of: "foreground", inConfigText: themeText) {
                guard let rgb = TerminalThemeCatalog.rgb(value) else { return nil }
                colors.foreground = rgb
            }
            self = colors
        }

        init(background: UInt32, foreground: UInt32) {
            self.background = background
            self.foreground = foreground
        }

        /// Whether the background asks for dark text.
        var isLight: Bool {
            Self.isLight(background: background)
        }

        static func isLight(background: UInt32) -> Bool {
            TerminalThemeCatalog.color(rgb: background).prefersDarkForeground
        }

        /// The background that decides light or dark: the last `background`
        /// line, or ghostty's default when there is none or Macterm cannot
        /// read it.
        static func background(themeText: String) -> UInt32 {
            GhosttyConfigText.lastValue(of: "background", inConfigText: themeText)
                .flatMap(TerminalThemeCatalog.rgb) ?? ghosttyDefault.background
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
                byName[name] = Theme(name: name, themeText: text)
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

    /// The colors of the theme file at `path`, or nil when it is not an
    /// absolute path to a regular file that can be read, or has a color that
    /// Macterm does not read. A build before `settings.yaml` could store a path
    /// as the theme. As in ghostty (`src/config/theme.zig`), the
    /// path must be absolute, and a symbolic link counts as the file that it
    /// points to.
    static func colors(ofFile path: String) -> Colors? {
        guard path.hasPrefix("/") else { return nil }
        let target = (path as NSString).resolvingSymlinksInPath
        guard (try? FileManager.default.attributesOfItem(atPath: target)[.type] as? FileAttributeType) == .typeRegular,
              let text = try? String(contentsOfFile: path, encoding: .utf8)
        else { return nil }
        return Colors(themeText: text)
    }

    /// A color in the hex forms of ghostty's `RGB.parse`
    /// (`src/terminal/color.zig`), as `0xRRGGBB`: `#rgb`, `#rrggbb`,
    /// `#rrrgggbbb`, `#rrrrggggbbbb`, `rgb`, `rrggbb` and `rgb:r/g/b` with 1 to
    /// 4 digits for each part. Nil for the other forms (an X11 color name,
    /// `rgbi:`) and for a value that ghostty refuses.
    static func rgb(_ value: String) -> UInt32? {
        let input = value.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        let parts: [Substring]
        if input.hasPrefix("#") {
            let digits = input.dropFirst()
            guard [3, 6, 9, 12].contains(digits.count) else { return nil }
            parts = split(digits, into: digits.count / 3)
        } else if [3, 6].contains(input.count), input.allSatisfy(\.isHexDigit) {
            parts = split(Substring(input), into: input.count / 3)
        } else if input.hasPrefix("rgb:") {
            parts = input.dropFirst(4).split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 3 else { return nil }
        } else {
            return nil
        }
        var rgb: UInt32 = 0
        for part in parts {
            guard (1 ... 4).contains(part.count), part.allSatisfy(\.isHexDigit),
                  let component = UInt32(part, radix: 16)
            else { return nil }
            let maximum: UInt32 = (1 << (4 * UInt32(part.count))) - 1
            rgb = rgb << 8 | component * 255 / maximum
        }
        return rgb
    }

    private static func split(_ digits: Substring, into length: Int) -> [Substring] {
        stride(from: 0, to: digits.count, by: length).map { offset in
            let start = digits.index(digits.startIndex, offsetBy: offset)
            return digits[start ..< digits.index(start, offsetBy: length)]
        }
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

    /// The folders with themes, the user's first.
    static var directories: [String] {
        [ownDirectory] + (bundledDirectory.map { [$0] } ?? [])
    }

    /// The user's own themes: `themes/` beside `settings.yaml`.
    static var ownDirectory: String {
        SettingsFileLocation.current.file.deletingLastPathComponent().appendingPathComponent("themes").path
    }

    /// From the variable that libghostty reads too
    /// (`GhosttyApp.resolveResources`): the first config load, in the init of
    /// `GhosttyApp.shared`, asks for it.
    static var bundledDirectory: String? {
        getenv("GHOSTTY_RESOURCES_DIR").map { (String(cString: $0) as NSString).appendingPathComponent("themes") }
    }
}
