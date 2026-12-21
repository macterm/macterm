import AppKit
import SwiftUI

/// The plus button of the sidebar's part of the toolbar (Ethan, issue 1057):
/// New Project…, New Pinned Tab and New Scratch Tab, each with its keybind.
/// An AppKit pull-down button, because a SwiftUI menu item that shows a
/// keybind also registers the chord (`Macterm/Views/AGENTS.md`).
struct SidebarAddButton: NSViewRepresentable {
    let appState: AppState
    let projectStore: ProjectStore

    func makeCoordinator() -> SidebarAddMenu {
        SidebarAddMenu()
    }

    func makeNSView(context: Context) -> NSPopUpButton {
        let menu = context.coordinator
        menu.context = AppCommandContext(appState: appState, projectStore: projectStore)
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        button.isBordered = false
        button.imagePosition = .imageOnly
        (button.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        button.setAccessibilityLabel(String(
            localized: "sidebar.addButton.label",
            defaultValue: "Add",
            comment: "Accessibility label of the plus button of the sidebar's toolbar"
        ))
        button.menu = menu.makeMenu()
        return button
    }

    func updateNSView(_: NSPopUpButton, context: Context) {
        context.coordinator.context = AppCommandContext(appState: appState, projectStore: projectStore)
    }
}

/// The menu of `SidebarAddButton`, and its delegate.
@MainActor
final class SidebarAddMenu: NSObject, NSMenuDelegate {
    /// The commands of the menu, in order (Ethan, issue 1057).
    static let commands: [AppCommand] = [.newProject, .newPinnedTab, .newScratchTab]

    var context: AppCommandContext?

    /// The menu with only its face: the item that a pull-down button shows
    /// as its own image. `menuNeedsUpdate` adds the commands at each open.
    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        menu.addItem(Self.face())
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(Self.face())
        guard let context else { return }
        for item in Self.items(in: context) {
            menu.addItem(item)
        }
    }

    /// A closed menu keeps no key equivalents, so that the button cannot
    /// answer a chord. `menuNeedsUpdate` sets them again at the next open.
    func menuDidClose(_ menu: NSMenu) {
        for item in menu.items {
            item.keyEquivalent = ""
            item.keyEquivalentModifierMask = []
        }
    }

    /// The menu answers no chord: the keybinds that it shows belong to
    /// `KeyRouter` and the menu bar.
    func menuHasKeyEquivalent(
        _: NSMenu,
        for _: NSEvent,
        target _: AutoreleasingUnsafeMutablePointer<AnyObject?>,
        action _: UnsafeMutablePointer<Selector?>
    ) -> Bool {
        false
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

    /// New Project opens a screen of the palette, so its item has the
    /// ellipsis of the File menu's item.
    private static func title(of command: AppCommand, in context: AppCommandContext) -> String {
        command == .newProject ? String(localized: "New Project…") : command.title(in: context)
    }

    /// The item that the pull-down button shows: the plus image, no title.
    private static func face() -> NSMenuItem {
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(textStyle: .body, scale: .large))
        return item
    }
}
