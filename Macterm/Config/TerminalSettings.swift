import AppKit

/// The terminal keys that Macterm's Settings own: the theme of each side, the
/// font family, the font size and the window padding.
///
/// Macterm writes them in `macterm-overrides.conf` at every load
/// (`MactermConfig.overridesBody`), so they win over every file of the
/// ghostty config, includes too. A line for one of these keys in the ghostty
/// config does nothing (Ethan, 2026-12-17: "setting it in ghostty config is
/// now futile"). There is no state where a value is not set: each has
/// Macterm's default until the user changes it.
///
/// Other color keys of the ghostty config (`background`, `palette`, …) still
/// apply over the theme, as libghostty loads a theme first and every other
/// key over it.
struct TerminalSettings: Equatable {
    /// The theme in light mode and in dark mode: the name of a theme in a
    /// themes folder of ghostty, or the path of a theme file.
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
        _ name: String, userThemesDirectory: String = GhosttyConfigSource.userThemesDirectory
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

    /// `name` is a path only when it came from a ghostty config.
    nonisolated static func hasTheme(_ name: String, in directories: [String]) -> Bool {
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

    // MARK: - The copy from the ghostty config

    /// The settings that keep the look that the user had before Macterm's
    /// settings won: the theme, the font family, the font size and the padding of their
    /// ghostty config, over Macterm's defaults. Macterm does this one time
    /// (`Preferences.copyTerminalSettingsOnce`).
    ///
    /// - `theme`: the two sides that libghostty merged from the user's files
    ///   and includes, nil when no file sets a theme.
    /// - The font family, the font size and the padding come from the raw
    ///   text of the user's files and their `config-file` includes
    ///   (`MactermConfig.userGhosttyConfigText`): the C API cannot tell a
    ///   value that the user set from ghostty's default, and it has no shape
    ///   for the padding. The font family is the first family of the user's
    ///   `font-family` list. It is copied when the Font menu does not list
    ///   it (`TerminalFontCatalog`): libghostty finds it by its name.
    /// - A padding with two values (`window-padding-x = 2,8`) has no single
    ///   setting, so it is not copied unless both values are the same.
    /// - A padding above 40 is copied as 40.
    static func copied(theme: ThemeResolver.Sides?, userConfigText: String?) -> TerminalSettings {
        var settings = TerminalSettings.defaults
        if let theme {
            settings.lightTheme = currentThemeName(theme.light)
            settings.darkTheme = currentThemeName(theme.dark)
        }
        guard let text = userConfigText else { return settings }
        if let family = firstFontFamily(GhosttyConfigText.values(of: "font-family", inConfigText: text)) {
            settings.fontFamily = normalized(fontFamily: family)
        }
        if let size = GhosttyConfigText.lastValue(of: "font-size", inConfigText: text).flatMap(Double.init),
           fontSizeRange.contains(size)
        {
            settings.fontSize = size
        }
        if let x = padding(GhosttyConfigText.lastValue(of: "window-padding-x", inConfigText: text)) {
            settings.paddingX = x
        }
        if let y = padding(GhosttyConfigText.lastValue(of: "window-padding-y", inConfigText: text)) {
            settings.paddingY = y
        }
        return settings
    }

    /// These settings, with each value that is still Macterm's default
    /// replaced by the value of `copied`. A value that is not the default is
    /// the user's choice in Settings, so it stays.
    func filling(from copied: TerminalSettings) -> TerminalSettings {
        let defaults = Self.defaults
        return TerminalSettings(
            lightTheme: lightTheme == defaults.lightTheme ? copied.lightTheme : lightTheme,
            darkTheme: darkTheme == defaults.darkTheme ? copied.darkTheme : darkTheme,
            fontFamily: fontFamily == defaults.fontFamily ? copied.fontFamily : fontFamily,
            fontSize: fontSize == defaults.fontSize ? copied.fontSize : fontSize,
            paddingX: paddingX == defaults.paddingX ? copied.paddingX : paddingX,
            paddingY: paddingY == defaults.paddingY ? copied.paddingY : paddingY,
            onlyInFile: onlyInFile
        )
    }

    /// The first family of the list that the lines make: an empty value
    /// clears the list, and any other value adds a family to it.
    private static func firstFontFamily(_ values: [String]) -> String? {
        var list: [String] = []
        for value in values {
            if value.isEmpty { list.removeAll() } else { list.append(value) }
        }
        return list.first
    }

    /// One padding value, or two that are the same (ghostty's `a,b` form).
    private static func padding(_ value: String?) -> Int? {
        guard let value else { return nil }
        let parts = value.split(separator: ",").map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard let first = parts.first, let number = first, parts.allSatisfy({ $0 == number }), number >= paddingRange.lowerBound
        else { return nil }
        return min(number, paddingRange.upperBound)
    }
}
