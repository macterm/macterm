import AppKit
import GhosttyKit

/// The keys that the Edit menu's Copy and Paste show.
///
/// The key belongs to the view that gets the action. A terminal pane shows
/// ghostty's key of `copy_to_clipboard` and `paste_from_clipboard`
/// (`GhosttyKeyEquivalent`), or no key when ghostty has none. Any other view
/// (a Markdown pane, a text field) shows AppKit's ⌘C and ⌘V.
///
/// SwiftUI owns the items. AppKit matches a chord against the key on the
/// item, so the key must be on the item before the chord comes: it cannot be
/// found when the menu opens. A key that code sets stays on the item until
/// SwiftUI builds the items again. So this enum is the one writer, and
/// validation never sets a key. `sync()` runs when a terminal takes or gives
/// up the focus, when a window becomes key or stops being key, at a config
/// reload, and after SwiftUI adds or changes a Copy or Paste item.
@MainActor
enum EditMenuKeys {
    /// An Edit action whose key follows the view, with ghostty's action and
    /// AppKit's own key.
    struct Action {
        let selector: Selector
        let ghostty: String
        let key: String
    }

    static let actions = [
        Action(selector: #selector(NSText.copy(_:)), ghostty: "copy_to_clipboard", key: "c"),
        Action(selector: #selector(NSText.paste(_:)), ghostty: "paste_from_clipboard", key: "v"),
    ]

    private static var observers: [NSObjectProtocol] = []
    private static var syncPending = false

    static func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            .mactermConfigDidChange,
            NSMenu.didAddItemNotification,
        ]
        observers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { scheduleSync() }
            }
        }
        observers.append(center.addObserver(forName: NSMenu.didChangeItemNotification, object: nil, queue: .main) { note in
            let index = note.userInfo?["NSMenuItemIndex"] as? Int
            nonisolated(unsafe) let menu = note.object as? NSMenu
            MainActor.assumeIsolated {
                if changesCopyOrPaste(menu, at: index) { scheduleSync() }
            }
        })
        sync()
    }

    /// The change is to a Copy or Paste item. A sync writes only a key that
    /// is wrong, so its own changes do not start another sync.
    private static func changesCopyOrPaste(_ menu: NSMenu?, at index: Int?) -> Bool {
        guard let menu, let index, index >= 0, index < menu.numberOfItems,
              let action = menu.item(at: index)?.action
        else { return false }
        return actions.contains { $0.selector == action }
    }

    /// Sync at the next turn of the main queue, when the window has its new
    /// first responder. Many calls in one turn sync once. Nothing happens
    /// before `start()`, so a test host never writes its menu.
    static func scheduleSync() {
        guard !observers.isEmpty, !syncPending else { return }
        syncPending = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                syncPending = false
                sync()
            }
        }
    }

    static func sync() {
        guard let menu = NSApp.mainMenu else { return }
        apply(to: menu, config: GhosttyApp.shared.config) { selector in
            NSApp.target(forAction: selector, to: nil, from: nil)
        }
    }

    /// Set the key of each Copy and Paste item in `menu` and its submenus
    /// from the view that `target` gives for the item's action.
    static func apply(to menu: NSMenu, config: ghostty_config_t?, target: (Selector) -> Any?) {
        for entry in actions {
            let wanted = NSMenuItem(title: "", action: nil, keyEquivalent: entry.key)
            wanted.keyEquivalentModifierMask = .command
            if target(entry.selector) is GhosttyTerminalNSView {
                GhosttyKeyEquivalent.apply(action: entry.ghostty, in: config, to: wanted)
            }
            for item in items(with: entry.selector, in: menu)
                where item.keyEquivalent != wanted.keyEquivalent
                || item.keyEquivalentModifierMask != wanted.keyEquivalentModifierMask
            {
                item.keyEquivalent = wanted.keyEquivalent
                item.keyEquivalentModifierMask = wanted.keyEquivalentModifierMask
            }
        }
    }

    private static func items(with action: Selector, in menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { item -> [NSMenuItem] in
            var found = item.action == action ? [item] : []
            if let submenu = item.submenu { found += items(with: action, in: submenu) }
            return found
        }
    }
}
