import AppKit
import SwiftUI

/// The plus button of the sidebar's part of the toolbar (Ethan, issue 1057):
/// New Project…, New Pinned Tab and New Scratch Tab, each with its keybind.
/// A SwiftUI toolbar button that pops up an AppKit menu, as a context menu
/// does: a SwiftUI menu item that shows a keybind also registers the chord,
/// and a popped-up menu is in no view, so it answers no chord.
struct SidebarAddButton: View {
    let appState: AppState
    let projectStore: ProjectStore

    var body: some View {
        Button {
            SidebarAddMenu.popUp(in: AppCommandContext(appState: appState, projectStore: projectStore))
        } label: {
            Label(
                String(
                    localized: "sidebar.addButton.label",
                    defaultValue: "Add",
                    comment: "Accessibility label of the plus button of the sidebar's toolbar"
                ),
                systemImage: "plus"
            )
            .labelStyle(.iconOnly)
        }
    }
}

/// The toolbar of the sidebar column: the plus button, left of the sidebar
/// toggle (Ethan, UI review 1087). The `.automatic` placement keeps it in the
/// sidebar's part of the toolbar, so AppKit hides it with the column;
/// `.navigation` puts it at the leading edge of the window's toolbar, outside
/// that part. On macOS 26 and later the toggle is declared after it, so the
/// order is the plus button, then the toggle. Before macOS 26 SwiftUI cannot
/// move the toggle, and AppKit decides the order.
struct SidebarAddToolbar: ViewModifier {
    let isShown: Bool
    let appState: AppState
    let projectStore: ProjectStore

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.toolbar {
                if isShown {
                    ToolbarItem(placement: .automatic) {
                        SidebarAddButton(appState: appState, projectStore: projectStore)
                    }
                }
                DefaultToolbarItem(kind: .sidebarToggle, placement: .automatic)
            }
        } else {
            content.toolbar {
                if isShown {
                    ToolbarItem(placement: .automatic) {
                        SidebarAddButton(appState: appState, projectStore: projectStore)
                    }
                }
            }
        }
    }
}

/// The menu of `SidebarAddButton`, made at each click.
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
