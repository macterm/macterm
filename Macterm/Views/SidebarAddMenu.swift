import AppKit
import SwiftUI

/// The menu of the plus button at the foot of the sidebar (`SidebarFooter`,
/// Ethan, issue 1057): New Project…, New Pinned Tab and New Scratch Tab, each
/// with its keybind. It is made at each click. A SwiftUI menu item that shows
/// a keybind also registers the chord. This menu is in no view, so it answers
/// no chord, and `KeyRouter` stays the one owner of each chord.
@MainActor
enum SidebarAddMenu {
    /// The commands of the menu, in order (Ethan, issue 1057).
    static let commands: [AppCommand] = [.newProject, .newPinnedTab, .newScratchTab]

    static func menu(in context: AppCommandContext) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items(in: context) {
            menu.addItem(item)
        }
        return menu
    }

    /// One item for each command: its title, its keybind, and enabled when
    /// the command has an action now.
    static func items(in context: AppCommandContext) -> [NSMenuItem] {
        commands.map { command in
            let action = command.action(in: context)
            let item = SidebarOutlineMenu.item(title(of: command, in: context), isEnabled: action != nil) {
                action?()
            }
            if let hotkey = command.hotkeyAction {
                HotkeyMenuSync.apply(HotkeyRegistry.selectedShortcutString(for: hotkey), to: item)
            }
            return item
        }
    }

    /// Opens the menu under the button that the click hit. With no click
    /// (VoiceOver, Full Keyboard Access) it opens at the pointer.
    static func popUp(in context: AppCommandContext) {
        let menu = menu(in: context)
        guard let event = NSApp.currentEvent,
              [.leftMouseUp, .leftMouseDown].contains(event.type),
              let root = event.window?.contentView?.superview,
              let hit = root.hitTest(root.convert(event.locationInWindow, from: nil))
        else {
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            return
        }
        let anchor = control(containing: hit) ?? hit
        // A hit view wider than a button is not the button: open at the click.
        guard anchor.bounds.width <= 64 else {
            menu.popUp(positioning: nil, at: root.convert(event.locationInWindow, from: nil), in: root)
            return
        }
        let bottom = anchor.isFlipped ? anchor.bounds.maxY + 4 : anchor.bounds.minY - 4
        menu.popUp(positioning: nil, at: NSPoint(x: anchor.bounds.minX, y: bottom), in: anchor)
    }

    /// The button view around a hit view: the hit can be the symbol inside it.
    private static func control(containing view: NSView) -> NSView? {
        var current: NSView? = view
        while let candidate = current {
            if candidate is NSControl { return candidate }
            current = candidate.superview
        }
        return nil
    }

    /// New Project opens a screen of the palette, so its item has the
    /// ellipsis of the File menu's item.
    private static func title(of command: AppCommand, in context: AppCommandContext) -> String {
        command == .newProject ? String(localized: "New Project…") : command.title(in: context)
    }
}
