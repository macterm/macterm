import AppKit

/// The size of the pop-up buttons of Settings → Appearance → Terminal
/// (`TerminalThemePopUp`, `TerminalFontPopUp`).
extension NSPopUpButton {
    /// The widest that the button gets, so its row keeps space for the label. A
    /// longer name truncates. Each theme name of ghostty fits (267 pt at most).
    static let maxFittingWidth: CGFloat = 270

    /// The size that shows the selected item, as a SwiftUI `Picker` has in a
    /// grouped form. `intrinsicContentSize` is as wide as the widest item, so
    /// one long name in the list made the button as wide as the row. The open
    /// menu keeps the width of its widest item.
    var sizeFittingSelection: CGSize {
        let size = intrinsicContentSize
        guard let item = selectedItem?.copy() as? NSMenuItem else { return size }
        let single = NSPopUpButton(frame: .zero, pullsDown: false)
        single.controlSize = controlSize
        single.font = font
        single.menu?.addItem(item)
        single.select(item)
        return CGSize(width: min(single.intrinsicContentSize.width, Self.maxFittingWidth), height: size.height)
    }
}
