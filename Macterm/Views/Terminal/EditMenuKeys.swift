import AppKit
import GhosttyKit

/// The keys that the Edit menu's Copy and Paste show (issue 1146).
///
/// The key belongs to the view that gets the action: a terminal pane shows
/// ghostty's key of `copy_to_clipboard` and `paste_from_clipboard`
/// (`GhosttyKeyEquivalent`), or no key when ghostty has none. Any other view
/// (a Markdown pane, a text field) shows AppKit's ⌘C and ⌘V.
///
/// SwiftUI owns the items. It writes ⌘C and ⌘V on them only when it builds
/// them again, at an update of its menu state (a SwiftUI field that takes the
/// focus), and keeps a key that code set until then. So a key that one view
/// sets stays for the next view, until this owner sets it again. `sync()`
/// runs at each change of the view that gets the action (a terminal takes or
/// gives up the focus, another window becomes key), at a config reload, and
/// after SwiftUI adds items to a menu. Validation never sets a key.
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
        sync()
    }

    /// Sync at the next turn of the main queue, when the window has its new
    /// first responder. Many calls in one turn sync once.
    static func scheduleSync() {
        guard !syncPending else { return }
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
            let isTerminal = target(entry.selector) is GhosttyTerminalNSView
            for item in items(with: entry.selector, in: menu) {
                if isTerminal {
                    GhosttyKeyEquivalent.apply(action: entry.ghostty, in: config, to: item)
                } else if item.keyEquivalent != entry.key || item.keyEquivalentModifierMask != .command {
                    item.keyEquivalent = entry.key
                    item.keyEquivalentModifierMask = .command
                }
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
