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

    /// Opens the menu above `anchor`, the view behind the plus button, for a
    /// click, VoiceOver and Full Keyboard Access. A menu that opened down had
    /// no room near the Dock, and AppKit moved it over the button (UI review
    /// 1184). With no anchor in a window, it opens at the pointer.
    static func popUp(in context: AppCommandContext, above anchor: NSView?) {
        let menu = menu(in: context)
        guard let anchor, let window = anchor.window else {
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            return
        }
        let button = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        menu.popUp(positioning: nil, at: origin(above: button, menuHeight: menu.size.height), in: nil)
    }

    /// The top-left corner, in screen coordinates, of a menu of
    /// `menuHeight` whose bottom edge is on the top edge of `button`.
    static func origin(above button: NSRect, menuHeight: CGFloat) -> NSPoint {
        NSPoint(x: button.minX, y: button.maxY + menuHeight)
    }

    /// New Project opens a screen of the palette, so its item has the
    /// ellipsis of the File menu's item.
    private static func title(of command: AppCommand, in context: AppCommandContext) -> String {
        command == .newProject ? String(localized: "New Project…") : command.title(in: context)
    }
}

/// The AppKit view behind the plus button, so that its menu opens above the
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
