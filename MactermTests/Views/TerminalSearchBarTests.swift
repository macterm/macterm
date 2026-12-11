import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The search bar of a pane is app UI: it draws with system colors, so a
/// terminal theme does not recolor its text, its field or its buttons.
@MainActor
struct TerminalSearchBarTests {
    private static func bar() -> some View {
        let state = TerminalSearchState()
        state.total = 12
        state.selected = 2
        return TerminalSearchBar(searchState: state, onNavigateNext: {}, onNavigatePrevious: {}, onClose: {})
            .frame(width: 360)
    }

    @Test
    func the_terminal_theme_does_not_recolor_the_search_bar() throws {
        for scheme in [ColorScheme.light, .dark] {
            var drawings: [String: ViewPixels] = [:]
            try BundledTheme.forEach(BundledTheme.lightAndDark) { theme in
                drawings[theme] = try ViewPixels(of: Self.bar(), scheme: scheme)
            }
            let first = try #require(drawings[BundledTheme.lightAndDark[0]])
            for (theme, drawing) in drawings {
                #expect(drawing.difference(from: first) < 0.02, "\(scheme): \(theme) recolors the search bar")
            }
        }
    }

    @Test
    func the_match_count_follows_the_color_scheme() throws {
        try BundledTheme.forEach(["Dracula"]) { _ in
            let pixels = try ViewPixels(of: Self.bar(), scheme: .light)
            #expect(pixels.darkest < 0.5)
        }
        try BundledTheme.forEach(["Catppuccin Latte"]) { _ in
            let pixels = try ViewPixels(of: Self.bar(), scheme: .dark)
            #expect(pixels.brightest > 0.5)
        }
    }
}
