import AppKit
import SwiftUI

/// Return and Cmd-Delete on the sidebar's rows (design 016, Ethan in issue
/// 0820: option A). Return renames the selected row. Cmd-Delete removes the
/// selection, with the rule of the menu's Remove (`AppState.requestRemove`).
/// The `List` and the outline view give their keys to this one rule.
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
    /// The keypad's Enter is not Return: SwiftUI's `List` does not get it
    /// as Return, and the two sidebars take the same keys.
    static func of(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> SidebarKey? {
        let chord = modifiers.intersection(chordModifiers)
        switch keyCode {
        case 36: return chord.isEmpty ? .returnKey : nil
        case 51: return chord == .command ? .commandDelete : nil
        default: return nil
        }
    }

    /// The key of a SwiftUI key press, or nil for any other key or chord.
    static func of(_ press: KeyPress) -> SidebarKey? {
        let chord = press.modifiers.intersection([.command, .shift, .option, .control] as EventModifiers)
        switch press.key {
        case .return: return chord.isEmpty ? .returnKey : nil
        case .delete: return chord == .command ? .commandDelete : nil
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
