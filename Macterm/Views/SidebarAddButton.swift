import AppKit
import SwiftUI

/// The plus button of the sidebar's part of the toolbar (Ethan, issue 1057):
/// a pull-down menu of New Project…, New Pinned Tab and New Scratch Tab. It
/// is a toolbar item of the sidebar column (`MainWindow`), so AppKit hides
/// it with the column. Settings → Appearance turns it off
/// (`Preferences.showSidebarAddButton`).
///
/// It is AppKit's pull-down button, not a SwiftUI `Menu`, so that each item
/// can show its keybind (`HotkeyMenuSync`) and the menu still owns no chord.
/// A `.keyboardShortcut` in a SwiftUI menu can register the chord, and the
/// action would then have a second owner. The menu is made again at each
/// open (`menuNeedsUpdate`), with the bindings of that moment, and it tells
/// AppKit that it has no key equivalents (`menuHasKeyEquivalent`), so a
/// closed menu never answers a chord.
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
