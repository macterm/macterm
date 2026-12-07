import AppKit

/// The context menu of the sidebar's outline view (design 016, step 2): the
/// rows of `SidebarMenu` as `NSMenuItem`s. The `List`'s menu is SwiftUI's;
/// the outline view's menu is AppKit's own, so a disabled item is only
/// `isEnabled`.
@MainActor
enum SidebarOutlineMenu {
    /// The rows that a menu acts on: the whole selection when the click is
    /// on a selected row, and only the clicked row when it is not. No rows
    /// for a click on the empty space. The `List` gives its menu the same
    /// set (`contextMenu(forSelectionType:)`).
    static func targets(clicked: SidebarItem?, selection: Set<SidebarItem>) -> Set<SidebarItem> {
        guard let clicked else { return [] }
        return selection.contains(clicked) ? selection : [clicked]
    }

    /// An item that runs `action` when the user picks it.
    static func item(_ title: String, isEnabled: Bool = true, action: @escaping @MainActor () -> Void) -> NSMenuItem {
        let handler = Handler(action)
        let item = NSMenuItem(title: title, action: #selector(Handler.perform(_:)), keyEquivalent: "")
        // The item keeps its handler: `target` is weak.
        item.representedObject = handler
        item.target = handler
        item.isEnabled = isEnabled
        return item
    }

    /// An item with a submenu of `items`. With no items, a disabled item.
    static func submenu(_ title: String, items: [NSMenuItem]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        guard !items.isEmpty else {
            item.isEnabled = false
            return item
        }
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        for child in items {
            menu.addItem(child)
        }
        item.submenu = menu
        return item
    }

    /// The Color submenu of a project: the palette of the tags, then None,
    /// as `ProjectColorMenu` draws it in the `List`. The palette is AppKit's
    /// own color-tag menu, which SwiftUI's palette picker also shows.
    static func colorItem(selection: ProjectColor?, onSelect: @escaping @MainActor (ProjectColor?) -> Void) -> NSMenuItem {
        let colors = ProjectColor.allCases
        let palette = NSMenu.palette(
            colors: colors.map { NSColor(MactermTheme.color(for: $0)) },
            titles: colors.map(\.displayName),
            onSelectionChange: { menu in
                MainActor.assumeIsolated {
                    guard let picked = menu.selectedItems.first, let index = menu.items.firstIndex(of: picked) else { return }
                    onSelect(colors[index])
                }
            }
        )
        // One color at a time: the picked item is the only selected item.
        palette.selectionMode = .selectOne
        for (index, color) in colors.enumerated() where color == selection {
            palette.items[index].state = .on
        }
        let title = String(localized: "Color")
        let paletteItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        paletteItem.submenu = palette
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        menu.addItem(paletteItem)
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "None")) { onSelect(nil) })
        let colorItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        colorItem.submenu = menu
        return colorItem
    }

    /// The object that runs the action of one item.
    @MainActor
    final class Handler: NSObject {
        let action: @MainActor () -> Void

        init(_ action: @escaping @MainActor () -> Void) {
            self.action = action
        }

        @objc
        func perform(_: NSMenuItem) {
            action()
        }
    }
}
