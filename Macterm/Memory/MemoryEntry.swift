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

    /// The rows of the failure card's tail: the card stays this tall.
    static let cardTailRows = 6
    /// The characters on one row of the failure card's tail: the card's
    /// text width (268 pt) over the advance of the caption's monospaced
    /// font (6 pt), rounded down, so a line wraps no later than counted.
    static let cardTailColumns = 42

    /// The END of a failure tail, as the failure card shows it: git,
    /// compilers and test runners print the error last. SwiftUI's
    /// `lineLimit` cuts the end of a text whatever its `truncationMode`,
    /// so the card gets text that already fits in `rows` rows. A line
    /// takes one row for each `columns` characters. The last lines that fit
    /// are kept, and a first row `…` marks the lines left out. A last line
    /// that does not fit alone keeps its end, after a `…`.
    static func cardTail(_ tail: String, rows: Int = cardTailRows, columns: Int = cardTailColumns) -> String {
        // `\n` scalars: a CRLF line end is one `Character`.
        let lines = tail.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { String(Substring($0)) }
        func rowCount(_ line: String) -> Int {
            max(1, (line.count + columns - 1) / columns)
        }
        guard lines.map(rowCount).reduce(0, +) > rows else { return tail }
        // One row is the marker.
        var budget = rows - 1
        var kept: [String] = []
        for line in lines.reversed() {
            let count = rowCount(line)
            guard count <= budget else { break }
            kept.insert(line, at: 0)
            budget -= count
        }
        if kept.isEmpty, let last = lines.last {
            return "…" + String(last.suffix(rows * columns - 1))
        }
        return (["…"] + kept).joined(separator: "\n")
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
