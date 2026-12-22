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
        // The toolbar's own form of a button (a title and a symbol), as the
        // Project Insights button: the toolbar draws it as one round button.
        // A `Label` with `.iconOnly` in the item drew a wide pill whose right
        // half did nothing (UI review 1113).
        Button(
            String(
                localized: "sidebar.addButton.label",
                defaultValue: "Add",
                comment: "Accessibility label of the plus button of the sidebar's toolbar"
            ),
            systemImage: "plus"
        ) {
            SidebarAddMenu.popUp(in: AppCommandContext(appState: appState, projectStore: projectStore))
        }
    }
}

/// The toolbar of the sidebar column: the plus button and the sidebar toggle
/// in one glass bubble, plus on the left (Ethan, UI review 1137).
///
/// On macOS 26 and later the toggle is our own button, in one
/// `ToolbarItemGroup` with the plus button, and the system's toggle is
/// removed, so there is one toggle. It runs the Toggle Sidebar command, the
/// same as Cmd-backslash. The toolbar never puts the system's toggle in one
/// bubble with an item of ours, in either order. And
/// `DefaultToolbarItem(kind: .sidebarToggle)` in the sidebar column adds an
/// empty item 10 pt wide, which joined the plus button's bubble: the wide pill
/// and the sliver of UI reviews 1113 and 1137. A probe app on macOS 27.3
/// measured both. The flexible `ToolbarSpacer` puts the bubble at the
/// trailing edge of the sidebar, where the system's toggle was. With the
/// sidebar collapsed, SwiftUI puts the group next to the window buttons, and
/// only the toggle shows.
///
/// Before macOS 26 the toolbar has no bubbles. The system's toggle stays, and
/// the plus button is an item of its own. `isShown` is false while the
/// sidebar is collapsed or the setting is off. The item itself is then hidden
/// (`ToolbarContent.hidden`, macOS 15), because a collapsed sidebar moves an
/// item of the column to the `>>` overflow menu (UI review 1113). On macOS 14
/// the item leaves the toolbar.
struct SidebarAddToolbar: ViewModifier {
    let isShown: Bool
    let appState: AppState
    let projectStore: ProjectStore

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .toolbar(removing: .sidebarToggle)
                .toolbar {
                    ToolbarSpacer(.flexible)
                    ToolbarItemGroup(placement: .automatic) {
                        if isShown { SidebarAddButton(appState: appState, projectStore: projectStore) }
                        SidebarToggleButton(appState: appState, projectStore: projectStore)
                    }
                }
        } else if #available(macOS 15.0, *) {
            content.toolbar {
                item.hidden(!isShown)
            }
        } else {
            content.toolbar {
                if isShown { item }
            }
        }
    }

    private var item: some ToolbarContent {
        ToolbarItem(placement: .automatic) {
            SidebarAddButton(appState: appState, projectStore: projectStore)
        }
    }
}

/// The sidebar toggle of `SidebarAddToolbar` on macOS 26 and later: the
/// Toggle Sidebar command, with the symbol of the system's toggle.
struct SidebarToggleButton: View {
    let appState: AppState
    let projectStore: ProjectStore

    var body: some View {
        let context = AppCommandContext(appState: appState, projectStore: projectStore)
        let title = AppCommand.toggleSidebar.title(in: context)
        Button(title, systemImage: "sidebar.left") {
            AppCommand.toggleSidebar.action(in: context)?()
        }
        .help(title)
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
