import Foundation
import GhosttyKit

/// One line of a config file of ghostty that sets a key, as libghostty reads
/// it (`cli.args.LineIterator`).
struct GhosttyMoveLine: Equatable {
    let file: String
    let number: Int
    let key: String
    /// With no pair of quotes around it. nil for a line with no `=`.
    let value: String?
    /// libghostty refuses the line, so it does nothing.
    let isRejected: Bool

    /// The key with its name of now.
    var currentKey: String { GhosttyMoveKeys.newNames[key] ?? key }

    /// The line for another config. A bool with no value is `true`.
    var text: String {
        guard let value else { return "\(key) = true" }
        let needsQuotes = value.isEmpty || value.hasPrefix("\"") || value != value.trimmingCharacters(in: .whitespaces)
        return "\(key) = \(needsQuotes ? "\"\(value)\"" : value)"
    }

    /// The lines of `text`. A comment and an empty line set nothing.
    static func parse(_ text: String, file: String, rejected: Set<Int> = []) -> [GhosttyMoveLine] {
        // Scalars, because "\r\n" is one Character, which is not "\n".
        text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).enumerated().compactMap { index, scalars in
            let line = String(scalars).trimmingCharacters(in: CharacterSet(charactersIn: " \t\r"))
            guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t")) }
            var value = parts.count == 2 ? parts[1] : nil
            if let quoted = value, quoted.count >= 2, quoted.hasPrefix("\""), quoted.hasSuffix("\"") {
                value = String(quoted.dropFirst().dropLast())
            }
            return GhosttyMoveLine(
                file: file, number: index + 1, key: parts[0], value: value, isRejected: rejected.contains(index + 1)
            )
        }
    }

    /// The numbers of the lines of a file that libghostty refuses. It loads
    /// this one file only: no include, and never a default file of ghostty.
    @MainActor
    static func rejectedLines(ofFile path: String) -> Set<Int> {
        guard let config = ghostty_config_new() else { return [] }
        defer { ghostty_config_free(config) }
        path.withCString { ghostty_config_load_file(config, $0) }
        let start = "\(path):"
        return Set((0 ..< ghostty_config_diagnostics_count(config)).compactMap { index in
            let message = String(cString: ghostty_config_get_diagnostic(config, index).message)
            guard message.hasPrefix(start) else { return nil }
            return Int(message.dropFirst(start.count).prefix { $0.isNumber })
        })
    }
}
