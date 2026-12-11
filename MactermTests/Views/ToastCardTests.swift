import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// A toast is app UI: it draws with system colors, so a terminal theme does
/// not recolor its text or its border.
@MainActor
struct ToastCardTests {
    private static let card = ToastCard(toast: Toast(title: "Layout Saved", subtitle: "~/.config/macterm/projects/app.yaml"))

    @Test
    func the_terminal_theme_does_not_recolor_a_toast() throws {
        for scheme in [ColorScheme.light, .dark] {
            var drawings: [String: ViewPixels] = [:]
            var foregrounds: [NSColor] = []
            try BundledTheme.forEach(BundledTheme.lightAndDark) { theme in
                foregrounds.append(MactermTheme.nsFg)
                drawings[theme] = try ViewPixels(of: Self.card, scheme: scheme)
            }
            // The themes did change the theme colors that the toast read before.
            #expect(Set(foregrounds.map { $0.usingColorSpace(.sRGB)?.description ?? "" }).count == foregrounds.count)
            let first = try #require(drawings[BundledTheme.lightAndDark[0]])
            for (theme, drawing) in drawings {
                #expect(drawing == first, "\(scheme): \(theme) recolors the toast")
            }
        }
    }

    @Test
    func the_title_of_a_toast_is_the_primary_label_color() throws {
        try BundledTheme.forEach(["Dracula"]) { _ in
            // Dracula's foreground is near white: on white it would not show.
            #expect(try ViewPixels(of: Self.card, scheme: .light).darkest < 0.25)
        }
        try BundledTheme.forEach(["Catppuccin Latte"]) { _ in
            // Latte's foreground is dark: on black it would not show.
            #expect(try ViewPixels(of: Self.card, scheme: .dark).brightest > 0.75)
        }
    }
}
