import Carbon
import Foundation

/// The loaded `macos-option-as-alt` (the Option as Alt setting, `TerminalBehavior`), as the server's `session.key`
/// needs it (`pane.surface`). `pane key` encodes its chord in the session,
/// not in a surface, so the app tells the session which Option keys are Alt.
///
/// The raw values are ghostty's enum tag names.
enum MacosOptionAsAlt {
    /// An optional enum key, so it arrives as a bare tag pointer (`.tag`), and
    /// as nil when no config sets it.
    static let key = GhosttyConfigKey.tag("macos-option-as-alt")

    /// The value that libghostty uses. Unset means ghostty's default for the
    /// keyboard layout (`KeyboardLayout.detectOptionAsAlt`): `true` for the
    /// U.S. layouts, else `false`. An unknown value means `false`, as ghostty
    /// reads a value that it cannot parse.
    static func resolve(configValue: String?, layoutID: String?) -> MactermProtocol.OptionAsAlt {
        guard let configValue else {
            return usLayouts.contains(layoutID ?? "") ? .true : .false
        }
        return MactermProtocol.OptionAsAlt(rawValue: configValue) ?? .false
    }

    /// The layouts whose default is `true` (ghostty's `KeyboardLayout.mapAppleId`).
    private static let usLayouts: Set<String> = ["com.apple.keylayout.US", "com.apple.keylayout.USInternational"]

    /// The input source id of the keyboard layout now, as ghostty reads it
    /// (`TISCopyCurrentKeyboardLayoutInputSource`).
    static func currentLayoutID() -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
        // The property belongs to `source` (the Get rule): keep it alive
        // until the copy to a String.
        return withExtendedLifetime(source) {
            guard let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
            return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
        }
    }
}
