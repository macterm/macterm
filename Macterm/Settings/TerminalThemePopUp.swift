import AppKit
import SwiftUI

/// The Light theme or the Dark theme menu of Settings → Appearance →
/// Terminal: a native pop-up button, because SwiftUI's `Picker` does not
/// tell which item is highlighted.
///
/// The highlighted theme shows in all of the app (`GhosttyApp.previewTheme`),
/// for either menu, also when the Mac uses the other mode. A choice saves.
/// When the highlight leaves the items, or the menu closes with no choice,
/// the app goes back to the theme that it had. Nothing is written before a
/// choice. A short wait between moves keeps a fast sweep from loading each
/// theme on the way.
///
/// The closed button has only the selected theme. The menu gets the themes
/// when it opens: AppKit measures every item of the menu at each layout of the
/// button, which took 0.1 s for the 1250 themes (issue 1438).
///
/// The themes of the menu's side come first, then the others. Typing a name
/// selects it, as in any native menu. Each item, and the closed button, show
/// the theme's swatch in front of its name (`TerminalThemeSwatch`).
struct TerminalThemePopUp: NSViewRepresentable {
    /// True for the Light theme menu.
    let isLightSide: Bool
    @Binding var selection: String
    let catalog: TerminalThemeCatalog

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> FittingPopUpButton {
        let button = FittingPopUpButton(frame: .zero, pullsDown: false)
        button.target = context.coordinator
        button.action = #selector(Coordinator.choose(_:))
        button.menu?.delegate = context.coordinator
        context.coordinator.button = button
        context.coordinator.showSelection()
        return button
    }

    func updateNSView(_ button: FittingPopUpButton, context: Context) {
        let coordinator = context.coordinator
        let changed = coordinator.parent.catalog != catalog || coordinator.parent.selection != selection
        coordinator.parent = self
        guard changed else { return }
        if coordinator.isOpen { coordinator.fill(button) } else { coordinator.showSelection() }
    }

    func sizeThatFits(_: ProposedViewSize, nsView button: FittingPopUpButton, context _: Context) -> CGSize? {
        button.selectionSize
    }

    @MainActor
    final class Coordinator: NSObject, NSMenuDelegate {
        var parent: TerminalThemePopUp
        /// The wait between a move of the highlight and its preview.
        static let previewDelay: TimeInterval = 0.08
        weak var button: NSPopUpButton?
        private(set) var isOpen = false
        private var pending: Timer?
        private var didChoose = false
        /// The menu opens with the current theme highlighted. That
        /// highlight is no move of the user, so it shows nothing.
        private var isOpening = false

        init(parent: TerminalThemePopUp) {
            self.parent = parent
        }

        /// The one item of the closed button.
        func showSelection() {
            guard let button, let menu = button.menu else { return }
            menu.removeAllItems()
            let theme = parent.catalog.themes.first { $0.name == parent.selection }
            menu.addItem(item(parent.selection, colors: theme?.colors ?? TerminalThemeCatalog.colors(ofFile: parent.selection)))
            button.selectItem(at: 0)
        }

        /// The items: the selection when no folder has it (a theme path, with
        /// a swatch when its file can be read), then the themes of this side,
        /// then the others, each part under its header.
        func fill(_ button: NSPopUpButton) {
            guard let menu = button.menu else { return }
            menu.removeAllItems()
            let themes = parent.catalog.grouped(lightFirst: parent.isLightSide)
            if !parent.catalog.themes.contains(where: { $0.name == parent.selection }) {
                menu.addItem(item(parent.selection, colors: TerminalThemeCatalog.colors(ofFile: parent.selection)))
                menu.addItem(.separator())
            }
            let lightHeader = String(localized: "Light Themes", comment: "A header in the theme menus of Settings.")
            let darkHeader = String(localized: "Dark Themes", comment: "A header in the theme menus of Settings.")
            for (header, part) in [
                (parent.isLightSide ? lightHeader : darkHeader, themes.fitting),
                (parent.isLightSide ? darkHeader : lightHeader, themes.other),
            ] where !part.isEmpty {
                menu.addItem(.sectionHeader(title: header))
                for theme in part {
                    menu.addItem(item(theme.name, colors: theme.colors))
                }
            }
            if let selected = menu.items.first(where: { $0.representedObject as? String == parent.selection }) {
                button.select(selected)
            }
        }

        private func item(_ name: String, colors: TerminalThemeCatalog.Colors?) -> NSMenuItem {
            let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            item.representedObject = name
            item.image = colors.map(TerminalThemeSwatch.image)
            return item
        }

        func menuNeedsUpdate(_: NSMenu) {
            if let button, !isOpen { fill(button) }
        }

        /// Without this answer, AppKit fills the menu for each key with
        /// Command, to look for the key in it.
        func menuHasKeyEquivalent(
            _: NSMenu, for _: NSEvent, target _: AutoreleasingUnsafeMutablePointer<AnyObject?>,
            action _: UnsafeMutablePointer<Selector?>
        ) -> Bool {
            false
        }

        func menuWillOpen(_: NSMenu) {
            isOpen = true
            didChoose = false
            isOpening = true
        }

        /// A header, a separator or a place outside the items gives nil: the
        /// app goes back to its theme.
        func menu(_: NSMenu, willHighlight item: NSMenuItem?) {
            let name = item?.representedObject as? String
            defer { isOpening = false }
            if isOpening, name == parent.selection { return }
            schedulePreview(name)
        }

        /// The action comes after the close, so the way back waits one turn
        /// of the main queue for a choice.
        func menuDidClose(_: NSMenu) {
            isOpen = false
            pending?.invalidate()
            pending = nil
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.didChoose else { return }
                    GhosttyApp.shared.previewTheme(nil)
                    self.showSelection()
                }
            }
        }

        @objc
        func choose(_ sender: NSPopUpButton) {
            didChoose = true
            pending?.invalidate()
            pending = nil
            guard let name = sender.selectedItem?.representedObject as? String else { return }
            if name == parent.selection {
                GhosttyApp.shared.previewTheme(nil)
                showSelection()
            } else {
                // The save reloads the config, which ends the preview.
                parent.selection = name
            }
        }

        /// The timer runs in the common modes, so it fires while the menu
        /// tracks the pointer and the keys.
        private func schedulePreview(_ theme: String?) {
            pending?.invalidate()
            let timer = Timer(timeInterval: Self.previewDelay, repeats: false) { _ in
                MainActor.assumeIsolated { GhosttyApp.shared.previewTheme(theme) }
            }
            RunLoop.main.add(timer, forMode: .common)
            pending = timer
        }
    }
}
