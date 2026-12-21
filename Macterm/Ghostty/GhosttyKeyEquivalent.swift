import AppKit
import GhosttyKit

/// The key of a ghostty keybind as an `NSMenuItem` key equivalent. A context
/// menu item of a ghostty action (Copy, Paste, Jump to Top) shows the key that
/// the loaded config binds to that action.
///
/// `ghostty_config_menu_trigger` (fork patch 0034) gives the trigger. It is
/// `ghostty_config_trigger` with performable bindings: ghostty's default ⌘C
/// and ⌘V are performable, and `ghostty_config_trigger` gives only the Copy
/// and Paste keys of some keyboards for them, which a menu cannot show. The
/// menu trigger is the trigger of `ghostty_config_trigger` when it has
/// modifiers. Otherwise it is the last single-key trigger of the action with
/// modifiers, performable or not. For an action with no binding, a binding
/// that `unbind` removed, or a binding that is only a sequence (`ctrl+a>c`),
/// it gives a zero trigger. Each of these shows no key.
///
/// A context menu's key equivalent acts only while the menu is open. The
/// pane's own key handling still performs the binding, with its performable
/// rule.
///
/// A physical key of the writing system (a letter, a digit, a punctuation
/// key) types a different character on each layout. Ghostty.app translates it
/// through the current layout. Macterm shows no key for it, because a fixed
/// table would show a character that the key does not type. A named key
/// (an arrow, Home, End, a function key) shows.
@MainActor
enum GhosttyKeyEquivalent {
    /// Set the key equivalent of `item` from the trigger of `action` in
    /// `config`, or clear it.
    static func apply(action: String, in config: ghostty_config_t?, to item: NSMenuItem) {
        guard let config else {
            clear(item)
            return
        }
        apply(ghostty_config_menu_trigger(config, action, UInt(action.utf8.count)), to: item)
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

    /// The character of the trigger's key, or nil when a menu cannot show it.
    /// A unicode key is lowercased: AppKit reads an uppercase key equivalent
    /// as a chord with Shift.
    static func key(of trigger: ghostty_input_trigger_s) -> String? {
        switch trigger.tag {
        case GHOSTTY_TRIGGER_UNICODE:
            guard let scalar = UnicodeScalar(trigger.key.unicode) else { return nil }
            return String(scalar).lowercased()
        case GHOSTTY_TRIGGER_PHYSICAL:
            return namedKeys[trigger.key.physical.rawValue]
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

    /// The physical keys that type the same thing on every layout, and their
    /// AppKit key equivalents.
    private static let namedKeys: [UInt32: String] = {
        var keys: [(ghostty_input_key_e, String)] = [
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
