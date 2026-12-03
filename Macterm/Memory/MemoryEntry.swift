import Foundation

/// One finished command in a project's memory.
///
/// A structured record, never a copy of the scrollback: the command line,
/// where it ran, how it ended, and — for a failure only — a short tail of its
/// output. Every text field has gone through `MemoryRedaction`.
struct MemoryEntry: Codable, Equatable, Identifiable {
    var id = UUID()
    /// The command line as the shell sent it or as the prompt's input cells
    /// held it (`CommandEnd.command`). nil only in records from older builds:
    /// an end with no command is not recorded.
    var command: String?
    /// The shell's working directory when the command finished (OSC 7).
    var directory: String?
    /// The exit code, or nil when the shell reported none.
    var exitCode: Int?
    var finishedAt: Date
    /// Seconds.
    var duration: TimeInterval
    /// The last lines of a failed command's output, redacted and capped
    /// (`MemoryEntry.failureTailLines`, `failureTailBytes`). nil for a success.
    var failureTail: String?

    static let failureTailLines = 20
    static let failureTailBytes = 2048

    var startedAt: Date { finishedAt.addingTimeInterval(-duration) }

    enum Outcome: String, Codable {
        case success
        case failure
        case unknown
    }

    var outcome: Outcome {
        switch exitCode {
        case nil: .unknown
        case 0: .success
        default: .failure
        }
    }

    /// The last `failureTailLines` lines of `output`, at most
    /// `failureTailBytes` bytes, with trailing blank lines removed.
    static func tail(of output: String) -> String? {
        var lines = output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeLast()
        }
        guard !lines.isEmpty else { return nil }
        var tail = lines.suffix(failureTailLines).joined(separator: "\n")
        while tail.utf8.count > failureTailBytes, let newline = tail.firstIndex(of: "\n") {
            tail = String(tail[tail.index(after: newline)...])
        }
        if tail.utf8.count > failureTailBytes {
            tail = String(decoding: tail.utf8.suffix(failureTailBytes), as: UTF8.self)
        }
        return tail.isEmpty ? nil : tail
    }

    /// The END of a failure tail, as the failure card shows it: git,
    /// compilers and test runners print the error last. SwiftUI's
    /// `lineLimit` cuts the end of a text whatever its `truncationMode`,
    /// so the card gets text that already fits in `rows` rows of `columns`
    /// cells (`ProjectMemoryPanel.failureTailColumns`). The last lines that
    /// fit are kept, after a first row `…` when lines are left out. A last
    /// line that does not fit alone keeps its end, after a `…`.
    static func cardTail(_ tail: String, rows: Int, columns: Int) -> String {
        // `\n` scalars: a CRLF line end is one `Character`.
        let lines = tail.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { scalars in
            var line = Substring(scalars)
            if line.unicodeScalars.last == "\r" { line = Substring(line.unicodeScalars.dropLast()) }
            return String(line)
        }
        let counts = lines.map { wrappedRows($0, columns: columns) }
        guard counts.reduce(0, +) > rows else { return lines.joined(separator: "\n") }
        // One row is the marker.
        var budget = rows - 1
        var kept: [String] = []
        for (line, count) in zip(lines, counts).reversed() {
            guard count <= budget else { break }
            kept.insert(line, at: 0)
            budget -= count
        }
        if kept.isEmpty, let last = lines.last {
            // The last characters that fill the rows, after the marker.
            var end = ""
            for character in last.reversed() {
                guard wrappedRows("…" + String(character) + end, columns: columns) <= rows else { break }
                end = String(character) + end
            }
            return "…" + end
        }
        return (["…"] + kept).joined(separator: "\n")
    }

    /// The rows that `line` takes when it wraps at `columns` cells: at a
    /// space where it can, as `Text` wraps, else inside a word. A wide
    /// character (CJK, emoji) takes two cells. An empty line takes one row.
    static func wrappedRows(_ line: String, columns: Int) -> Int {
        var rows = 1
        var used = 0
        for word in line.split(separator: " ", omittingEmptySubsequences: false) {
            let width = word.reduce(0) { $0 + cells($1) }
            let space = used == 0 ? 0 : 1
            if used + space + width <= columns {
                used += space + width
                continue
            }
            if used > 0 {
                rows += 1
                used = 0
            }
            for character in word {
                let cells = cells(character)
                if used + cells > columns {
                    rows += 1
                    used = 0
                }
                used += cells
            }
        }
        return rows
    }

    /// The cells of a character in a monospaced font: two for an East
    /// Asian wide character or an emoji, else one.
    private static func cells(_ character: Character) -> Int {
        guard let scalar = character.unicodeScalars.first else { return 1 }
        if scalar.properties.isEmojiPresentation { return 2 }
        switch scalar.value {
        case 0x1100 ... 0x115F,
             0x2E80 ... 0xA4CF,
             0xAC00 ... 0xD7A3,
             0xF900 ... 0xFAFF,
             0xFE30 ... 0xFE4F,
             0xFF00 ... 0xFF60,
             0xFFE0 ... 0xFFE6,
             0x20000 ... 0x3FFFD:
            return 2
        default:
            return 1
        }
    }
}

/// A project's memory file: `<App Support>/Memory/<project id>.json`.
struct MemoryFile: Codable, Equatable {
    static let currentVersion = 1
    var version = MemoryFile.currentVersion
    /// Oldest first.
    var entries: [MemoryEntry] = []
    /// The last summary of the on-device model, kept with the records so
    /// that a relaunch shows it at once. Absent in a file from before it.
    var summary: StoredSummary?
}

/// A summary that the on-device model wrote (`ProjectMemorySummarizer`),
/// with the key of the records it is for (`ProjectMemoryDigest.key`).
struct StoredSummary: Codable, Equatable {
    var key: String
    var text: String
    var writtenAt: Date
    /// What the model suggested with the text. Absent in a file from before.
    var suggestions: [StoredSuggestion]?
}

struct StoredSuggestion: Codable, Equatable {
    var command: String
    var reason: String
}
