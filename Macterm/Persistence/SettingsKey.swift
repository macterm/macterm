import Foundation
import Yams

/// A value of `settings.yaml`, in the shape that the file has it.
enum SettingsValue: Codable, Equatable {
    case bool(Bool)
    case integer(Int)
    case number(Double)
    /// Also a word of a choice, and a chord.
    case text(String)
    case list([String])
    /// The left and the right padding, or the top and the bottom one.
    case pair(Int, Int)
}

/// One key of `settings.yaml` (design 022, "Every Macterm preference"): its
/// group, its name, what it accepts and its default.
///
/// `all` is the one list of the keys. `assets/settings.schema.json` says the
/// same for an editor, and `SettingsKeyTests` compares the two.
struct SettingsKey {
    enum Kind: Equatable {
        case bool
        case choice([String])
        /// `word` is a value that is not a number (`all`).
        case integer(ClosedRange<Int>, word: String? = nil)
        case number(ClosedRange<Double>)
        /// The name of a theme. It is never a path.
        case theme
        /// The name of one font.
        case font
        /// A number for both sides, or `"left,right"`.
        case padding(ClosedRange<Int>)
        /// One name or a list. One name is written as text.
        case names
        case list
        /// A list of words, each of them known.
        case words([String])
        /// A list of keybind names (`isBinding`). An unknown name stays in
        /// the value: a newer build on another Mac can know it.
        case bindings
        case chord
    }

    let group: String
    let name: String
    let kind: Kind
    let defaultValue: SettingsValue

    init(_ group: String, _ name: String, _ kind: Kind, _ defaultValue: SettingsValue) {
        self.group = group
        self.name = name
        self.kind = kind
        self.defaultValue = defaultValue
    }

    var path: String { "\(group).\(name)" }
}

extension SettingsKey: Hashable {
    static func == (lhs: SettingsKey, rhs: SettingsKey) -> Bool {
        lhs.path == rhs.path
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(path)
    }
}

// MARK: - The keys

extension SettingsKey {
    static let bindingsGroup = "keys"
    /// The start of the name of an extension's keybind, as in
    /// `PaletteHotkeys.rowID`.
    static let palettePrefix = "palette:"

    private typealias Stored = Preferences.Keys

    /// Every key with a fixed name. The keybinds are not here: `keys` also
    /// takes a chord for each `HotkeyAction` and each extension.
    static let all: [SettingsKey] = [
        SettingsKey("general", "auto-tile", .bool, .bool(Stored.autoTiling.defaultValue)),
        SettingsKey("general", "sidebar-tab-icon", .choice(Preferences.tabIconChoices), .text(Stored.tabIconSymbol.defaultValue)),
        SettingsKey("general", "sidebar-icon-size", .choice(["small", "medium", "large"]), .text("medium")),
        SettingsKey("general", "sidebar-tab-preview", .bool, .bool(Stored.showSidebarTabPreview.defaultValue)),
        SettingsKey("general", "sidebar-peek", .bool, .bool(Stored.peekSidebarWhenHidden.defaultValue)),
        SettingsKey("general", "sidebar-peek-style", .choice(["resize-terminal", "overlay-terminal"]), .text("resize-terminal")),
        SettingsKey("general", "scratch-tab-lifetime", .choice(["off", "3h", "6h", "12h", "24h"]), .text("off")),
        SettingsKey("general", "confirm-close", .choice(["never", "when-running", "always"]), .text("never")),
        SettingsKey("general", "open-text-files", .choice(["split", "tab"]), .text("split")),
        SettingsKey("general", "preview-markdown", .bool, .bool(Stored.previewMarkdownFiles.defaultValue)),
        SettingsKey(
            "general", "default-project-color",
            .choice(DefaultProjectColor.allCases.map(\.rawValue)),
            .text(Stored.defaultProjectColor.defaultValue.rawValue)
        ),
        SettingsKey("general", "reconnect-remote-panes", .bool, .bool(Stored.reconnectRemotePanes.defaultValue)),
        SettingsKey("general", "copy-mode-keys", .choice(["vim", "helix"]), .text("vim")),

        SettingsKey("appearance", "window-opacity", .number(0 ... 1), .number(Stored.windowOpacity.defaultValue)),
        SettingsKey("appearance", "blur", .integer(0 ... 100), .integer(Stored.windowBlurRadius.defaultValue)),
        SettingsKey("appearance", "glass", .bool, .bool(Stored.windowGlassEnabled.defaultValue)),
        SettingsKey("appearance", "glass-style", .choice(["regular", "clear"]), .text("regular")),
        SettingsKey("appearance", "adaptive-background", .bool, .bool(Stored.adaptiveTerminalChromeEnabled.defaultValue)),
        SettingsKey("appearance", "hide-title-bar", .bool, .bool(Stored.hideTitleBar.defaultValue)),
        SettingsKey("appearance", "app-icon", .choice(["original", "black", "white", "from-your-theme"]), .text("from-your-theme")),
        SettingsKey("appearance", "tab-switcher", .choice(["always", "when-multiple", "hidden"]), .text("when-multiple")),
        SettingsKey("appearance", "tab-switcher-position", .choice(["leading", "trailing"]), .text("trailing")),
        SettingsKey("appearance", "recent-tab-overlay", .bool, .bool(Stored.showTabSwitcherOverlay.defaultValue)),
        SettingsKey("appearance", "recent-tab-count", .integer(Preferences.recentTabCandidateRange, word: "all"), .text("all")),
        SettingsKey("appearance", "project-insights-button", .bool, .bool(Stored.showProjectInsightsButton.defaultValue)),

        SettingsKey("terminal", "light-theme", .theme, .text(TerminalSettings.defaults.lightTheme)),
        SettingsKey("terminal", "dark-theme", .theme, .text(TerminalSettings.defaults.darkTheme)),
        // An empty list is libghostty's built-in font. The names after the
        // first are the fallback fonts.
        SettingsKey("terminal", "font-family", .names, .list([])),
        // No name takes the style from `font-family`. The file has no value
        // for that: `SettingsFileStore.set` removes the key.
        SettingsKey("terminal", "font-family-bold", .font, .text("")),
        SettingsKey("terminal", "font-family-italic", .font, .text("")),
        SettingsKey("terminal", "font-family-bold-italic", .font, .text("")),
        SettingsKey("terminal", "font-size", .number(TerminalSettings.fontSizeRange), .number(TerminalSettings.defaults.fontSize)),
        SettingsKey("terminal", "padding-x", .padding(TerminalSettings.paddingRange), .integer(TerminalSettings.defaults.paddingX)),
        SettingsKey("terminal", "padding-y", .padding(TerminalSettings.paddingRange), .integer(TerminalSettings.defaults.paddingY)),

        // No shape and no blink are "not set", as for the fonts above.
        SettingsKey("terminal", "cursor-shape", .choice(["block", "bar", "underline"]), .text("")),
        SettingsKey("terminal", "cursor-blink", .bool, .text("")),
        SettingsKey("terminal", "option-as-alt", .choice(["both", "left", "right", "off"]), .text("both")),
        SettingsKey("terminal", "bell", .words(["attention", "sound"]), .list(["attention"])),
        SettingsKey("terminal", "new-tab-folder", .choice(["project", "pane"]), .text("project")),
        SettingsKey("terminal", "new-split-folder", .choice(["project", "pane"]), .text("pane")),
        SettingsKey("terminal", "copy-on-select", .bool, .bool(TerminalBehavior.defaults.copiesOnSelect)),
        SettingsKey(
            "terminal", "trackpad-speed", .number(TerminalBehavior.trackpadScrollRange),
            .number(TerminalBehavior.defaults.trackpadScrollSpeed)
        ),
        SettingsKey(
            "terminal", "mouse-wheel-speed", .number(TerminalBehavior.wheelScrollRange),
            .number(TerminalBehavior.defaults.wheelScrollSpeed)
        ),
        SettingsKey("terminal", "line-height", .integer(TerminalBehavior.lineHeightRange), .integer(TerminalBehavior.defaults.lineHeight)),
        SettingsKey("terminal", "font-ligatures", .bool, .bool(TerminalBehavior.defaults.fontLigatures)),
        SettingsKey("terminal", "focus-follows-mouse", .bool, .bool(TerminalBehavior.defaults.focusFollowsMouse)),
        SettingsKey("terminal", "display-p3-colors", .bool, .bool(TerminalBehavior.defaults.displayP3Colors)),

        SettingsKey("animations", "smooth-scrolling", .bool, .bool(Stored.smoothScrolling.defaultValue)),
        SettingsKey("animations", "whole-rows", .bool, .bool(Stored.snapScrollToRow.defaultValue)),
        SettingsKey("animations", "smooth-cursor", .bool, .bool(Stored.smoothCursor.defaultValue)),
        SettingsKey("animations", "cursor-morph", .bool, .bool(Stored.cursorMorph.defaultValue)),
        SettingsKey("animations", "cursor-trail", .bool, .bool(Stored.cursorTrail.defaultValue)),
        SettingsKey("animations", "splits", .bool, .bool(Stored.animatedSplits.defaultValue)),

        SettingsKey("quick-terminal", "width", .number(0.2 ... 1), .number(Stored.quickTerminalWidth.defaultValue)),
        SettingsKey("quick-terminal", "height", .number(0.2 ... 1), .number(Stored.quickTerminalHeight.defaultValue)),
        SettingsKey("quick-terminal", "size-mode", .choice(["fixed", "dynamic"]), .text("fixed")),
        SettingsKey("quick-terminal", "position-mode", .choice(["fixed", "dynamic"]), .text("fixed")),
        SettingsKey("quick-terminal", "x", .number(0 ... 1), .number(Stored.quickTerminalFixedX.defaultValue)),
        // 0 is the top, as in Settings. `Preferences.quickTerminalFixedY` has
        // 0 at the bottom, so its value is 1 minus this one.
        SettingsKey("quick-terminal", "y", .number(0 ... 1), .number(1 - Stored.quickTerminalFixedY.defaultValue)),

        SettingsKey("intelligence", "project-insights", .bool, .bool(Stored.projectMemory.defaultValue)),
        SettingsKey("passwords", "offer-to-save", .bool, .bool(Stored.passwordManagerEnabled.defaultValue)),

        SettingsKey(bindingsGroup, "passthrough-programs", .list, .list([])),
        SettingsKey(bindingsGroup, "passthrough", .bindings, .list([])),
        SettingsKey(bindingsGroup, "global", .bindings, .list([])),
    ]

    private static let byPath = Dictionary(uniqueKeysWithValues: all.map { ($0.path, $0) })

    static let groups = Set(all.map(\.group))

    /// The key with this name, a keybind too, or nil.
    static func named(_ group: String, _ name: String) -> SettingsKey? {
        if let key = byPath["\(group).\(name)"] { return key }
        guard group == bindingsGroup, isBinding(name) else { return nil }
        return SettingsKey(group, name, .chord, .text(HotkeyAction(rawValue: name)?.defaultShortcut ?? "none"))
    }

    /// The actions that a version of Macterm had and this one does not. A
    /// keybind for one does nothing. The line stays in the file, with no
    /// message: the user made no mistake.
    static let removedActions: Set<String> = ["reload_ghostty_config", "open_macterm_config"]

    /// The paths of the settings that a version of Macterm had and this one
    /// does not. They have the rule of `removedActions`.
    static let removedPaths: Set<String> = ["terminal.dim-unfocused-splits"]

    /// Whether `name` is a `HotkeyAction` or an extension's keybind.
    static func isBinding(_ name: String) -> Bool {
        HotkeyAction(rawValue: name) != nil || (name.hasPrefix(palettePrefix) && name != palettePrefix)
    }
}

// MARK: - Reading and checking a value

extension SettingsKey {
    /// What a value of the file gives. No `value` is the default.
    struct Reading: Equatable {
        var value: SettingsValue?
        var problems: [SettingsProblem.Reason] = []
    }

    func read(_ node: Node) -> Reading {
        let wrong = Reading(value: nil, problems: [.wrongValue])
        if case let .sequence(items) = node {
            guard takesList else { return wrong }
            let texts = items.map { Self.text(of: $0) }
            let names = texts.compactMap(\.self)
            guard names.count == texts.count else { return wrong }
            return checked(.list(names))
        }
        guard case let .scalar(scalar) = node, let text = Self.text(of: node) else { return wrong }
        switch kind {
        case .bool:
            return Bool.construct(from: scalar).map { Reading(value: .bool($0)) } ?? wrong
        case .choice,
             .theme,
             .font,
             .chord:
            return checked(.text(text))
        case let .integer(_, word):
            if text == word { return Reading(value: .text(text)) }
            return Double(text).map { checked(.number($0)) } ?? wrong
        case .padding:
            let sides = text.split(separator: ",", omittingEmptySubsequences: false).map { Double($0.trimmingCharacters(in: .whitespaces)) }
            if sides.count == 1, let side = sides[0] { return checked(.number(side)) }
            guard sides.count == 2, let first = sides[0].flatMap(Int.init(exactly:)), let second = sides[1].flatMap(Int.init(exactly:))
            else { return wrong }
            return checked(.pair(first, second))
        case .number:
            return Double(text).map { checked(.number($0)) } ?? wrong
        case .names,
             .list,
             .words,
             .bindings:
            return checked(.list([text]))
        }
    }

    private var takesList: Bool {
        switch kind {
        case .names,
             .list,
             .words,
             .bindings: true
        default: false
        }
    }

    /// `value` in the range of the key, with what is wrong with it.
    func checked(_ value: SettingsValue) -> Reading {
        let wrong = Reading(value: nil, problems: [.wrongValue])
        switch (kind, value) {
        case (.bool, .bool):
            return Reading(value: value)
        case let (.choice(words), .text(text)):
            return words.contains(text) ? Reading(value: value) : wrong
        case let (.integer(_, word), .text(text)):
            return text == word ? Reading(value: value) : wrong
        case let (.integer(range, _), .integer(number)),
             let (.padding(range), .integer(number)):
            return Self.clamped(number, to: range) { .integer($0) }
        case let (.padding(range), .pair(first, second)):
            func near(_ side: Int) -> Int {
                min(max(side, range.lowerBound), range.upperBound)
            }
            let sides = (near(first), near(second))
            let used: SettingsValue = sides.0 == sides.1 ? .integer(sides.0) : .pair(sides.0, sides.1)
            return Reading(value: used, problems: sides == (first, second) ? [] : [.outOfRange(used: used)])
        case let (.integer(range, _), .number(number)),
             let (.padding(range), .number(number)):
            guard number.isFinite, number == number.rounded() else { return wrong }
            // The limits first: a large number is not an Int.
            let near = min(max(number, Double(range.lowerBound) - 1), Double(range.upperBound) + 1)
            return Self.clamped(Int(near), to: range) { .integer($0) }
        case let (.number(range), .number(number)):
            guard number.isFinite else { return wrong }
            // A slider gives 0.30000000000000004.
            return Self.clamped((number * 10000).rounded() / 10000, to: range) { .number($0) }
        case let (.number, .integer(number)):
            return checked(.number(Double(number)))
        case let (.theme, .text(text)):
            return Self.isName(text) && !text.contains("/") && !text.contains(",") ? Reading(value: value) : wrong
        case let (.font, .text(text)):
            return Self.isName(text) ? Reading(value: value) : wrong
        case let (.chord, .text(text)):
            let isUnbound = ["none", "disabled"].contains(text.lowercased())
            // A key with no modifier would take that letter from each pane.
            let isChord = HotkeyRegistry.parseShortcut(text)?.modifiers.isEmpty == false
            return isUnbound || isChord ? Reading(value: value) : wrong
        case let (.names, .list(names)):
            return names.allSatisfy(Self.isName) ? Reading(value: value) : wrong
        case let (.list, .list(names)):
            return names.allSatisfy(Self.isPlain) ? Reading(value: value) : wrong
        case let (.words(words), .list(names)):
            return names.allSatisfy(words.contains) ? Reading(value: value) : wrong
        case let (.bindings, .list(names)):
            guard names.allSatisfy(Self.isPlain) else { return wrong }
            return Reading(
                value: value,
                problems: names.filter { !Self.isBinding($0) && !Self.removedActions.contains($0) }.map { .unknownName($0) }
            )
        default:
            return wrong
        }
    }

    private static func clamped<Number: Comparable>(
        _ number: Number, to range: ClosedRange<Number>, _ value: (Number) -> SettingsValue
    ) -> Reading {
        let near = min(max(number, range.lowerBound), range.upperBound)
        return Reading(value: value(near), problems: near == number ? [] : [.outOfRange(used: value(near))])
    }

    /// The text of a scalar that is not null.
    private static func text(of node: Node) -> String? {
        guard case let .scalar(scalar) = node, node.tag != Tag(.null) else { return nil }
        return scalar.string
    }

    /// A name goes on one line of the config that libghostty reads. A line
    /// break or a quote in it could add a line of its own there.
    private static func isName(_ text: String) -> Bool {
        isPlain(text) && !text.contains("\"")
    }

    /// One line of text, for a name that libghostty does not read.
    private static func isPlain(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespaces).isEmpty
            && !text.unicodeScalars.contains { CharacterSet.controlCharacters.union(.newlines).contains($0) }
    }
}
