import Foundation

/// The one-time move of the user's Ghostty config into Macterm's settings
/// (design 022, "The move"): what goes into `settings.yaml`, the theme files
/// that keep the user's colors, and the list of what did not come over.
///
/// It decides, and writes nothing. The files of Ghostty are only read.
/// `GhosttyMoveRun` applies it.
@MainActor
struct GhosttyMove {
    /// What Macterm had before the move.
    struct Before {
        /// An earlier build of version 2 copied these settings already, so
        /// their lines did nothing since, and Settings wins.
        var copiedTerminalSettings = false
        var copiedConfirmClose = false
        /// The names of `TerminalBehavior.fields`.
        var copiedBehavior: Set<String> = []
        /// No build of version 2 ran here. What the user saw was a toggle or
        /// a line that says `true`, so such a line wins over a toggle.
        var isFromVersion1 = true
        /// `SettingsFileContents.written`: a value there stays.
        var written: Set<SettingsKey> = []
        /// The themes that Settings has.
        var lightTheme = TerminalSettings.defaults.lightTheme
        var darkTheme = TerminalSettings.defaults.darkTheme
        /// The value that a key has in Settings.
        var current: (SettingsKey) -> SettingsValue = { $0.defaultValue }
    }

    private(set) var settings: [(key: SettingsKey, value: SettingsValue)] = []
    /// The paths of the settings that win over a value in the file: an
    /// animation (`Before.isFromVersion1`), and a theme with the user's
    /// colors (`colorThemes`).
    private(set) var replaced: Set<String> = []
    private(set) var items: [GhosttyMoveItem] = []
    /// The new themes with the user's color lines.
    private(set) var colorThemes = GhosttyMoveRecord.ColorThemes()
    /// The theme files to make, by name.
    var themeFiles: [String: String] { themes.made }

    private let before: Before
    private var themes: GhosttyMoveThemes
    /// Every line that libghostty takes, in its load order.
    private let lines: [GhosttyMoveLine]
    private let text: String
    /// The background that 1.33.2 showed in light mode, when it was not the
    /// one of the lines (`GhosttyMoveThemes.lightWindowBackground`).
    private let lightBackground: String?
    /// The place of each line, for the order of the list.
    private let order: [String: Int]

    init(
        files: [GhosttyConfigSource.File],
        before: Before,
        themes: GhosttyMoveThemes,
        layoutID: String? = MacosOptionAsAlt.currentLayoutID()
    ) {
        self.before = before
        self.themes = themes
        var all: [GhosttyMoveLine] = []
        var rootLines: [GhosttyMoveLine] = []
        for file in files {
            guard let text = file.text else { continue }
            let lines = GhosttyMoveLine.parse(text, file: file.path, rejected: themes.rejectedLines(file.path))
            all += lines
            if file.isRoot { rootLines += lines }
        }
        // A build of version 2 showed the lines in both modes.
        lightBackground = before.isFromVersion1 ? themes.lightWindowBackground(rootLines: rootLines) : nil
        lines = all.filter { !$0.isRejected }
        text = lines.map(\.text).joined(separator: "\n")
        var order: [String: Int] = [:]
        for file in files where order[file.path] == nil {
            order[file.path] = order.count
        }
        self.order = order

        items += files.filter { $0.text == nil && $0.isExpected }.map { GhosttyMoveItem(file: $0.path, reason: .fileNotRead) }
        items += all.filter(\.isRejected).map { GhosttyMoveItem($0, reason: .rejected) }
        moveThemes()
        moveFonts()
        movePadding()
        moveConfirmClose()
        moveBehavior(layoutID: layoutID)
        moveAnimations()
        listWindowLines()
        listOtherLines()
        sortItems()
    }

    // MARK: - Reading the lines

    /// The line that gives `key` its value, or nil when there is none or the
    /// last one is a reset.
    private func last(_ key: String) -> GhosttyMoveLine? {
        guard let line = lines.last(where: { $0.currentKey == key }), line.value?.isEmpty != true else { return nil }
        return line
    }

    /// The lines of a key that adds each line to a list. A reset clears it.
    private func list(_ key: String) -> [GhosttyMoveLine] {
        let all = lines.filter { $0.currentKey == key }
        let start = all.lastIndex { $0.value?.isEmpty == true }.map { $0 + 1 } ?? 0
        return Array(all[start...])
    }

    private mutating func add(_ line: GhosttyMoveLine?, _ reason: GhosttyMoveItem.Reason) {
        if let line { items.append(GhosttyMoveItem(line, reason: reason)) }
    }

    /// Sets a key of the file. A value that is there stays.
    private mutating func set(_ path: String, _ value: SettingsValue, from line: GhosttyMoveLine?) {
        guard let key = SettingsKey.all.first(where: { $0.path == path }) else { preconditionFailure("\(path) is not in SettingsKey.all") }
        guard !before.written.contains(key) else {
            if before.current(key) != value { add(line, .settingStays) }
            return
        }
        guard key.checked(value).value == value else {
            add(line, .noSetting)
            return
        }
        if value != key.defaultValue { settings.append((key, value)) }
    }

    // MARK: - Themes and colors

    private mutating func moveThemes() {
        let colors = lines.filter { GhosttyMoveKeys.colors.contains($0.key) }
        let line = last("theme")
        let sides = line?.value.flatMap(Self.themeSides)
        if line != nil, sides == nil { add(line, .noTheme) }
        moveTheme(path: "terminal.light-theme", setting: before.lightTheme, copied: sides?.light, colors: colors, line: line)
        moveTheme(path: "terminal.dark-theme", setting: before.darkTheme, copied: sides?.dark, colors: colors, line: line)
    }

    /// One side: its theme in Settings, and its theme in the user's files.
    private mutating func moveTheme(path: String, setting: String, copied: String?, colors: [GhosttyMoveLine], line: GhosttyMoveLine?) {
        guard let key = SettingsKey.all.first(where: { $0.path == path }) else { return }
        let isWritten = before.written.contains(key)
        let comesFromSettings = copied == nil || isWritten || before.copiedTerminalSettings
        let theme = TerminalSettings.currentThemeName(
            comesFromSettings ? setting : copied ?? setting, userThemesDirectory: themes.userDirectory
        )
        if isWritten, !before.copiedTerminalSettings, let copied, copied != theme { add(line, .settingStays) }
        var source = themes.source(of: theme)
        var base = theme
        if source == nil {
            if comesFromSettings {
                // Settings shows its default for a theme that is not there.
                base = TerminalSettings.defaults.darkTheme
                source = themes.source(of: base)
            } else {
                add(line, .noTheme)
            }
        }
        if let source, source.isUsers {
            items += source.lines.filter(\.isRejected).map { GhosttyMoveItem($0, reason: .rejected) }
            items += source.lines.filter { !$0.isRejected && !GhosttyMoveKeys.colors.contains($0.key) }
                .map { GhosttyMoveItem($0, reason: .notAColor) }
        }
        var colors = colors
        if path == "terminal.light-theme", !isWritten, let lightBackground {
            let line = last("background")
            colors.removeAll { $0.key == "background" }
            if let line, GhosttyMoveThemes.background(of: [line]) != lightBackground { add(line, .darkModeOnly) }
            // A theme of the user can have the name of one in the bundle.
            if GhosttyMoveThemes.background(of: source?.lines ?? []) != lightBackground {
                colors.append(GhosttyMoveLine(file: "", number: 0, key: "background", value: lightBackground, isRejected: false))
            }
        }
        var name = (theme as NSString).lastPathComponent
        if !colors.isEmpty {
            let baseName = (base as NSString).lastPathComponent
            name = themes.add(GhosttyMoveThemes.text(of: (source?.lines ?? []) + colors), name: "\(baseName) (my colors)")
            if path == "terminal.light-theme" { colorThemes.light = name } else { colorThemes.dark = name }
        } else if let source, source.isUsers, !source.isOwn, base == theme {
            name = themes.add(GhosttyMoveThemes.text(of: source.lines), name: name)
        }
        guard isWritten else {
            set(path, .text(name), from: line)
            return
        }
        // The terminal must look the same after the move, and the color
        // lines showed over the theme of Settings. So the new theme takes its
        // place, and the sheet names it.
        guard name != theme else { return }
        settings.append((key, .text(name)))
        replaced.insert(path)
    }

    /// The two sides of a `theme` value (`Theme.parseCLI`). One name gives
    /// both. A value with a comma, a colon or `=` is a pair.
    static func themeSides(_ value: String) -> ThemeResolver.Sides? {
        guard value.contains(where: { ",:=".contains($0) }) else {
            let name = value.trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : ThemeResolver.Sides(light: name, dark: name)
        }
        var sides: [String: String] = [:]
        // A comma between quotes is a part of the name.
        var isQuoted = false
        let parts = value.split { character in
            if character == "\"" { isQuoted.toggle() }
            return character == "," && !isQuoted
        }
        for part in parts {
            let pair = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2 else { return nil }
            var name = pair[1]
            if name.count >= 2, name.hasPrefix("\""), name.hasSuffix("\"") { name = String(name.dropFirst().dropLast()) }
            sides[pair[0]] = name
        }
        guard let light = sides["light"], let dark = sides["dark"], !light.isEmpty, !dark.isEmpty else { return nil }
        return ThemeResolver.Sides(light: light, dark: dark)
    }

    // MARK: - The font and the padding

    private mutating func moveFonts() {
        // The lines did nothing since the copy of an earlier build.
        guard !before.copiedTerminalSettings else { return }
        let families = list("font-family")
        if let first = families.first {
            let names = families.compactMap(\.value)
            if TerminalSettings.normalized(fontFamily: names[0]).isEmpty {
                // The built-in font takes no fallback fonts.
                for line in families.dropFirst() {
                    add(line, .noSetting)
                }
            } else {
                set("terminal.font-family", .list(names), from: first)
            }
        }
        for style in ["bold", "italic", "bold-italic"] {
            let names = list("font-family-\(style)")
            guard let first = names.first, let name = first.value else { continue }
            set("terminal.font-family-\(style)", .text(name), from: first)
            for line in names.dropFirst() {
                add(line, .noSetting)
            }
        }
        if let line = last("font-size"), let size = line.value.flatMap(Double.init) {
            setNearest("terminal.font-size", .number(size), from: line)
        }
    }

    private mutating func movePadding() {
        guard !before.copiedTerminalSettings else { return }
        for side in ["x", "y"] {
            guard let line = last("window-padding-\(side)"), let value = line.value else { continue }
            let numbers = value.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard let first = numbers.first else { continue }
            let second = numbers.count > 1 ? numbers[1] : first
            setNearest("terminal.padding-\(side)", first == second ? .integer(first) : .pair(first, second), from: line)
        }
    }

    /// Sets the value, or the nearest one that the key takes.
    private mutating func setNearest(_ path: String, _ value: SettingsValue, from line: GhosttyMoveLine) {
        guard let key = SettingsKey.all.first(where: { $0.path == path }), let used = key.checked(value).value else {
            add(line, .noSetting)
            return
        }
        if used != value, !before.written.contains(key) { add(line, .nearest(used: Self.shown(used))) }
        set(path, used, from: line)
    }

    private static func shown(_ value: SettingsValue) -> String {
        switch value {
        case let .bool(value): "\(value)"
        case let .integer(value): "\(value)"
        case let .number(value): TerminalSettings.format(value)
        case let .text(value): value
        case let .list(values): values.joined(separator: ", ")
        case let .pair(first, second): "\(first),\(second)"
        }
    }

    // MARK: - The other settings

    private mutating func moveConfirmClose() {
        guard !before.copiedConfirmClose, let line = last("confirm-close-surface"),
              let word = ConfirmCloseSurface.copied(userConfigText: text)?.settingsWord
        else { return }
        set("general.confirm-close", .text(word), from: line)
    }

    /// One field of `TerminalBehavior`, with its key in the file, its value
    /// (nil is "not set") and its key of ghostty.
    private struct BehaviorRow {
        let field: String
        let path: String
        let value: SettingsValue?
        let key: String
    }

    private mutating func moveBehavior(layoutID: String?) {
        let copied = TerminalBehavior.copied(userConfigText: text, layoutID: layoutID)
        let bell = (copied.bellAttention ? ["attention"] : []) + (copied.bellSound ? ["sound"] : [])
        let rows: [BehaviorRow] = [
            .init(
                field: "cursorShape",
                path: "cursor-shape",
                value: copied.cursorShape.settingsWord.map { .text($0) },
                key: "cursor-style"
            ),
            .init(
                field: "cursorBlink",
                path: "cursor-blink",
                value: copied.cursorBlink == .default ? nil : .bool(copied.cursorBlink == .on),
                key: "cursor-style-blink"
            ),
            .init(
                field: "optionAsAlt",
                path: "option-as-alt",
                value: copied.optionAsAlt.settingsWord.map { .text($0) },
                key: "macos-option-as-alt"
            ),
            .init(field: "bellAttention", path: "bell", value: .list(bell), key: "bell-features"),
            .init(
                field: "dimsUnfocusedSplits",
                path: "dim-unfocused-splits",
                value: .bool(copied.dimsUnfocusedSplits),
                key: "unfocused-split-opacity"
            ),
            .init(
                field: "newTabFolder",
                path: "new-tab-folder",
                value: .text(copied.newTabFolder.rawValue),
                key: "tab-inherit-working-directory"
            ),
            .init(
                field: "newSplitFolder",
                path: "new-split-folder",
                value: .text(copied.newSplitFolder.rawValue),
                key: "split-inherit-working-directory"
            ),
            .init(field: "copiesOnSelect", path: "copy-on-select", value: .bool(copied.copiesOnSelect), key: "copy-on-select"),
            .init(
                field: "trackpadScrollSpeed",
                path: "trackpad-speed",
                value: .number(copied.trackpadScrollSpeed),
                key: "mouse-scroll-multiplier"
            ),
            .init(
                field: "wheelScrollSpeed",
                path: "mouse-wheel-speed",
                value: .number(copied.wheelScrollSpeed),
                key: "mouse-scroll-multiplier"
            ),
            .init(field: "lineHeight", path: "line-height", value: .integer(copied.lineHeight), key: "adjust-cell-height"),
            .init(field: "fontLigatures", path: "font-ligatures", value: .bool(copied.fontLigatures), key: "font-feature"),
            .init(
                field: "focusFollowsMouse",
                path: "focus-follows-mouse",
                value: .bool(copied.focusFollowsMouse),
                key: "focus-follows-mouse"
            ),
            .init(field: "displayP3Colors", path: "display-p3-colors", value: .bool(copied.displayP3Colors), key: "window-colorspace"),
        ]
        // The settings that the user changed after the copy of an earlier
        // build: the nearest value of the line is not in use.
        var changed: Set<String> = []
        for row in rows where before.copiedBehavior.contains(row.field) {
            guard let key = SettingsKey.all.first(where: { $0.path == "terminal.\(row.path)" }) else { continue }
            if before.current(key) != row.value ?? key.defaultValue { changed.insert(row.key) }
        }
        for row in rows where !before.copiedBehavior.contains(row.field) {
            // A key with no line has nothing to copy, but a shell feature
            // alone can give the cursor its shape.
            let line = lines.last { $0.currentKey == row.key }
                ?? (row.field == "cursorShape" ? last("shell-integration-features") : nil)
            guard line != nil, let value = row.value else { continue }
            set("terminal.\(row.path)", value, from: line)
        }
        listLossyBehavior(copied, changed: changed)
    }

    /// The values that a setting has only in part. An earlier build copied
    /// them with no word about it, so they are on the list there too.
    private mutating func listLossyBehavior(_ copied: TerminalBehavior, changed: Set<String>) {
        if let line = last("cursor-style") {
            if line.value == "block_hollow", !changed.contains("cursor-style") {
                add(line, .nearest(used: "block"))
            } else if line.value == "underline", ShellIntegrationFeatures.isEnabled("cursor", inConfigText: text) {
                // The prompt showed a bar, and shows the underline now.
                add(line, .onlyPart)
            }
        }
        if !changed.contains("unfocused-split-opacity"), let line = last("unfocused-split-opacity"),
           let opacity = line.value.flatMap(Double.init),
           opacity < 1, opacity != TerminalBehavior.dimmedSplitOpacity
        {
            add(line, .nearest(used: TerminalSettings.format(TerminalBehavior.dimmedSplitOpacity)))
        }
        let scroll = MouseScrollMultiplier.resolve(userConfigText: text)
        if scroll != copied.mouseScrollMultiplier, !changed.contains(MouseScrollMultiplier.key) {
            let used = "precision:\(TerminalSettings.format(copied.trackpadScrollSpeed)),"
                + "discrete:\(TerminalSettings.format(copied.wheelScrollSpeed))"
            add(last(MouseScrollMultiplier.key), .nearest(used: used))
        }
        if !changed.contains("adjust-cell-height"), let line = last("adjust-cell-height"), let value = line.value {
            let percent = value.hasSuffix("%") ? Double(value.dropLast().trimmingCharacters(in: .whitespaces)) : nil
            if percent != Double(copied.lineHeight - 100) { add(line, .nearest(used: "\(copied.lineHeight)%")) }
        }
        for line in list("font-feature") where !Self.onlyNamesLigatures(line.value ?? "") {
            add(line, .onlyPart)
        }
        if let line = last("bell-features"), let value = TerminalBehavior.userBellValue(in: text) {
            // The flags with no setting: the title is on, the others are off.
            let isPlain = !TerminalBehavior.flag("audio", in: value, default: false) && !TerminalBehavior.flag(
                "border",
                in: value,
                default: false
            )
                && TerminalBehavior.flag("title", in: value, default: true)
            if !isPlain { add(line, .onlyPart) }
        }
        if let line = last("shell-integration-features") {
            let on = { [text] in ShellIntegrationFeatures.isEnabled($0, inConfigText: text) }
            if on("sudo") || on("ssh-env") || on("ssh-terminfo") || !on("title") { add(line, .onlyPart) }
        }
    }

    /// Whether a `font-feature` line has `calt` and nothing else.
    private static func onlyNamesLigatures(_ value: String) -> Bool {
        value.split(separator: ",").allSatisfy { part in
            part.drop { !$0.isLetter }.prefix { $0.isLetter || $0.isNumber } == "calt"
        }
    }

    private mutating func moveAnimations() {
        let rows = [
            ("smooth-scroll", "animations.smooth-scrolling"), ("smooth-scroll-rows", "animations.whole-rows"),
            ("smooth-cursor", "animations.smooth-cursor"), ("cursor-morph", "animations.cursor-morph"),
            ("cursor-trail", "animations.cursor-trail"),
        ]
        for (ghosttyKey, path) in rows {
            // Macterm wrote only `true`, so `false` never turned one off.
            guard let line = last(ghosttyKey), GhosttyConfigText.trueLiterals.contains(line.value ?? "true"),
                  let key = SettingsKey.all.first(where: { $0.path == path })
            else { continue }
            if before.isFromVersion1, before.written.contains(key) {
                if before.current(key) != .bool(true) {
                    settings.append((key, .bool(true)))
                    replaced.insert(path)
                }
            } else {
                set(path, .bool(true), from: line)
            }
        }
    }

    // MARK: - The list

    /// The window's opacity and blur were Macterm's before too.
    private mutating func listWindowLines() {
        if let line = last("background-opacity"), let value = line.value.flatMap(Double.init),
           let key = SettingsKey.all.first(where: { $0.path == "appearance.window-opacity" }), before.current(key) != .number(value)
        {
            add(line, .settingStays)
        }
    }

    private mutating func listOtherLines() {
        var seen: Set<String> = []
        for line in lines {
            let key = line.currentKey
            // libghostty took the line, so a newer pin has a key that is not
            // in the table yet.
            if !GhosttyMoveKeys.isKnown(key) { add(line, .noSetting) }
            guard let used = GhosttyMoveKeys.fixed[key] ?? GhosttyMoveKeys.noUse[key], seen.insert(key).inserted else { continue }
            let reason: GhosttyMoveItem.Reason = GhosttyMoveKeys.fixed[key] == nil ? .noEffect
                : key == "background-blur" ? .settingStays : key == "macos-shortcuts" ? .shortcutsAsk : .noSetting
            let effective = GhosttyMoveKeys.repeatable.contains(key) ? list(key) : [last(key)].compactMap(\.self)
            for line in effective where !Self.isSame(line.value ?? "true", used) {
                add(line, reason)
            }
        }
    }

    /// Two ways to write one value: a bool, a number, spaces in a list.
    private static func isSame(_ value: String, _ used: String) -> Bool {
        if value == used { return true }
        if GhosttyConfigText.trueLiterals.contains(value) { return used == "true" }
        if GhosttyConfigText.falseLiterals.contains(value) { return used == "false" }
        if let number = Double(value), let other = Double(used) { return number == other }
        return value.replacing(" ", with: "") == used
    }

    /// The order of the files and their lines. A file that loads two times,
    /// and a theme of both sides, gives each entry one time.
    private mutating func sortItems() {
        var unique: [GhosttyMoveItem] = []
        for item in items where !unique.contains(item) {
            unique.append(item)
        }
        func place(_ item: GhosttyMoveItem) -> (Int, Int) {
            (order[item.file] ?? order.count, item.line ?? 0)
        }
        items = unique.sorted { place($0) < place($1) }
    }
}
