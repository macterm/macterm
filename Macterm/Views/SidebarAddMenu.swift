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
            return SidebarOutlineMenu.item(
                title(of: command, in: context),
                isEnabled: action != nil,
                hotkey: command.hotkeyAction
            ) {
                action?()
            }
        }
    }

    /// Opens the menu under `anchor`, the view behind the plus button. This
    /// is the same for a click, VoiceOver and Full Keyboard Access. With no
    /// anchor in a window, it opens at the pointer.
    static func popUp(in context: AppCommandContext, under anchor: NSView?) {
        let menu = menu(in: context)
        guard let anchor, anchor.window != nil else {
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            return
        }
        let bottom = anchor.isFlipped ? anchor.bounds.maxY : anchor.bounds.minY
        menu.popUp(positioning: nil, at: NSPoint(x: anchor.bounds.minX, y: bottom), in: anchor)
    }

    /// New Project opens a screen of the palette, so its item has the
    /// ellipsis of the File menu's item.
    private static func title(of command: AppCommand, in context: AppCommandContext) -> String {
        command == .newProject ? String(localized: "New Project…") : command.title(in: context)
    }
}

/// The AppKit view behind the plus button, so that its menu opens under the
/// button (`SidebarAddMenu.popUp`). A SwiftUI button has no view of its own.
/// The view takes no mouse input.
struct SidebarAddMenuAnchor: NSViewRepresentable {
    /// Holds the view for the button's action.
    @MainActor
    final class Reference {
        weak var view: NSView?
    }

    let reference: Reference

    func makeNSView(context _: Context) -> NSView {
        let view = AnchorView()
        reference.view = view
        return view
    }

    func updateNSView(_ view: NSView, context _: Context) {
        reference.view = view
    }

    private final class AnchorView: NSView {
        override func hitTest(_: NSPoint) -> NSView? {
            nil
        }
    }
}
