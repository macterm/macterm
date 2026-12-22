import AppKit
import os

private let logger = Logger(subsystem: appBundleID, category: "HotkeyMenuSync")

/// Keeps the menu bar's key equivalents in sync with the user's keybinds.
///
/// `AppCommandMenuItem` gives SwiftUI the current binding at each run of its
/// body (it reads `Preferences.hotkeyVersion`), but SwiftUI writes it to the
/// `NSMenuItem` only when it updates the menu, at an open. A chord typed while
/// the menu is closed meets the item before that, so `sync()` sets it at once.
/// The two write the same key. Before issue 1143, SwiftUI kept the binding of
/// the launch and put it back over this sync at the next update of the item.
///
/// That staleness was user-visible as a keybind that "didn't hot reload":
/// AppKit matches menu key equivalents *before* `KeyRouter`'s local event
/// monitor runs, so a cleared shortcut kept invoking its command from the
/// stale menu item even though `HotkeyRegistry` had already stopped matching
/// it. Only a relaunch rebuilt the menu.
///
/// The fix works one level down, on the real `NSMenuItem`s: `AppCommandMenuItem`
/// registers the title it renders, and `sync()` walks `NSApp.mainMenu` after a
/// rebind rewriting `keyEquivalent`/`keyEquivalentModifierMask` in place.
@MainActor
enum HotkeyMenuSync {
    /// Rendered menu title → the action supplying its shortcut. Populated by
    /// `AppCommandMenuItem` as SwiftUI builds the menu. Titles are unique per
    /// item; two menu entries for the same command (e.g. "New Project…" in the
    /// File menu and in the Project menu) register separately and both get synced.
    private static var actionsByTitle: [String: HotkeyAction] = [:]

    static func register(title: String, action: HotkeyAction) {
        actionsByTitle[title] = action
    }

    /// Rewrite every registered menu item's key equivalent from the current
    /// bindings. Cheap (a few dozen items) and only runs on a rebind.
    static func sync() {
        guard let mainMenu = NSApp.mainMenu else { return }
        var synced = 0
        for (title, action) in actionsByTitle {
            guard let item = findItem(titled: title, in: mainMenu) else { continue }
            apply(HotkeyRegistry.selectedShortcutString(for: action), to: item)
            synced += 1
        }
        logger.info("synced \(synced, privacy: .public) menu key equivalents")
    }

    /// Depth-first search for a menu item by exact title. AppKit nests the
    /// SwiftUI-authored items under their top-level menus, and the tree is
    /// small enough that a full walk per rebind is free.
    private static func findItem(titled title: String, in menu: NSMenu) -> NSMenuItem? {
        for item in menu.items {
            if item.title == title { return item }
            if let submenu = item.submenu, let found = findItem(titled: title, in: submenu) {
                return found
            }
        }
        return nil
    }

    /// Set (or clear) an item's key equivalent from the current binding of
    /// `action`. A context menu is built at each open, so its items get the
    /// binding of that moment and need no `sync()`.
    static func apply(_ action: HotkeyAction, to item: NSMenuItem) {
        apply(HotkeyRegistry.selectedShortcutString(for: action), to: item)
    }

    /// Set (or clear) an item's key equivalent from a Macterm shortcut string.
    /// An empty `keyEquivalent` is AppKit's "no shortcut" — that's what makes a
    /// cleared binding stop firing from the menu.
    static func apply(_ shortcut: String, to item: NSMenuItem) {
        guard let parsed = HotkeyRegistry.parseShortcut(shortcut),
              let key = keyEquivalentString(for: parsed.keyToken)
        else {
            item.keyEquivalent = ""
            item.keyEquivalentModifierMask = []
            return
        }
        item.keyEquivalent = key
        item.keyEquivalentModifierMask = parsed.modifiers
    }

    /// Macterm's key token → the single character AppKit wants. Named keys map
    /// to their control/function characters; everything else is already the
    /// literal character. Returns nil for a token AppKit can't express, which
    /// clears the shortcut rather than leaving a stale one behind.
    private static func keyEquivalentString(for token: String) -> String? {
        switch token {
        case "return",
             "enter": "\r"
        case "tab": "\t"
        case "space": " "
        case "escape": "\u{1b}"
        case "left": functionKey(NSLeftArrowFunctionKey)
        case "right": functionKey(NSRightArrowFunctionKey)
        case "up": functionKey(NSUpArrowFunctionKey)
        case "down": functionKey(NSDownArrowFunctionKey)
        default: token.count == 1 ? token : nil
        }
    }

    /// AppKit's arrow-key constants are in the Unicode private-use area and
    /// always form a valid scalar; the optional is an API artifact.
    private static func functionKey(_ code: Int) -> String? {
        UnicodeScalar(code).map(String.init)
    }
}
