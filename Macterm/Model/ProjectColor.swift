import AppKit
import SwiftUI

/// A project's optional color tag, drawn as a tint on the sidebar icons of
/// the project and of each of its tabs — and nowhere else, so a row with no
/// icon shows no tag.
///
/// Fixed colors, not the ghostty palette: an identity color is the
/// same in every theme (root `AGENTS.md`, UI principles). Deriving them from the user's theme was tried
/// and is a trap: a theme puts any color in any ANSI slot (Rose Pine's "cyan"
/// is a rosy beige), and Rose Pine aliases its bright slots onto its base ones
/// (`9 == 1`, `13 == 5`), collapsing eight tags into six identical-looking.
///
/// The cases are the colors of System Settings → Appearance → Color, in that
/// order, and `cyan`, which macOS does not have (issue 1442).
///
/// `rawValue` is what the model stores (`color`), so renaming a case migrates
/// stored data. An unknown value reads as untagged, never as a wrong color.
enum ProjectColor: String, CaseIterable, Codable {
    case blue
    case purple
    case pink
    case red
    case orange
    case yellow
    case green
    case graphite
    /// Only a project that already has it keeps it (`choices`).
    case cyan

    /// The colors that a user can choose: those of macOS.
    static let choices = allCases.filter { $0 != .cyan }

    /// Title Case, matching the menu convention.
    var displayName: String {
        switch self {
        case .graphite: String(localized: "Graphite", comment: "Project color tag. Use the name that macOS has for this accent color.")
        case .red: String(localized: "Red", comment: "Project color tag")
        case .orange: String(localized: "Orange", comment: "Project color tag")
        case .yellow: String(localized: "Yellow", comment: "Project color tag")
        case .green: String(localized: "Green", comment: "Project color tag")
        case .cyan: String(localized: "Cyan", comment: "Project color tag")
        case .blue: String(localized: "Blue", comment: "Project color tag")
        case .purple: String(localized: "Purple", comment: "Project color tag")
        case .pink: String(localized: "Pink", comment: "Project color tag")
        }
    }

    var color: Color { Color(nsColor: nsColor) }

    /// The color of an icon in a sidebar row. On the accent-colored selection
    /// of a focused list (`backgroundProminence` is `.increased`) it is the
    /// white of the row's text, because the tag can be the same color as the
    /// selection (ui-review 1471).
    func iconColor(onProminentSelection: Bool) -> Color {
        onProminentSelection ? Color(nsColor: .alternateSelectedControlTextColor) : color
    }

    /// The accent color of macOS with this name, in light and in dark, and
    /// the system color for `cyan`, which is not an accent color.
    ///
    /// These are not the system colors (`systemPurple`, `systemPink`): those
    /// are brighter, and their pink and red look the same (ui-review 1464).
    /// AppKit has no public name for an accent color that is not the chosen
    /// one. The values are those of `NSColor.controlAccentColor` in sRGB on
    /// macOS 27.3, read with each accent color set (`-AppleAccentColor <n>`,
    /// and for Graphite also `-AppleAquaColorVariant 6`).
    var nsColor: NSColor {
        switch self {
        case .blue: Self.blueAccent
        case .purple: Self.purpleAccent
        case .pink: Self.pinkAccent
        case .red: Self.redAccent
        case .orange: Self.orangeAccent
        case .yellow: Self.yellowAccent
        case .green: Self.greenAccent
        case .graphite: Self.graphiteAccent
        case .cyan: .systemCyan
        }
    }

    // One object for each color, so that two `Color`s of a tag are equal.
    private static let blueAccent = accent(light: 0x007AFF, dark: 0x007AFF)
    private static let purpleAccent = accent(light: 0x953D96, dark: 0xA550A7)
    private static let pinkAccent = accent(light: 0xF74F9E, dark: 0xF74F9E)
    private static let redAccent = accent(light: 0xE0383E, dark: 0xFF5257)
    private static let orangeAccent = accent(light: 0xF7821B, dark: 0xF7821B)
    private static let yellowAccent = accent(light: 0xFFC726, dark: 0xFFC600)
    private static let greenAccent = accent(light: 0x62BA46, dark: 0x62BA46)
    private static let graphiteAccent = accent(light: 0x989898, dark: 0x8C8C8C)

    private static func accent(light: Int, dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat(rgb >> 16 & 0xFF) / 255,
                green: CGFloat(rgb >> 8 & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255,
                alpha: 1
            )
        }
    }
}

extension ProjectColor {
    /// The tag for a NEW project: least-used among `existing`, ties broken by
    /// `choices` order — so the first eight get distinct colors and only the
    /// ninth repeats. `min(by:)` keeps the earliest on a tie, which is what
    /// makes it deterministic.
    static func leastUsed(among existing: [ProjectColor?]) -> ProjectColor {
        var counts: [ProjectColor: Int] = [:]
        for color in choices {
            counts[color] = 0
        }
        for case let color? in existing {
            counts[color, default: 0] += 1
        }
        return choices.min { (counts[$0] ?? 0) < (counts[$1] ?? 0) } ?? .blue
    }
}
