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
    /// Gives the keys to the outline view under the click `event`. It does
    /// nothing when that outline view has the keys, or when no outline view
    /// is under the click.
    static func giveKeys(for event: NSEvent?) {
        guard let event, let window = event.window, let content = window.contentView else { return }
        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        guard let hit = content.hitTest(point),
              let outline = sequence(first: hit, next: { $0.superview }).first(where: { $0 is NSOutlineView })
        else { return }
        if window.firstResponder !== outline { window.makeFirstResponder(outline) }
    }
}
