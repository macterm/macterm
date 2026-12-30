import AppKit
@testable import Macterm
import SwiftUI
import Testing

@MainActor
struct TerminalThemePopUpTests {
    private func filled(selection: String, catalog: TerminalThemeCatalog) -> NSPopUpButton {
        let popUp = TerminalThemePopUp(isLightSide: true, selection: .constant(selection), catalog: catalog)
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        TerminalThemePopUp.Coordinator(parent: popUp).fill(button)
        return button
    }

    private func themeItems(_ button: NSPopUpButton) -> [String: NSMenuItem] {
        Dictionary(uniqueKeysWithValues: button.itemArray.compactMap { item in
            (item.representedObject as? String).map { ($0, item) }
        })
    }

    /// The closed button has one item, with its swatch. The menu gets the
    /// themes when it opens, and a close with no choice leaves one item.
    @Test
    func the_menu_has_the_themes_only_while_it_is_open() async throws {
        let themes = ["One", "Two", "Three"].map { TerminalThemeCatalog.Theme(name: $0, themeText: "background = #000000\n") }
        let coordinator = TerminalThemePopUp.Coordinator(
            parent: TerminalThemePopUp(isLightSide: false, selection: .constant("Two"), catalog: .init(themes: themes))
        )
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        coordinator.button = button
        coordinator.showSelection()
        #expect(button.itemTitles == ["Two"])
        #expect(button.selectedItem?.image?.size == TerminalThemeSwatch.size)

        let menu = try #require(button.menu)
        coordinator.menuNeedsUpdate(menu)
        coordinator.menuWillOpen(menu)
        #expect(Set(themeItems(button).keys) == ["One", "Two", "Three"])
        #expect(button.titleOfSelectedItem == "Two")

        coordinator.menuDidClose(menu)
        for _ in 0 ..< 100 where button.numberOfItems > 1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(button.itemTitles == ["Two"])
    }

    /// Each theme with colors has its swatch, a theme whose colors Macterm
    /// cannot read has none, and VoiceOver reads the name only.
    @Test
    func each_theme_item_shows_its_swatch() {
        let light = TerminalThemeCatalog.Theme(name: "Light", themeText: "background = #fdf6e3\n")
        let named = TerminalThemeCatalog.Theme(name: "Named", themeText: "background = #fdf6e3\nforeground = red\n")
        let items = themeItems(filled(selection: "Light", catalog: .init(themes: [light, named])))
        #expect(items["Light"]?.image?.size == TerminalThemeSwatch.size)
        #expect(items["Light"]?.image?.accessibilityDescription == nil)
        #expect(items["Light"]?.title == "Light")
        #expect(items["Named"] != nil)
        #expect(items["Named"]?.image == nil)
    }

    /// A selected theme path that is in no folder has the swatch of its file.
    @Test
    func a_theme_path_shows_the_swatch_of_its_file() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("macterm-theme-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try "background = #fdf6e3\n".write(to: file, atomically: true, encoding: .utf8)
        let items = themeItems(filled(selection: file.path, catalog: .init(themes: [])))
        #expect(items[file.path]?.image?.size == TerminalThemeSwatch.size)
        #expect(themeItems(filled(selection: file.path + "-missing", catalog: .init(themes: [])))[file.path + "-missing"]?
            .image == nil)
    }

    /// In the closed button, the middle of the tile is about 0.5 pt above the
    /// middle of the lowercase letters of the name, as in a menu row, and the
    /// gap to the name is as wide as in a menu row (about 8 pt, measured in a
    /// render of an open menu).
    @Test
    func the_closed_button_centers_the_swatch_on_the_name() throws {
        let colors = TerminalThemeCatalog.Colors(background: 0xFF00FF, foreground: 0xFF00FF)
        let theme = TerminalThemeCatalog.Theme(name: "aceno", isLight: false, colors: colors)
        let button = filled(selection: "aceno", catalog: .init(themes: [theme]))
        button.frame = NSRect(origin: .zero, size: button.intrinsicContentSize)
        let window = NSWindow(contentRect: button.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView?.addSubview(button)
        let rep = try #require(button.bitmapImageRepForCachingDisplay(in: button.bounds))
        button.cacheDisplay(in: button.bounds, to: rep)
        let srgb = try #require(rep.converting(to: .sRGB, renderingIntent: .default))
        let data = try #require(srgb.bitmapData)
        let scale = CGFloat(srgb.pixelsWide) / button.bounds.width
        var tile: (minX: Int, maxX: Int, minY: Int, maxY: Int) = (.max, .min, .max, .min)
        var ink: (minX: Int, maxX: Int, minY: Int, maxY: Int) = (.max, .min, .max, .min)
        // The arrows are at the trailing end of the button.
        let textEnd = srgb.pixelsWide - Int(24 * scale)
        func pixel(_ x: Int, _ y: Int) -> UnsafeMutablePointer<UInt8> {
            data + y * srgb.bytesPerRow + x * srgb.samplesPerPixel
        }
        for y in 0 ..< srgb.pixelsHigh {
            for x in 0 ..< srgb.pixelsWide {
                let (red, green, blue) = (pixel(x, y)[0], pixel(x, y)[1], pixel(x, y)[2])
                if red > 200, blue > 200, green < 80 {
                    tile = (min(tile.minX, x), max(tile.maxX, x), min(tile.minY, y), max(tile.maxY, y))
                }
            }
        }
        try #require(tile.minX != .max)
        for y in 0 ..< srgb.pixelsHigh {
            for x in (tile.maxX + 2) ..< textEnd {
                let (red, green, blue, alpha) = (pixel(x, y)[0], pixel(x, y)[1], pixel(x, y)[2], pixel(x, y)[3])
                if alpha > 128, red < 120, green < 120, blue < 120 {
                    ink = (min(ink.minX, x), max(ink.maxX, x), min(ink.minY, y), max(ink.maxY, y))
                }
            }
        }
        try #require(tile.minX != .max && ink.minX != .max)
        let tileMiddle = CGFloat(tile.minY + tile.maxY + 1) / 2 / scale
        let letterMiddle = CGFloat(ink.minY + ink.maxY + 1) / 2 / scale
        // Rows go down, so a tile that is higher has a smaller middle.
        #expect(abs(letterMiddle - tileMiddle - 0.5) <= 0.25, "tile \(tileMiddle), letters \(letterMiddle)")
        let gap = CGFloat(ink.minX - tile.maxX - 1) / scale
        #expect((7 ... 9).contains(gap), "gap \(gap)")
    }
}
