import AppKit

/// The terminal keys that Macterm's Settings own after the theme and the
/// font (issues 1431 and 1434, design 022): `cursor-style`,
/// `cursor-style-blink`, the `cursor` flag of `shell-integration-features`,
/// `macos-option-as-alt`, `bell-features`, `unfocused-split-opacity`,
/// `tab-inherit-working-directory`, `split-inherit-working-directory`,
/// `copy-on-select`, `mouse-scroll-multiplier`, `adjust-cell-height`,
/// `font-feature` (the ligatures), `focus-follows-mouse` and
/// `window-colorspace`.
///
/// Macterm writes them in `macterm-overrides.conf` at every load
/// (`MactermConfig.overridesBody`), as `TerminalSettings`, so a line for one
/// of these keys in the ghostty config does nothing. Each default is the
/// behavior that Macterm had before the settings, so an update changes no
/// terminal: a bar at the prompt and a block in programs, a cursor that
/// blinks, both Option keys as Alt, a Dock bounce and badge with no sound,
/// unfocused splits at 0.7, a new tab in the project folder and a new split
/// in the folder of its pane, no copy to the clipboard on a selection,
/// ghostty's scroll speeds, the font's line height with its ligatures, no
/// focus that follows the pointer, and sRGB colors.
struct TerminalBehavior: Equatable {
    var cursorShape: CursorShape
    var cursorBlink: CursorBlink
    var optionAsAlt: OptionAsAlt
    /// `bell-features = attention`: a Dock bounce while Macterm is not
    /// active, and the Dock badge with the count of tabs that rang
    /// (`BellBadge`).
    var bellAttention: Bool
    /// `bell-features = system`: the alert sound of macOS.
    var bellSound: Bool
    /// `unfocused-split-opacity`: `dimmedSplitOpacity` when on, 1 when off.
    var dimsUnfocusedSplits: Bool
    /// `tab-inherit-working-directory`.
    var newTabFolder: WorkingFolder
    /// `split-inherit-working-directory`.
    var newSplitFolder: WorkingFolder
    /// `copy-on-select = both` when on: a selection goes to the clipboard.
    /// Off is ghostty's default, `primary`: a selection goes only to the
    /// selection pasteboard of ghostty, which ⌘⇧V pastes.
    var copiesOnSelect: Bool
    /// The `precision:` part of `mouse-scroll-multiplier`: a trackpad or a
    /// Magic Mouse.
    var trackpadScrollSpeed: Double
    /// The `discrete:` part of `mouse-scroll-multiplier`: a mouse wheel
    /// that clicks, in lines for each click.
    var wheelScrollSpeed: Double
    /// `adjust-cell-height`, as a percent of the font's height: 100 is the
    /// font's own height.
    var lineHeight: Int
    /// The ligatures of the font (`font-feature`: `calt`, `liga`).
    var fontLigatures: Bool
    /// `focus-follows-mouse`.
    var focusFollowsMouse: Bool
    /// `window-colorspace = display-p3` when on, `srgb` when off.
    var displayP3Colors: Bool

    static let defaults = TerminalBehavior(
        cursorShape: .default,
        cursorBlink: .default,
        optionAsAlt: .both,
        bellAttention: true,
        bellSound: false,
        dimsUnfocusedSplits: true,
        newTabFolder: .project,
        newSplitFolder: .pane,
        copiesOnSelect: false,
        trackpadScrollSpeed: MouseScrollMultiplier.default.precision,
        wheelScrollSpeed: MouseScrollMultiplier.default.discrete,
        lineHeight: 100,
        fontLigatures: true,
        focusFollowsMouse: false,
        displayP3Colors: false
    )

    /// The range of each slider. A copied value out of a range is the
    /// nearest limit.
    static let trackpadScrollRange = 0.1 ... 5.0
    static let wheelScrollRange = 1.0 ... 10.0
    static let lineHeightRange = 80 ... 200

    /// The scroll speeds as libghostty reads them, for the scroller drag
    /// (`GhosttyApp.mouseScrollMultiplier`).
    var mouseScrollMultiplier: MouseScrollMultiplier {
        MouseScrollMultiplier(precision: trackpadScrollSpeed, discrete: wheelScrollSpeed)
    }

    /// The color space that the renderer paints in (`GhosttyApp.surfaceColorSpace`).
    var colorSpace: NSColorSpace {
        displayP3Colors ? .displayP3 : .sRGB
    }

    /// The features that turn the ligatures off, as ghostty's docs give
    /// them, and the two that turn them on again over a user's line.
    static let ligaturesOff = "-calt,-liga,-dlig"
    static let ligaturesOn = "calt,liga"

    /// Ghostty's default of `unfocused-split-opacity`: the opacity of an
    /// unfocused split, so its dim is 0.3 of the fill color.
    static let dimmedSplitOpacity = 0.7

    /// The lines of the overrides layer. An empty value resets a key of
    /// libghostty to its default, so the default shape and blink make the
    /// user's lines do nothing too.
    ///
    /// libghostty parses each `bell-features` line from its defaults, so
    /// the line starts with the user's last value: the user's `audio`,
    /// `title` and `border` stay, and the two flags of the settings come
    /// last and win.
    func overrideLines(userConfigText: String? = nil) -> [String] {
        let ours = "\(bellAttention ? "attention" : "no-attention"),\(bellSound ? "system" : "no-system")"
        let bell = Self.userBellValue(in: userConfigText).map { "\($0),\(ours)" } ?? ours
        return [
            "cursor-style = \"\(cursorShape.configValue ?? "")\"",
            "cursor-style-blink = \"\(cursorBlink.configValue ?? "")\"",
            "macos-option-as-alt = \(optionAsAlt.rawValue)",
            "bell-features = \(bell)",
            "unfocused-split-opacity = \(dimsUnfocusedSplits ? TerminalSettings.format(Self.dimmedSplitOpacity) : "1")",
            "tab-inherit-working-directory = \(newTabFolder == .pane)",
            "split-inherit-working-directory = \(newSplitFolder == .pane)",
            "copy-on-select = \(copiesOnSelect ? "both" : "primary")",
            "mouse-scroll-multiplier = precision:\(TerminalSettings.format(trackpadScrollSpeed))"
                + ",discrete:\(TerminalSettings.format(wheelScrollSpeed))",
            "adjust-cell-height = \(lineHeight == 100 ? "\"\"" : "\(lineHeight - 100)%")",
            // `font-feature` adds to a list, so the user's other features stay.
            "font-feature = \(fontLigatures ? Self.ligaturesOn : Self.ligaturesOff)",
            "focus-follows-mouse = \(focusFollowsMouse)",
            "window-colorspace = \(displayP3Colors ? "display-p3" : "srgb")",
        ]
    }

    /// The user's last `bell-features` value as flags, or nil when it is
    /// not set, is a reset, or has a flag that libghostty refuses. A bool literal sets every flag, so it becomes
    /// the whole list, with which the flags of the settings can follow.
    static func userBellValue(in text: String?) -> String? {
        guard let text, let value = GhosttyConfigText.lastValue(of: "bell-features", inConfigText: text),
              !value.isEmpty
        else { return nil }
        if GhosttyConfigText.trueLiterals.contains(value) { return bellFlags.joined(separator: ",") }
        if GhosttyConfigText.falseLiterals.contains(value) { return bellFlags.map { "no-\($0)" }.joined(separator: ",") }
        return GhosttyConfigText.validFlags(value, known: bellFlags)
    }

    /// The flags of `bell-features` at the fork's pin.
    static let bellFlags = ["system", "audio", "attention", "title", "border"]

    /// The `cursor` flag of `shell-integration-features`. Shell integration
    /// sets a bar at the prompt of bash, zsh, fish and elvish, over
    /// `cursor-style`. A chosen shape turns that off, so the prompt shows the
    /// shape too. The default turns it on, so a `no-cursor` of the user
    /// does nothing.
    var shellCursorFlag: String {
        cursorShape == .default ? "cursor" : "no-cursor"
    }

    // MARK: - The copy from the ghostty config

    /// One setting that the copy fills: its name, which `Preferences`
    /// records when it copied the setting, and how it takes the copied
    /// value. A new setting is a new row here, so the next launch copies it
    /// alone, and the settings copied before keep the user's choices.
    struct Field {
        let name: String
        let take: @Sendable (inout TerminalBehavior, TerminalBehavior) -> Void

        init(_ name: String, _ keyPath: WritableKeyPath<TerminalBehavior, some Any> & Sendable) {
            self.name = name
            take = { $0[keyPath: keyPath] = $1[keyPath: keyPath] }
        }
    }

    /// Every setting of the struct. A test checks that each field is here.
    static let fields: [Field] = [
        Field("cursorShape", \.cursorShape),
        Field("cursorBlink", \.cursorBlink),
        Field("optionAsAlt", \.optionAsAlt),
        Field("bellAttention", \.bellAttention),
        Field("bellSound", \.bellSound),
        Field("dimsUnfocusedSplits", \.dimsUnfocusedSplits),
        Field("newTabFolder", \.newTabFolder),
        Field("newSplitFolder", \.newSplitFolder),
        Field("copiesOnSelect", \.copiesOnSelect),
        Field("trackpadScrollSpeed", \.trackpadScrollSpeed),
        Field("wheelScrollSpeed", \.wheelScrollSpeed),
        Field("lineHeight", \.lineHeight),
        Field("fontLigatures", \.fontLigatures),
        Field("focusFollowsMouse", \.focusFollowsMouse),
        Field("displayP3Colors", \.displayP3Colors),
    ]

    /// This behavior with the copied value of each field that `names` does
    /// not have.
    func filling(from copied: TerminalBehavior, except names: Set<String>) -> TerminalBehavior {
        var result = self
        for field in Self.fields where !names.contains(field.name) {
            field.take(&result, copied)
        }
        return result
    }

    /// The settings that keep the behavior of the user's ghostty config (its
    /// files and their `config-file` includes), over the defaults. Macterm
    /// does this one time for each field (`Preferences.copyTerminalBehaviorOnce`).
    ///
    /// - The shape: with the `cursor` flag of shell integration off, the
    ///   `cursor-style` of the user, else Block. With the flag on, a bar or
    ///   an underline is that shape, and a block is the default. An
    ///   underline then also shows at the prompt, where it was a bar.
    ///   `block_hollow` has no setting: Block with the flag off, else the
    ///   default.
    /// - Unknown values keep the default. An empty `macos-option-as-alt`
    ///   is the keyboard layout's value (`MacosOptionAsAlt.resolve`).
    /// - A `bell-features` line with a flag that libghostty refuses set
    ///   nothing, so it copies nothing.
    /// - Any opacity under 1 is on, at 0.7.
    /// - The tab folder: an empty value reset the defaults line of Macterm
    ///   (`false`), so ghostty's `true` applied.
    /// - A selection copies to the clipboard with `clipboard` or `both`.
    ///   `true` is `primary` on macOS, so it is off.
    /// - The scroll speeds are `MouseScrollMultiplier.resolve`, in the
    ///   ranges of the sliders.
    /// - A line height in percent copies. A value in pixels has no setting,
    ///   so it keeps the font's height.
    /// - The ligatures are off when the user's features turn `calt` or
    ///   `liga` off (`ligaturesAreOn`).
    static func copied(userConfigText: String?, layoutID: String? = MacosOptionAsAlt.currentLayoutID()) -> TerminalBehavior {
        var behavior = TerminalBehavior.defaults
        guard let text = userConfigText else { return behavior }
        let style = GhosttyConfigText.lastValue(of: "cursor-style", inConfigText: text).flatMap(CursorShape.init(configValue:))
        if ShellIntegrationFeatures.isEnabled("cursor", inConfigText: text) {
            behavior.cursorShape = style == .block ? .default : style ?? .default
        } else {
            behavior.cursorShape = style ?? .block
        }
        if let blink = GhosttyConfigText.lastValue(of: "cursor-style-blink", inConfigText: text) {
            if GhosttyConfigText.trueLiterals.contains(blink) { behavior.cursorBlink = .on }
            if GhosttyConfigText.falseLiterals.contains(blink) { behavior.cursorBlink = .off }
        }
        if let option = GhosttyConfigText.values(of: "macos-option-as-alt", inConfigText: text).last {
            // An empty value reset the defaults line of Macterm, so the
            // keyboard layout decided, as in ghostty.
            let value = option.isEmpty ? MacosOptionAsAlt.resolve(configValue: nil, layoutID: layoutID).rawValue : option
            behavior.optionAsAlt = OptionAsAlt(rawValue: value) ?? behavior.optionAsAlt
        }
        if let bell = userBellValue(in: text) {
            behavior.bellAttention = flag("attention", in: bell, default: true)
            behavior.bellSound = flag("system", in: bell, default: false)
        }
        if let opacity = GhosttyConfigText.lastValue(of: "unfocused-split-opacity", inConfigText: text).flatMap(Double.init) {
            behavior.dimsUnfocusedSplits = opacity < 1
        }
        if let tab = GhosttyConfigText.values(of: "tab-inherit-working-directory", inConfigText: text).last {
            behavior.newTabFolder = tab.isEmpty || GhosttyConfigText.trueLiterals.contains(tab) ? .pane : .project
        }
        if let split = GhosttyConfigText.lastValue(of: "split-inherit-working-directory", inConfigText: text),
           GhosttyConfigText.falseLiterals.contains(split)
        {
            behavior.newSplitFolder = .project
        }
        if let copy = GhosttyConfigText.lastValue(of: "copy-on-select", inConfigText: text) {
            behavior.copiesOnSelect = copy == "clipboard" || copy == "both"
        }
        let scroll = MouseScrollMultiplier.resolve(userConfigText: text)
        behavior.trackpadScrollSpeed = scroll.precision.clamped(to: trackpadScrollRange)
        behavior.wheelScrollSpeed = scroll.discrete.clamped(to: wheelScrollRange)
        if let height = GhosttyConfigText.lastValue(of: "adjust-cell-height", inConfigText: text),
           height.hasSuffix("%"), let percent = Double(height.dropLast().trimmingCharacters(in: .whitespaces))
        {
            behavior.lineHeight = (100 + Int(percent.rounded())).clamped(to: lineHeightRange)
        }
        behavior.fontLigatures = ligaturesAreOn(GhosttyConfigText.values(of: "font-feature", inConfigText: text))
        if let focus = GhosttyConfigText.lastValue(of: "focus-follows-mouse", inConfigText: text) {
            behavior.focusFollowsMouse = GhosttyConfigText.trueLiterals.contains(focus)
        }
        if let space = GhosttyConfigText.lastValue(of: "window-colorspace", inConfigText: text) {
            behavior.displayP3Colors = space == "display-p3"
        }
        return behavior
    }

    /// Whether the `font-feature` lines leave `calt` and `liga` on. The
    /// lines add to one list, and an empty line clears it. A feature is off
    /// as `-feat`, `feat off`, `feat=0` or `feat 0`, in quotes or not; the
    /// last mention of a feature wins, as in HarfBuzz.
    static func ligaturesAreOn(_ lines: [String]) -> Bool {
        var off: Set<String> = []
        for line in lines {
            if line.isEmpty {
                off = []
                continue
            }
            for raw in line.split(separator: ",") {
                let part = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\"", with: "")
                let disables = part.hasPrefix("-")
                let body = part.drop { $0 == "-" || $0 == "+" }
                let name = String(body.prefix { $0.isLetter || $0.isNumber })
                guard name == "calt" || name == "liga" else { continue }
                let rest = body.dropFirst(name.count).trimmingCharacters(in: CharacterSet(charactersIn: " ="))
                if disables || rest == "off" || rest == "0" { off.insert(name) } else { off.remove(name) }
            }
        }
        return off.isEmpty
    }

    /// One flag of a packed-struct value (`bell-features`), as libghostty
    /// parses it: a bool literal sets every flag, else each part sets one
    /// flag, left to right, and a flag with no part keeps its default.
    private static func flag(_ name: String, in value: String, default fallback: Bool) -> Bool {
        if GhosttyConfigText.trueLiterals.contains(value) { return true }
        if GhosttyConfigText.falseLiterals.contains(value) { return false }
        var enabled = fallback
        for part in value.split(separator: ",") {
            let part = part.trimmingCharacters(in: .whitespaces)
            if part == name { enabled = true }
            if part == "no-\(name)" { enabled = false }
        }
        return enabled
    }
}

/// The shape of the cursor (Settings → Appearance → Cursor). A program
/// can still set its own shape (`DECSCUSR`, `CSI q`), and a shell can set
/// one at its prompt (nushell's `cursor_shape`, a vi mode).
enum CursorShape: String, CaseIterable, Identifiable {
    /// No `cursor-style` (ghostty's block), and shell integration sets a bar
    /// at the prompt.
    case `default`
    case block
    case bar
    case underline

    var id: String { rawValue }

    /// The value of `cursor-style`, nil for the default.
    var configValue: String? {
        self == .default ? nil : rawValue
    }

    init?(configValue: String) {
        guard let shape = CursorShape(rawValue: configValue), shape != .default else { return nil }
        self = shape
    }

    var displayName: String {
        switch self {
        case .default: String(
                localized: "settings.terminal.cursorShape.default",
                defaultValue: "Default",
                comment: "Settings → Terminal → Cursor shape: a bar at the prompt and a block in programs"
            )
        case .block: String(localized: "Block", comment: "Settings → Terminal → Cursor shape")
        case .bar: String(localized: "Bar", comment: "Settings → Terminal → Cursor shape")
        case .underline: String(localized: "Underline", comment: "Settings → Terminal → Cursor shape")
        }
    }
}

extension CursorShape: PreferenceValue {}

/// The blink of the cursor (`cursor-style-blink`). Each value is only the
/// start: a program can change the blink with `DECSCUSR` (`CSI q`). With
/// the default, a program can also change it with DEC mode 12, which On and
/// Off make libghostty ignore.
enum CursorBlink: String, CaseIterable, Identifiable {
    case `default`
    case on
    case off

    var id: String { rawValue }

    /// The value of `cursor-style-blink`, nil for the default (unset).
    var configValue: String? {
        switch self {
        case .default: nil
        case .on: "true"
        case .off: "false"
        }
    }

    var displayName: String {
        switch self {
        case .default: String(
                localized: "settings.terminal.cursorBlink.default",
                defaultValue: "Default",
                comment: "Settings → Terminal → Cursor blink: the cursor blinks and a program can stop it"
            )
        case .on: String(
                localized: "settings.terminal.cursorBlink.on",
                defaultValue: "On",
                comment: "Settings → Terminal → Cursor blink: the cursor always blinks"
            )
        case .off: String(
                localized: "settings.terminal.cursorBlink.off",
                defaultValue: "Off",
                comment: "Settings → Terminal → Cursor blink: the cursor never blinks"
            )
        }
    }
}

extension CursorBlink: PreferenceValue {}

/// The Option keys that send Alt to the program in a pane
/// (`macos-option-as-alt`). An Option key that does not send Alt types the
/// special characters of the keyboard layout. The raw values are ghostty's
/// values of the key.
enum OptionAsAlt: String, CaseIterable, Identifiable {
    case both = "true"
    case left
    case right
    case off = "false"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .both: String(
                localized: "settings.keyboard.optionAsAlt.both",
                defaultValue: "Both",
                comment: "Settings → Option as Alt: both Option keys send Alt"
            )
        case .left: String(
                localized: "settings.keyboard.optionAsAlt.left",
                defaultValue: "Left",
                comment: "Settings → Option as Alt: the left Option key sends Alt"
            )
        case .right: String(
                localized: "settings.keyboard.optionAsAlt.right",
                defaultValue: "Right",
                comment: "Settings → Option as Alt: the right Option key sends Alt"
            )
        case .off: String(
                localized: "settings.keyboard.optionAsAlt.off",
                defaultValue: "Off",
                comment: "Settings → Option as Alt: no Option key sends Alt"
            )
        }
    }
}

extension OptionAsAlt: PreferenceValue {}

/// Where a new tab or a new split starts its shell
/// (`tab-inherit-working-directory`, `split-inherit-working-directory`).
enum WorkingFolder: String, CaseIterable, Identifiable {
    /// The folder of the project (`false`).
    case project
    /// The folder of the focused pane (`true`).
    case pane

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .project: String(localized: "Project folder", comment: "Settings → New tab or split folder")
        case .pane: String(localized: "Folder of the current pane", comment: "Settings → New tab or split folder")
        }
    }
}

extension WorkingFolder: PreferenceValue {}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
