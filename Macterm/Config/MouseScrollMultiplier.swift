import Foundation

/// The two numbers of ghostty's `mouse-scroll-multiplier`: the scroll speed
/// settings (`TerminalBehavior`), and the parse of a user's value for the
/// copy of the settings.
///
/// Macterm keeps the numbers itself: the key is a Zig struct with no C
/// shape in `ghostty.h`, so `ghostty_config_get` has nothing to write into.
///
/// Macterm needs the number only to speak libghostty's own scroll language
/// back to it: a scroller drag is translated into the precision-scroll
/// deltas the core already accumulates (`ScrollAccumulator`), and the core
/// scales every one of them by `precision` on the way in. Nothing else here
/// reads it — a wheel event is forwarded untouched and the multiplier
/// applies inside ghostty exactly as it does in Ghostty.app (#393).
struct MouseScrollMultiplier: Equatable {
    static let key = "mouse-scroll-multiplier"

    /// ghostty's own defaults (`Config.MouseScrollMultiplier`).
    var precision: Double = 1
    var discrete: Double = 3

    static let `default` = MouseScrollMultiplier()

    /// Parses one value over `base`, as ghostty parses each line over the
    /// value of the lines before it: a bare number sets both, and
    /// `precision:X,discrete:Y` sets the fields that it names, so a line
    /// with one field keeps the other. A value with no number that ghostty
    /// takes keeps `base`, and an unknown field is ignored.
    static func parse(_ value: String?, over base: MouseScrollMultiplier = .default) -> MouseScrollMultiplier {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else {
            return .default
        }
        if let bare = Double(value) { return MouseScrollMultiplier(precision: bare, discrete: bare) }

        var result = base
        for field in value.split(separator: ",") {
            let parts = field.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, let number = Double(parts[1].trimmingCharacters(in: .whitespaces))
            else { continue }
            switch parts[0].trimmingCharacters(in: .whitespaces).lowercased() {
            case "precision": result.precision = number
            case "discrete": result.discrete = number
            default: continue
            }
        }
        return result
    }

    /// Every line of the key in the user's text, in order, from ghostty's
    /// defaults. An empty line resets to the defaults.
    static func resolve(userConfigText: String?) -> MouseScrollMultiplier {
        guard let text = userConfigText else { return .default }
        return GhosttyConfigText.values(of: key, inConfigText: text).reduce(.default) { parse($1, over: $0) }
    }
}
