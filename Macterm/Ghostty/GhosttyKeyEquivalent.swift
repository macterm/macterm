import AppKit
import GhosttyKit

/// The key of a ghostty keybind as an `NSMenuItem` key equivalent, so that a
/// context menu item of a ghostty action (Copy, Paste, Jump to Top) shows the
/// key that the loaded config binds to it, as Ghostty.app's menus do.
///
/// `ghostty_config_trigger` gives the last single-key trigger of an action.
/// It gives a zero trigger (a physical `GHOSTTY_KEY_UNIDENTIFIED`) for an
/// action with no binding, for a binding that `unbind` removed, and for an
/// action bound only to a sequence (`ctrl+a>c`). Each of these shows no key.
/// A key that AppKit cannot show as one character shows no key too.
///
/// ghostty keeps performable bindings out of the reverse map, and its default
/// ⌘C and ⌘V are performable. For Copy and Paste it gives the dedicated Copy
/// and Paste keys, which no menu can show. So with the default config those
/// items show no key, as the Copy and Paste items of Ghostty.app do. A binding
/// of the user that is not performable (`ctrl+shift+c=copy_to_clipboard`)
/// shows.
@MainActor
enum GhosttyKeyEquivalent {
    /// Set the key equivalent of `item` from the trigger of `action` in
    /// `config`, or clear it.
    static func apply(action: String, in config: ghostty_config_t?, to item: NSMenuItem) {
        guard let config else {
            clear(item)
            return
        }
        apply(ghostty_config_trigger(config, action, UInt(action.utf8.count)), to: item)
    }

    static func apply(_ trigger: ghostty_input_trigger_s, to item: NSMenuItem) {
        guard let key = key(of: trigger) else {
            clear(item)
            return
        }
        item.keyEquivalent = key
        item.keyEquivalentModifierMask = modifiers(of: trigger.mods)
    }

    private static func clear(_ item: NSMenuItem) {
        item.keyEquivalent = ""
        item.keyEquivalentModifierMask = []
    }

    /// The character of the trigger's key, or nil when AppKit cannot show it.
    static func key(of trigger: ghostty_input_trigger_s) -> String? {
        switch trigger.tag {
        case GHOSTTY_TRIGGER_UNICODE:
            guard let scalar = UnicodeScalar(trigger.key.unicode) else { return nil }
            return String(scalar)
        case GHOSTTY_TRIGGER_PHYSICAL:
            return physicalKeys[trigger.key.physical.rawValue]
        default:
            return nil
        }
    }

    /// The four modifiers that a key equivalent can show. The side of a
    /// modifier and the lock keys do not show.
    static func modifiers(of mods: ghostty_input_mods_e) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if mods.rawValue & GHOSTTY_MODS_SHIFT.rawValue != 0 { flags.insert(.shift) }
        if mods.rawValue & GHOSTTY_MODS_CTRL.rawValue != 0 { flags.insert(.control) }
        if mods.rawValue & GHOSTTY_MODS_ALT.rawValue != 0 { flags.insert(.option) }
        if mods.rawValue & GHOSTTY_MODS_SUPER.rawValue != 0 { flags.insert(.command) }
        return flags
    }

    /// A physical key → the character of the key on a U.S. layout, the same
    /// table as Ghostty.app's menus. A key that is not here shows no key.
    private static let physicalKeys: [UInt32: String] = {
        var keys: [(ghostty_input_key_e, String)] = [
            (GHOSTTY_KEY_BACKQUOTE, "`"),
            (GHOSTTY_KEY_BACKSLASH, "\\"),
            (GHOSTTY_KEY_BRACKET_LEFT, "["),
            (GHOSTTY_KEY_BRACKET_RIGHT, "]"),
            (GHOSTTY_KEY_COMMA, ","),
            (GHOSTTY_KEY_EQUAL, "="),
            (GHOSTTY_KEY_MINUS, "-"),
            (GHOSTTY_KEY_PERIOD, "."),
            (GHOSTTY_KEY_QUOTE, "'"),
            (GHOSTTY_KEY_SEMICOLON, ";"),
            (GHOSTTY_KEY_SLASH, "/"),
            (GHOSTTY_KEY_BACKSPACE, "\u{8}"),
            (GHOSTTY_KEY_ENTER, "\r"),
            (GHOSTTY_KEY_SPACE, " "),
            (GHOSTTY_KEY_TAB, "\t"),
            (GHOSTTY_KEY_ESCAPE, "\u{1b}"),
            (GHOSTTY_KEY_DELETE, function(NSDeleteFunctionKey)),
            (GHOSTTY_KEY_END, function(NSEndFunctionKey)),
            (GHOSTTY_KEY_HOME, function(NSHomeFunctionKey)),
            (GHOSTTY_KEY_PAGE_DOWN, function(NSPageDownFunctionKey)),
            (GHOSTTY_KEY_PAGE_UP, function(NSPageUpFunctionKey)),
            (GHOSTTY_KEY_ARROW_DOWN, function(NSDownArrowFunctionKey)),
            (GHOSTTY_KEY_ARROW_LEFT, function(NSLeftArrowFunctionKey)),
            (GHOSTTY_KEY_ARROW_RIGHT, function(NSRightArrowFunctionKey)),
            (GHOSTTY_KEY_ARROW_UP, function(NSUpArrowFunctionKey)),
        ]
        let letters: [ghostty_input_key_e] = [
            GHOSTTY_KEY_A, GHOSTTY_KEY_B, GHOSTTY_KEY_C, GHOSTTY_KEY_D, GHOSTTY_KEY_E, GHOSTTY_KEY_F, GHOSTTY_KEY_G,
            GHOSTTY_KEY_H, GHOSTTY_KEY_I, GHOSTTY_KEY_J, GHOSTTY_KEY_K, GHOSTTY_KEY_L, GHOSTTY_KEY_M, GHOSTTY_KEY_N,
            GHOSTTY_KEY_O, GHOSTTY_KEY_P, GHOSTTY_KEY_Q, GHOSTTY_KEY_R, GHOSTTY_KEY_S, GHOSTTY_KEY_T, GHOSTTY_KEY_U,
            GHOSTTY_KEY_V, GHOSTTY_KEY_W, GHOSTTY_KEY_X, GHOSTTY_KEY_Y, GHOSTTY_KEY_Z,
        ]
        for (key, letter) in zip(letters, "abcdefghijklmnopqrstuvwxyz") {
            keys.append((key, String(letter)))
        }
        let digits: [ghostty_input_key_e] = [
            GHOSTTY_KEY_DIGIT_0, GHOSTTY_KEY_DIGIT_1, GHOSTTY_KEY_DIGIT_2, GHOSTTY_KEY_DIGIT_3, GHOSTTY_KEY_DIGIT_4,
            GHOSTTY_KEY_DIGIT_5, GHOSTTY_KEY_DIGIT_6, GHOSTTY_KEY_DIGIT_7, GHOSTTY_KEY_DIGIT_8, GHOSTTY_KEY_DIGIT_9,
        ]
        for (key, digit) in zip(digits, "0123456789") {
            keys.append((key, String(digit)))
        }
        let functionKeys: [ghostty_input_key_e] = [
            GHOSTTY_KEY_F1, GHOSTTY_KEY_F2, GHOSTTY_KEY_F3, GHOSTTY_KEY_F4, GHOSTTY_KEY_F5, GHOSTTY_KEY_F6,
            GHOSTTY_KEY_F7, GHOSTTY_KEY_F8, GHOSTTY_KEY_F9, GHOSTTY_KEY_F10, GHOSTTY_KEY_F11, GHOSTTY_KEY_F12,
        ]
        for (offset, key) in functionKeys.enumerated() {
            keys.append((key, function(NSF1FunctionKey + offset)))
        }
        return Dictionary(uniqueKeysWithValues: keys.map { ($0.0.rawValue, $0.1) })
    }()

    /// AppKit's function-key constants are in the Unicode private-use area.
    private static func function(_ code: Int) -> String {
        UnicodeScalar(UInt32(code)).map(String.init) ?? ""
    }
}
