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
        var isLight: Bool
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
                byName[name] = Theme(name: name, isLight: isLight(themeText: text))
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

    /// Whether the background of a theme file asks for dark text.
    static func isLight(themeText: String) -> Bool {
        guard let value = GhosttyConfigText.lastValue(of: "background", inConfigText: themeText),
              let color = color(hex: value)
        else { return false }
        return color.prefersDarkForeground
    }

    /// `#rrggbb` or `rrggbb`, the form of the theme files.
    static func color(hex: String) -> NSColor? {
        var digits = hex.trimmingCharacters(in: .whitespaces)
        if digits.hasPrefix("#") { digits.removeFirst() }
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        return NSColor(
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
