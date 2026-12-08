import SwiftUI

/// A project path drawn as `Text`: the names with a dim `›` between them
/// (Ethan picked it from a comparison of separators, issue 0688). The text
/// is `Project.displayPathText`, so a palette highlight (scalar offsets in
/// that string) lines up with it. A plain string (an alert, a menu item,
/// Spotlight) has the same characters, in one color.
enum ProjectPathText {
    /// The text of `names`, top first. The separator is a letter of the text
    /// around it (its font, size, weight and baseline), in the dim color.
    /// `matched` holds scalar offsets of `Project.displayPathText(names)`: a
    /// matched letter is drawn in `matchedFont`, and a matched separator is
    /// drawn in the color of the text.
    @MainActor
    static func text(
        _ names: [String],
        matched: Set<Int> = [],
        matchedFont: Font? = nil
    ) -> Text {
        var parts: [Text] = []
        var offset = 0
        for (index, name) in names.enumerated() {
            if index > 0 {
                // " › ": the separator is the middle scalar.
                parts.append(Text(verbatim: " "))
                parts.append(separator(matched: matched.contains(offset + 1)))
                parts.append(Text(verbatim: " "))
                offset += 3
            }
            parts.append(Text(highlighted(name, from: offset, matched: matched, font: matchedFont)))
            offset += name.unicodeScalars.count
        }
        return join(parts)
    }

    /// `string` with the characters whose scalar offsets (counted from
    /// `start`) are in `matched` drawn in `font`. A character is matched
    /// when any of its scalars is. With no `font`, nothing is emphasized.
    static func highlighted(_ string: String, from start: Int = 0, matched: Set<Int>, font: Font?) -> AttributedString {
        guard let font, !matched.isEmpty else { return AttributedString(string) }
        var out = AttributedString()
        var run = ""
        var runMatched = false
        var offset = start
        func flush() {
            guard !run.isEmpty else { return }
            var part = AttributedString(run)
            if runMatched { part.font = font }
            out += part
            run = ""
        }
        for character in string {
            let scalars = character.unicodeScalars.count
            let isMatched = (offset ..< offset + scalars).contains { matched.contains($0) }
            if isMatched != runMatched {
                flush()
                runMatched = isMatched
            }
            run.append(character)
            offset += scalars
        }
        flush()
        return out
    }

    /// The separator between two names: `Project.displaySeparator` with no
    /// font of its own, so it takes the font of the text around it.
    @MainActor
    private static func separator(matched: Bool) -> Text {
        Text(verbatim: String(Project.displaySeparator))
            .foregroundStyle(matched ? MactermTheme.fg : MactermTheme.fgDim)
    }

    /// One `Text` of `parts`, in order. It builds the interpolation that
    /// `Text("\(a)\(b)")` builds (`Text + Text` is deprecated on macOS 26),
    /// with no literal, so the string catalog gets no entry for it.
    private static func join(_ parts: [Text]) -> Text {
        var interpolation = LocalizedStringKey.StringInterpolation(literalCapacity: 0, interpolationCount: parts.count)
        for part in parts {
            interpolation.appendInterpolation(part)
        }
        return Text(LocalizedStringKey(stringInterpolation: interpolation))
    }
}
