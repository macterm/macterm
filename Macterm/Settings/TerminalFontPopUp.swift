import AppKit
import SwiftUI

/// The Font menu of Settings → Appearance → Terminal: a native pop-up
/// button, because a SwiftUI `Picker` draws its items in the menu font.
///
/// Each row is drawn in its own font. A move of the highlight changes nothing
/// in the app (Ethan, 2026-12-17: "let's not do font preview"). A choice
/// saves, and the reload gives the font to every pane.
struct TerminalFontPopUp: NSViewRepresentable {
    /// Empty is libghostty's built-in font.
    @Binding var selection: String
    let catalog: TerminalFontCatalog

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> FittingPopUpButton {
        let button = FittingPopUpButton(frame: .zero, pullsDown: false)
        button.target = context.coordinator
        button.action = #selector(Coordinator.choose(_:))
        button.menu?.delegate = context.coordinator
        context.coordinator.button = button
        context.coordinator.fill(button)
        return button
    }

    func updateNSView(_ button: FittingPopUpButton, context: Context) {
        let coordinator = context.coordinator
        let changed = coordinator.parent.catalog != catalog || coordinator.parent.selection != selection
        coordinator.parent = self
        // An open menu keeps its items: the close fills it.
        if changed {
            if coordinator.isOpen { coordinator.needsFill = true } else { coordinator.fill(button) }
        }
    }

    func sizeThatFits(_: ProposedViewSize, nsView button: FittingPopUpButton, context _: Context) -> CGSize? {
        button.selectionSize
    }

    @MainActor
    final class Coordinator: NSObject, NSMenuDelegate {
        var parent: TerminalFontPopUp
        weak var button: NSPopUpButton?
        private(set) var isOpen = false
        var needsFill = false

        init(parent: TerminalFontPopUp) {
            self.parent = parent
        }

        /// The items: the selection when the catalog does not have it (a font
        /// copied from the ghostty config, one that the user removed, or each
        /// font before the catalog is read), then the built-in font, then the
        /// families of the Mac.
        func fill(_ button: NSPopUpButton) {
            guard let menu = button.menu else { return }
            menu.removeAllItems()
            let size = NSFont.menuFont(ofSize: 0).pointSize
            let selection = parent.selection
            if !selection.isEmpty, !parent.catalog.families.contains(where: { $0.name == selection }) {
                menu.addItem(item(selection, value: selection, font: installedFont(selection, size: size)))
                menu.addItem(.separator())
            }
            // An installed copy of the built-in font draws its row.
            let builtIn = NSFont(name: "JetBrainsMono-Regular", size: size)
            menu.addItem(item(TerminalFontCatalog.builtInName, value: "", font: builtIn))
            menu.addItem(.separator())
            for family in parent.catalog.families {
                menu.addItem(item(family.name, value: family.name, font: NSFont(name: family.postScriptName, size: size)))
            }
            if let selected = menu.items.first(where: { $0.representedObject as? String == selection }) {
                button.select(selected)
            }
        }

        /// The regular font of the family, or nil when the Mac does not have
        /// it: CoreText then gives another family.
        private func installedFont(_ family: String, size: CGFloat) -> NSFont? {
            let font = NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: family]), size: size)
            return font?.familyName == family ? font : nil
        }

        private func item(_ title: String, value: String, font: NSFont?) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = value
            if let font {
                item.attributedTitle = NSAttributedString(string: title, attributes: [.font: font])
            }
            return item
        }

        func menuWillOpen(_: NSMenu) {
            isOpen = true
        }

        func menuDidClose(_: NSMenu) {
            isOpen = false
            guard needsFill, let button else { return }
            needsFill = false
            // The action comes after the close: fill on the next turn.
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.fill(button) }
            }
        }

        @objc
        func choose(_ sender: NSPopUpButton) {
            guard let value = sender.selectedItem?.representedObject as? String, value != parent.selection else { return }
            // The save reloads the config.
            parent.selection = value
        }
    }
}
