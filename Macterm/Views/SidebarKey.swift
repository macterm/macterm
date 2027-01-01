import AppKit

/// Return and Cmd-Delete on the sidebar's rows (design 016, Ethan in issue
/// 0820: option A). Return renames the selected row. Cmd-Delete removes the
/// selection, with the rule of the menu's Remove (`AppState.requestRemove`).
/// The keys go to the sidebar while its outline view has the keys of its
/// window (`SidebarKeyResponder`).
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

/// Gives the sidebar the keys of its window when the user changes its
/// selection (`SidebarOutline`), so that the arrows, Return and Cmd-Delete
/// go on to act on the rows (`SidebarKeyResponder`).
@MainActor
enum SidebarKeyFocus {
    /// Gives the keys to `outline`. It does nothing when that view has the
    /// keys, or is in no window.
    ///
    /// SwiftUI can take the keys from the window when it applies the new
    /// selection, a turn or more later, and then no view has them (UI
    /// review 0836, and CI on an older macOS). So `outline` takes them
    /// again after the update, but only while no view has them: a pane or
    /// a field that took them keeps them.
    static func giveKeys(to outline: SidebarOutlineView) {
        guard let window = outline.window else { return }
        let taker = Taker(outline)
        takers.setObject(taker, forKey: window)
        if window.firstResponder !== outline { window.makeFirstResponder(outline) }
        for delay in [0.0, 0.15] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak outline, weak window] in
                guard let window else { return }
                if delay > 0, takers.object(forKey: window) === taker { takers.removeObject(forKey: window) }
                guard let outline, outline.window === window, hasNoKeyView(window) else { return }
                window.makeFirstResponder(outline)
            }
        }
    }

    private final class Taker {
        weak var outline: SidebarOutlineView?
        init(_ outline: SidebarOutlineView) {
            self.outline = outline
        }
    }

    /// For each window, the rows that take the keys at this moment.
    private static let takers = NSMapTable<NSWindow, Taker>.weakToStrongObjects()

    /// The rows that have the keys of `window`, or that take them back: no
    /// view has them for a moment after a click (`giveKeys`), and a key of that
    /// moment must not get lost, or the terminal gets a part of a command.
    static func outline(in window: NSWindow) -> SidebarOutlineView? {
        if let outline = window.firstResponder as? SidebarOutlineView { return outline }
        guard hasNoKeyView(window), let taker = takers.object(forKey: window)?.outline, taker.window === window else { return nil }
        return taker
    }

    /// True when no view of `window` has its keys: the window itself is the
    /// first responder.
    static func hasNoKeyView(_ window: NSWindow) -> Bool {
        window.firstResponder == nil || window.firstResponder === window
    }
}
