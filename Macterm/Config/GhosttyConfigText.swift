import Foundation

/// Reads a single key out of raw ghostty config text.
///
/// Raw text, not the loaded C config, for the reason `ShellIntegrationFeatures`
/// spells out: some consumers need the value the user *stated*, and the C API
/// cannot distinguish "explicitly set to the default" from "never mentioned".
/// The text is a theme file, or for the one-time move the whole config of the
/// user, includes too.
enum GhosttyConfigText {
    /// The effective value of `key`, mirroring libghostty's own semantics:
    /// the last occurrence wins, and an **empty** value resets the key to its
    /// default rather than setting it to the empty string. Comments and blank
    /// lines are skipped, and one matched pair of surrounding double quotes is
    /// stripped. nil when the key is never set (or only reset).
    static func lastValue(of key: String, inConfigText text: String) -> String? {
        guard let last = values(of: key, inConfigText: text).last else { return nil }
        return last.isEmpty ? nil : last
    }

    /// Every value `key` is set to, in file order, with one matched pair of
    /// surrounding double quotes stripped; an empty string is a reset. For
    /// keys whose later lines build on earlier ones — `mouse-scroll-multiplier`'s
    /// partial `precision:` / `discrete:` form keeps the field it leaves out —
    /// the consumer needs the whole sequence, not just the last line.
    static func values(of key: String, inConfigText text: String) -> [String] {
        var result: [String] = []
        // Scalars, because "\r\n" is one Character, which is not "\n".
        for rawLine in text.unicodeScalars.split(separator: "\n") {
            let line = String(rawLine).trimmingCharacters(in: lineTrim)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let lineKey = line[line.startIndex ..< eq].trimmingCharacters(in: .whitespaces)
            guard lineKey == key else { continue }
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                value = String(value.dropFirst().dropLast())
            }
            result.append(value)
        }
        return result
    }

    /// The whitespace around a line, with the CR of a Windows line end.
    private static let lineTrim = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\r"))

    /// A packed-struct value (`bell-features`) when each of its flags is in
    /// `known`, with or without `no-`, else nil. libghostty refuses the
    /// whole line for one unknown flag (`parsePackedStruct`), and the key
    /// then keeps its value from before the line. A line that Macterm
    /// writes with the user's value in front must not carry such a value:
    /// it would refuse Macterm's flags too.
    static func validFlags(_ value: String, known: [String]) -> String? {
        let parts = value.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        let valid = parts.allSatisfy { known.contains($0.hasPrefix("no-") ? String($0.dropFirst(3)) : $0) }
        return valid ? value : nil
    }

    /// The bool literals ghostty's `parseBool` accepts (`src/cli/args.zig`).
    static let trueLiterals: Set<String> = ["1", "t", "T", "true"]
    static let falseLiterals: Set<String> = ["0", "f", "F", "false"]
}
