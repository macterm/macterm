import AppKit

/// The size of the pop-up buttons of Settings → Appearance → Terminal
/// (`TerminalThemePopUp`, `TerminalFontPopUp`).
extension NSPopUpButton {
    /// The widest that the button gets for its name, so its row keeps space
    /// for the label. A longer name truncates. The width of the image of the
    /// selected item (a theme swatch) adds to it. The row has space for that
    /// width at the minimum width of the Settings window, but not for the gap
    /// after the image too, so a name with a swatch has a little less space.
    static let maxFittingWidth: CGFloat = 270

    /// The size that shows the selected item, as a SwiftUI `Picker` has in a
    /// grouped form. `intrinsicContentSize` is as wide as the widest item, so
    /// one long name in the list made the button as wide as the row. The open
    /// menu keeps the width of its widest item.
    var sizeFittingSelection: CGSize {
        guard let item = selectedItem?.copy() as? NSMenuItem else { return intrinsicContentSize }
        let single = NSPopUpButton(frame: .zero, pullsDown: false)
        single.controlSize = controlSize
        single.font = font
        single.menu?.addItem(item)
        single.select(item)
        let size = single.intrinsicContentSize
        let maximum = Self.maxFittingWidth + (item.image?.size.width ?? 0)
        return CGSize(width: min(size.width, maximum), height: size.height)
    }
}
