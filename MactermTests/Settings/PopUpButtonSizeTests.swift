import AppKit
@testable import Macterm
import Testing

@MainActor
struct PopUpButtonSizeTests {
    private let longName = String(repeating: "Long Font Name ", count: 8)

    private func button(_ titles: [String], font: NSFont? = nil, selected: Int = 0) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        for title in titles {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            if let font { item.attributedTitle = NSAttributedString(string: title, attributes: [.font: font]) }
            button.menu?.addItem(item)
        }
        button.selectItem(at: selected)
        return button
    }

    @Test
    func a_long_item_that_is_not_selected_does_not_widen_the_button() {
        let menu = button(["Menlo", longName])
        #expect(menu.sizeFittingSelection == button(["Menlo"]).intrinsicContentSize)
        #expect(menu.sizeFittingSelection.width < menu.intrinsicContentSize.width)
        #expect(menu.numberOfItems == 2)
    }

    @Test
    func the_font_of_the_selected_item_counts() throws {
        let font = try #require(NSFont(name: "Menlo-Regular", size: 20))
        let menu = button(["Menlo", longName], font: font)
        #expect(menu.sizeFittingSelection.width == button(["Menlo"], font: font).intrinsicContentSize.width)
        #expect(menu.sizeFittingSelection.width > button(["Menlo"]).intrinsicContentSize.width)
    }

    @Test
    func a_long_selected_item_stops_at_the_maximum() {
        let menu = button(["Menlo", longName], selected: 1)
        #expect(menu.sizeFittingSelection.width == NSPopUpButton.maxFittingWidth)
    }

    /// The swatch of a theme is part of the selected item, so the button
    /// makes space for it. The maximum grows by the width of the swatch, so
    /// a name has about the same space with its swatch.
    @Test
    func the_image_of_the_selected_item_counts() throws {
        let swatch = TerminalThemeSwatch.image(.ghosttyDefault)
        let plain = button(["Dracula"])
        let swatched = button(["Dracula"])
        swatched.itemArray.first?.image = swatch
        #expect(swatched.sizeFittingSelection.width >= plain.sizeFittingSelection.width + TerminalThemeSwatch.size.width)

        let long = button(["Rainbows and Unicorns Workbench"])
        try #require(long.sizeFittingSelection.width < NSPopUpButton.maxFittingWidth)
        long.itemArray.first?.image = swatch
        try #require(long.intrinsicContentSize.width > NSPopUpButton.maxFittingWidth)
        #expect(long.sizeFittingSelection.width == min(
            long.intrinsicContentSize.width,
            NSPopUpButton.maxFittingWidth + TerminalThemeSwatch.size.width
        ))

        let longer = button([longName], selected: 0)
        longer.itemArray.first?.image = swatch
        #expect(longer.sizeFittingSelection.width == NSPopUpButton.maxFittingWidth + TerminalThemeSwatch.size.width)
    }
}
