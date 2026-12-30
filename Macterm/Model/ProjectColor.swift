import SwiftUI

/// A project's optional color tag, drawn as a tint on the sidebar icons of
/// the project and of each of its tabs — and nowhere else, so a row with no
/// icon shows no tag.
///
/// Fixed system colors, not the ghostty palette: an identity color is the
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

    /// The system color of the tag.
    var color: Color {
        switch self {
        case .graphite: .gray
        case .red: .red
        case .orange: .orange
        case .yellow: .yellow
        case .green: .green
        case .cyan: .cyan
        case .blue: .blue
        case .purple: .purple
        case .pink: .pink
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
