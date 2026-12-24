import AppKit
import GhosttyKit

/// Edit → Copy and Paste in a terminal pane.
///
/// The pane takes the standard `copy:` and `paste:` actions, so AppKit
/// enables the Edit menu's items through the responder chain. A Markdown pane
/// and a text field keep AppKit's own behavior. `EditMenuKeys` sets the keys
/// that the items show.
///
/// The chord stays ghostty's. The pane offers each chord to ghostty before
/// the menu (`performKeyEquivalent`). A chord can still reach `copy:` or
/// `paste:`: SwiftUI can put ⌘C on the item again after
/// `keybind = super+c=unbind`, and the open menu takes chords. Such a chord
/// goes back to ghostty, which runs its own binding or nothing. So no chord
/// runs twice, and an unbound chord does not copy.
///
/// The action reads `NSApp.currentEvent`. An Accessibility pick while that
/// event is still a chord with ⌘, ⌃ or ⌥ goes to ghostty too.
extension GhosttyTerminalNSView: NSMenuItemValidation {
    @objc
    func copy(_: Any?) {
        if let chord = EditMenuInvocation.chord(NSApp.currentEvent) {
            _ = performBinding(for: chord)
        } else {
            handleCopy()
        }
    }

    @objc
    func paste(_: Any?) {
        if let chord = EditMenuInvocation.chord(NSApp.currentEvent) {
            _ = performBinding(for: chord)
        } else {
            handlePaste()
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)):
            canCopy
        case #selector(paste(_:)):
            canPaste
        default:
            true
        }
    }

    /// Copy has something to copy: the pane has a selection. The Edit menu
    /// and the context menu both read it.
    var canCopy: Bool {
        surface.map(ghostty_surface_has_selection) ?? false
    }

    /// Paste has something to paste, into a pane with a surface.
    var canPaste: Bool {
        surface != nil && GhosttyCallbacks.hasPasteboardContent(in: pasteboard)
    }
}

/// How a menu item ran: by a chord or by a pick (a click, or Return in the
/// open menu).
enum EditMenuInvocation {
    /// The event when it is a chord with ⌘, ⌃ or ⌥, else nil.
    static func chord(_ event: NSEvent?) -> NSEvent? {
        guard let event, event.type == .keyDown else { return nil }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return flags.isDisjoint(with: [.command, .control, .option]) ? nil : event
    }
}
