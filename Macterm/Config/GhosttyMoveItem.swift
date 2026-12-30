import Foundation

/// One entry of the list of what did not come over from the Ghostty config
/// as it was (`GhosttyMove`, design 022).
struct GhosttyMoveItem: Codable, Equatable {
    enum Reason: Codable, Equatable {
        /// The key has one value in Macterm.
        case noSetting
        /// `macos-shortcuts` allowed or refused Shortcuts for good.
        case shortcutsAsk
        /// The key never did anything in Macterm.
        case noEffect
        /// libghostty refuses the line.
        case rejected
        /// Macterm has the nearest value that its setting takes.
        case nearest(used: String)
        /// Only a part of the value has a setting.
        case onlyPart
        /// Macterm's Settings had a value already, and it stays.
        case settingStays
        /// The file is not there or does not read.
        case fileNotRead
        /// No theme has this name.
        case noTheme
        /// A theme file gives colors only.
        case notAColor
        /// The colors are in a new theme file, and the setting of the theme
        /// had a value, which stays. The user can choose the theme.
        case themeToChoose(name: String)
    }

    let file: String
    /// nil when the entry is about the whole file.
    var line: Int?
    /// nil when the line has no key that Macterm knows and no `=`.
    var key: String?
    /// nil when there is none, and when it can hold a secret.
    var value: String?
    let reason: Reason

    init(file: String, reason: Reason) {
        self.file = file
        self.reason = reason
    }

    init(_ line: GhosttyMoveLine, reason: Reason) {
        file = line.file
        self.line = line.number
        self.reason = reason
        key = Self.shownKey(of: line)
        value = Self.shownValue(of: line)
    }

    /// A key that Macterm does not know can be any text, a secret too: a
    /// command with no `=` after its key, or a token at the start of a line.
    /// Only a name in the form of ghostty's own shows.
    private static func shownKey(of line: GhosttyMoveLine) -> String? {
        let key = line.key
        if GhosttyMoveKeys.isKnown(line.currentKey) { return key }
        guard line.value != nil, key.count <= 40, key.allSatisfy({ ("a" ... "z").contains($0) || $0 == "-" }) else { return nil }
        return key
    }

    /// The value, or the part of it that cannot hold a secret. The list is a
    /// file on the disk and is on the screen.
    private static func shownValue(of line: GhosttyMoveLine) -> String? {
        let key = line.currentKey
        guard let value = line.value, !line.isRejected, GhosttyMoveKeys.isKnown(key), !GhosttyMoveKeys.hidden.contains(key)
        else { return nil }
        switch key {
        case "env":
            return value.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init)
        case "keybind":
            return keybind(value)
        default:
            return value
        }
    }

    /// The chord and the action, with no parameter: `text:` types any text.
    private static func keybind(_ value: String) -> String {
        // The key of the chord can be `=`.
        guard let equals = value.dropFirst().firstIndex(of: "=") else { return value }
        var action = value.index(after: equals)
        if action < value.endIndex, value[action] == "=" { action = value.index(after: action) }
        guard let colon = value[action...].firstIndex(of: ":") else { return value }
        return "\(value[..<colon]):…"
    }
}
