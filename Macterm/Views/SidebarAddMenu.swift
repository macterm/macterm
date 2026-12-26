import AppKit
import SwiftUI

/// The menu of the plus button at the foot of the sidebar (`SidebarFooter`,
/// Ethan, issue 1057): New Project…, New Pinned Tab and New Scratch Tab, each
/// with its keybind. It is made at each press. A SwiftUI menu item that shows
/// a keybind also registers the chord. This menu is the `menu` of no view, so
/// it answers no chord, and `KeyRouter` stays the one owner of each chord.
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

    /// Opens the menu above `button`, the plus button, in the button's
    /// view. A menu that opened down had no room near the Dock, and AppKit
    /// moved it over the button (UI review 1184).
    static func popUp(in context: AppCommandContext, from button: NSView) {
        guard button.window != nil else { return }
        let menu = menu(in: context, for: button)
        menu.popUp(positioning: nil, at: corner(above: button, menuHeight: menu.size.height), in: button)
    }

    /// The menu with the light or dark look of `button`'s window, which can
    /// differ from the look of macOS (UI review 1196).
    static func menu(in context: AppCommandContext, for button: NSView) -> NSMenu {
        let menu = menu(in: context)
        menu.appearance = button.effectiveAppearance
        return menu
    }

    /// The top-left corner, in `button`'s coordinates, of a menu of
    /// `menuHeight` whose bottom edge is on the top edge of `button`.
    static func corner(above button: NSView, menuHeight: CGFloat) -> NSPoint {
        let frame = button.convert(button.bounds, to: nil)
        return button.convert(origin(above: frame, menuHeight: menuHeight), from: nil)
    }

    /// The top-left corner of a menu of `menuHeight` whose bottom edge is
    /// on the top edge of `button`, in the window's coordinates.
    static func origin(above button: NSRect, menuHeight: CGFloat) -> NSPoint {
        NSPoint(x: button.minX, y: button.maxY + menuHeight)
    }

    /// New Project opens a screen of the palette, so its item has the
    /// ellipsis of the File menu's item.
    private static func title(of command: AppCommand, in context: AppCommandContext) -> String {
        command == .newProject ? String(localized: "New Project…") : command.title(in: context)
    }
}

/// The plus button. It is an AppKit button, so that its menu opens on the
/// press (UI review 1196). The user can drag to an item and release, or
/// click and then pick. VoiceOver and Full Keyboard Access press it through
/// `performClick`.
struct SidebarAddButton: NSViewRepresentable {
    let title: String
    let onPress: (NSView) -> Void

    func makeNSView(context _: Context) -> PressButton {
        PressButton()
    }

    func updateNSView(_ button: PressButton, context _: Context) {
        button.onPress = onPress
        button.toolTip = title
        button.setAccessibilityLabel(title)
    }

    final class PressButton: NSButton {
        var onPress: ((NSView) -> Void)?

        init() {
            super.init(frame: .zero)
            isBordered = false
            imagePosition = .imageOnly
            image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(textStyle: .body))
            target = self
            action = #selector(press)
            // The button fills the hidden label's frame.
            setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) is not used")
        }

        /// A press in an inactive window also opens the menu.
        override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
            true
        }

        /// The menu tracks the mouse from the press. A release on an item
        /// picks it, and a quick click leaves the menu open.
        override func mouseDown(with _: NSEvent) {
            press()
        }

        @objc
        func press() {
            highlight(true)
            displayIfNeeded()
            onPress?(self)
            highlight(false)
        }
    }
}
