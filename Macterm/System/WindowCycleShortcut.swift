import AppKit

/// The chord of "Move focus to next window" (System Settings → Keyboard →
/// Keyboard Shortcuts → Keyboard), by default Command-backtick. With Shift, it
/// goes to the previous window.
struct WindowCycleShortcut: Equatable {
    private let keyCode: UInt16
    private let modifiers: NSEvent.ModifierFlags
    private let isDefault: Bool

    /// The key beside the left Shift of an ISO keyboard (`<` in a German
    /// layout), and the backtick key of an ANSI keyboard.
    static let standard = Self(keyCode: 50, modifiers: .command, isDefault: true)

    /// The user's choice. nil when the user turned the shortcut off.
    static var current: Self? {
        let key = "AppleSymbolicHotKeys" as CFString
        let all = CFPreferencesCopyAppValue(key, "com.apple.symbolichotkeys" as CFString) as? [String: Any]
        return parse(all?["27"] as? [String: Any])
    }

    /// `entry` is what System Settings writes. It writes none before the user
    /// changes the shortcut.
    static func parse(_ entry: [String: Any]?) -> Self? {
        guard let entry else { return .standard }
        guard (entry["enabled"] as? NSNumber)?.boolValue == true else { return nil }
        // The character, the key code and the modifiers.
        guard let parameters = (entry["value"] as? [String: Any])?["parameters"] as? [NSNumber], parameters.count == 3
        else { return .standard }
        let modifiers = NSEvent.ModifierFlags(rawValue: parameters[2].uintValue).intersection(counted)
        if parameters[1].uint16Value == standard.keyCode, modifiers == standard.modifiers { return .standard }
        return Self(keyCode: parameters[1].uint16Value, modifiers: modifiers, isDefault: false)
    }

    private static let counted: NSEvent.ModifierFlags = [.command, .control, .option]

    @MainActor
    func matches(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection(Self.counted) == modifiers else { return false }
        if event.keyCode == keyCode { return true }
        // The key types another character in some layouts (₩ in a Korean one).
        return isDefault && ["`", "~"].contains(
            HotkeyRegistry.commandKeyCharacter(for: event) ?? event.charactersIgnoringModifiers
        )
    }
}
