import AppKit

/// Return and Cmd-Delete on the sidebar's rows (design 016, Ethan in issue
/// 0820: option A). Return renames the selected row. Cmd-Delete removes the
/// selection, with the rule of the menu's Remove (`AppState.requestRemove`).
/// The keys go to the sidebar while its `List` or outline view has the keys
/// of its window (`SidebarKeyResponder`).
enum SidebarKey: Equatable {
    case returnKey
    case commandDelete

    /// What a key does to the selection.
    enum Action: Equatable {
        case rename(SidebarItem)
        case remove(Set<SidebarItem>)
    }

    /// The modifiers that make a different chord. Caps Lock, the keypad
    /// and the function key do not.
    private static let chordModifiers: NSEvent.ModifierFlags = [.command, .shift, .option, .control]

    /// The key of an AppKit key event, or nil for any other key or chord.
    /// The keypad's Enter is not Return: the rows take Return only.
    static func of(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> SidebarKey? {
        let chord = modifiers.intersection(chordModifiers)
        switch keyCode {
        case 36: return chord.isEmpty ? .returnKey : nil
        case 51: return chord == .command ? .commandDelete : nil
        default: return nil
        }
    }

    /// The action of the key on `selection`, or nil when it does nothing:
    /// Return renames only one row, and Cmd-Delete needs a row.
    func action(on selection: Set<SidebarItem>) -> Action? {
        switch self {
        case .returnKey:
            guard selection.count == 1, let row = selection.first else { return nil }
            return .rename(row)
        case .commandDelete:
            return selection.isEmpty ? nil : .remove(selection)
        }
    }
}

/// Gives the sidebar the keys of its window after a click that selects a
/// row in our own code. A click on a `List` row's title goes to the title's
/// gesture (`InlineRenameClickTarget`), and the `List` does not take the
/// keys then.
@MainActor
enum SidebarKeyFocus {
    /// Gives the keys to `outline`, or to the outline view under the click
    /// when `outline` is nil. It does nothing when that view has the keys,
    /// or is in no window.
    ///
    /// SwiftUI can take the keys from the window when it applies the new
    /// selection, a turn or more later, and then no view has them (UI
    /// review 0836, and CI on an older macOS). So `outline` takes them
    /// again after the update, but only while no view has them: a pane or
    /// a field that took them keeps them.
    static func giveKeys(to outline: NSOutlineView?) {
        guard let outline = outline ?? under(NSApp.currentEvent), let window = outline.window else { return }
        if window.firstResponder !== outline { window.makeFirstResponder(outline) }
        for delay in [0.0, 0.15] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak outline, weak window] in
                guard let outline, let window, outline.window === window, hasNoKeyView(window) else { return }
                window.makeFirstResponder(outline)
            }
        }
    }

    /// Gives `outline` the keys when a click of the user changes its
    /// selection. The `List` selects a row by itself on a click away from
    /// the row's title (CI's Unit job: the top edge of a project row), and
    /// then it does not take the keys. AppKit posts the notification inside
    /// the click, so the current event is the click there. A selection that
    /// the app makes (Cmd-1, a new tab) comes with no click on `outline`,
    /// and takes nothing.
    static func followClicks(on outline: NSOutlineView) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(
            forName: NSOutlineView.selectionDidChangeNotification, object: outline, queue: nil
        ) { [weak outline] _ in
            MainActor.assumeIsolated {
                guard let outline, isClick(NSApp.currentEvent, on: outline) else { return }
                giveKeys(to: outline)
            }
        }
    }

    /// True when `event` is a press or release of the left button over
    /// `outline`.
    static func isClick(_ event: NSEvent?, on outline: NSOutlineView) -> Bool {
        guard let event, event.type == .leftMouseDown || event.type == .leftMouseUp,
              let window = outline.window, event.window === window
        else { return false }
        let shown = outline.visibleRect.intersection(outline.bounds)
        return shown.contains(outline.convert(event.locationInWindow, from: nil))
    }

    /// The outline view under the mouse event `event`, if any. The
    /// fallback when the probe of the `List` did not find its outline view
    /// yet.
    private static func under(_ event: NSEvent?) -> NSOutlineView? {
        guard let event, event.type == .leftMouseUp || event.type == .leftMouseDown,
              let content = event.window?.contentView
        else { return nil }
        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        guard let hit = content.hitTest(point) else { return nil }
        return sequence(first: hit, next: { $0.superview }).first { $0 is NSOutlineView } as? NSOutlineView
    }

    /// True when no view of `window` has its keys: the window itself is the
    /// first responder.
    static func hasNoKeyView(_ window: NSWindow) -> Bool {
        window.firstResponder == nil || window.firstResponder === window
    }
}
