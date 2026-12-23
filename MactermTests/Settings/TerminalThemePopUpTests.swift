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
}
