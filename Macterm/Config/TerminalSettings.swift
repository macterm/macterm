import AppKit

/// The terminal keys that Macterm's Settings own: the theme of each side, the
/// font family, the font size and the window padding.
///
/// Macterm writes them in `macterm-overrides.conf` at every load
/// (`MactermConfig.overridesBody`). There is no state where a value is not
/// set: each has Macterm's default until the user changes it.
struct TerminalSettings: Equatable {
    /// The theme in light mode and in dark mode: the name of a theme in a
    /// folder of `TerminalThemeCatalog.directories`.
    var lightTheme: String
    var darkTheme: String
    /// The name of a font family of the Mac. Empty is libghostty's built-in
    /// font (JetBrains Mono).
    var fontFamily: String
    /// In points. A pane whose size the user changed with a key keeps that
    /// size (libghostty's `font_size_adjusted`).
    var fontSize: Double
    /// In points: left and right, and top and bottom.
    var paddingX: Int
    var paddingY: Int
    var onlyInFile = OnlyInFile()

    /// What `settings.yaml` can say and Settings has no control for
    /// (design 022, "The font").
    struct OnlyInFile: Equatable {
        /// The names after the first one in `font-family`.
        var fallbackFonts: [String] = []
        /// The fonts of bold, italic and bold italic text. An empty name
        /// takes the style from `font-family`.
        var styleFonts = ["", "", ""]
        /// The right and the bottom padding, when they are not `paddingX`
        /// and `paddingY`.
        var secondPaddingX: Int?
        var secondPaddingY: Int?
    }

    /// Macterm's defaults. The bundle has no light partner of `eyesclosed`,
    /// so both sides start with it.
    static let defaults = TerminalSettings(
        lightTheme: "eyesclosed",
        darkTheme: "eyesclosed",
        fontFamily: "",
        fontSize: 16,
        paddingX: 12,
        paddingY: 12
    )

    static let fontSizeRange: ClosedRange<Double> = 4 ... 128
    /// The padding of a pane, in points: the two sliders of Settings →
    /// Appearance → Terminal. A stored or copied value above 40 is 40
    /// (`Preferences.Keys.terminalPaddingX`, `copied`).
    static let paddingRange: ClosedRange<Int> = 0 ... 40

    /// The value of the `theme` key: a pair that libghostty resolves with
    /// the scheme of each surface.
    var themeValue: String {
        Self.themeValue(light: lightTheme, dark: darkTheme)
    }

    /// Always a pair, also for two equal sides: libghostty reads a value
    /// with a colon as a pair, and three bundled theme names have one
    /// (`Paper Crane: Midnight Ink`). In a pair, the first colon of each
    /// side ends its key, so the name can have more. A name with a comma
    /// cannot be written (`TerminalThemeCatalog.canWrite`).
    static func themeValue(light: String, dark: String) -> String {
        "light:\(light),dark:\(dark)"
    }

    /// The bundled themes that have a new name with the same colors, old name
    /// first. A GhosttyKit pin that renames a theme adds a row, so that a
    /// saved name keeps its colors.
    static let renamedThemes = ["Zenbones Light": "Zenbones"]

    /// The name that a saved theme name has now (`renamedThemes`). A theme
    /// file of the user with the old name wins over the bundle, so that name
    /// stays.
    static func currentThemeName(
        _ name: String, userThemesDirectory: String = TerminalThemeCatalog.ownDirectory
    ) -> String {
        guard let current = renamedThemes[name],
              !FileManager.default.fileExists(atPath: (userThemesDirectory as NSString).appendingPathComponent(name))
        else { return name }
        return current
    }

    /// The lines of the overrides layer.
    var overrideLines: [String] {
        ["theme = \(themeValue)"] + fontFamilyLines + [
            "font-size = \(Self.format(fontSize))",
            "window-padding-x = \(Self.padding(paddingX, onlyInFile.secondPaddingX))",
            "window-padding-y = \(Self.padding(paddingY, onlyInFile.secondPaddingY))",
        ]
    }

    /// Macterm's theme in place of one that this Mac does not have, for
    /// example from the settings file of another Mac. libghostty would show
    /// its own default colors.
    func onThisMac(themeDirectories: [String] = TerminalThemeCatalog.directories) -> TerminalSettings {
        var settings = self
        if !Self.hasTheme(lightTheme, in: themeDirectories) { settings.lightTheme = Self.defaults.lightTheme }
        if !Self.hasTheme(darkTheme, in: themeDirectories) { settings.darkTheme = Self.defaults.darkTheme }
        return settings
    }

    nonisolated static func hasTheme(_ name: String, in directories: [String]) -> Bool {
        // A path: a value of a build before `settings.yaml`.
        let path = (name as NSString).expandingTildeInPath
        if path.hasPrefix("/") { return FileManager.default.fileExists(atPath: path) }
        return directories.contains { FileManager.default.fileExists(atPath: ($0 as NSString).appendingPathComponent(name)) }
    }

    /// Whether libghostty finds a font by `name`: a family, or one font of it.
    nonisolated static func hasFont(_ name: String) -> Bool {
        if name.caseInsensitiveCompare(TerminalFontCatalog.builtInName) == .orderedSame { return true }
        let family = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: name] as CFDictionary)
        if CTFontDescriptorCreateMatchingFontDescriptor(family, NSSet(object: kCTFontFamilyNameAttribute) as CFSet) != nil { return true }
        return NSFont(name: name, size: 12) != nil
    }

    private static func padding(_ first: Int, _ second: Int?) -> String {
        second.map { "\(first),\($0)" } ?? "\(first)"
    }

    /// An empty value clears a font list of libghostty, so the user's
    /// families and fallback families of each style do nothing. With no
    /// list for a style, libghostty takes the styles of `font-family`.
    /// A character that a font does not have still comes from the fonts of
    /// macOS (libghostty's fallback search), for example Korean, Japanese
    /// and Chinese text.
    var fontFamilyLines: [String] {
        var lines = [#"font-family = """#]
        if !fontFamily.isEmpty {
            lines += ([fontFamily] + onlyInFile.fallbackFonts).map { "font-family = \"\($0)\"" }
        }
        for (key, name) in zip(["font-family-bold", "font-family-italic", "font-family-bold-italic"], onlyInFile.styleFonts) {
            lines.append("\(key) = \"\"")
            if !name.isEmpty { lines.append("\(key) = \"\(name)\"") }
        }
        return lines
    }

    /// A quote or a line break would end the quoted value of the line.
    static func canWrite(fontFamily name: String) -> Bool {
        !name.contains("\"") && !name.contains(where: \.isNewline)
    }

    /// The stored value of a family: the built-in font's name, an installed
    /// copy of it, or a name that cannot be written is the built-in font
    /// (empty), so the menu has one row for it.
    static func normalized(fontFamily name: String) -> String {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard canWrite(fontFamily: name),
              name.caseInsensitiveCompare(TerminalFontCatalog.builtInName) != .orderedSame
        else { return defaults.fontFamily }
        return name
    }

    /// A whole number without a decimal point, as a user writes it.
    static func format(_ size: Double) -> String {
        size == size.rounded() ? String(Int(size)) : String(size)
    }
}
