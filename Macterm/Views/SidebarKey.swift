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
