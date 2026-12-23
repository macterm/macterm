import AppKit
import GhosttyKit

/// Edit → Copy and Paste in a terminal pane (issue 1146).
///
/// SwiftUI owns the Edit menu's items and builds them again, with ⌘C and ⌘V,
/// at each update of the menu, also before AppKit looks for a chord in it.
/// The pane takes the standard `copy:` and `paste:` actions, so AppKit
/// enables the items through the responder chain. A Markdown pane and a text
/// field keep AppKit's own behavior.
///
/// The validation sets the key that the menu shows to ghostty's key of the
/// action (`GhosttyKeyEquivalent`), or to no key when ghostty has none. The
/// chord itself stays ghostty's: the pane offers each chord to ghostty before
/// the menu (`performKeyEquivalent`). A chord that still reaches `copy:` or
/// `paste:` (SwiftUI's ⌘C after `keybind = super+c=unbind`, or a chord in the
/// open menu) goes back to ghostty, which runs its own binding or nothing. So
/// no chord runs twice, and an unbound chord does not copy.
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
            GhosttyKeyEquivalent.apply(action: "copy_to_clipboard", in: GhosttyApp.shared.config, to: item)
            return canCopy
        case #selector(paste(_:)):
            GhosttyKeyEquivalent.apply(action: "paste_from_clipboard", in: GhosttyApp.shared.config, to: item)
            return canPaste
        default:
            return true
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
