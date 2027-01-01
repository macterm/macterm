import Foundation
import os
import Yams

private let logger = Logger(subsystem: appBundleID, category: "CardLayoutStore")

// The arrangement of the cards (design 018): `~/.config/macterm/cards.yaml`,
// beside `widgets.yaml`. Macterm writes it, starting at the first edit of
// the arrangement, and the user can edit it. Schema `assets/cards.schema.json`:
//
//     screen:                      # the project screen, on the lattice
//       - card: macterm/project    # macterm/<name>, or <extension id>/<name>
//         size: wide               # small, medium, large or wide
//         column: 0                # the cell of its top-left corner, from
//         row: 0                   #   the top-left of the lattice (a row
//                                  #   is half a column high; Macterm
//                                  #   writes even rows only, issue 1580)
//     insights:                    # Project Insights, in order
//       - card: macterm/summary
//     seen: [docker/Containers]    # the cards that Macterm already knows
//
// `CardArrangement.resolve` applies the rules of `seen` and of an
// extension that is not installed.

/// The file itself.
struct CardLayoutFile: Codable, Equatable {
    struct ScreenEntry: Codable, Equatable {
        var card: String
        var size: CardSize
        var column: Int
        var row: Int

        /// The highest row that the file can name. A hand-edited file with
        /// a larger value does not read, so the lattice never overflows.
        static let lastRow = 999

        /// The highest column that the file can name. The lattice had 6
        /// columns before issue 0982, so a file of that time can name
        /// columns 4 and 5. Such a card draws as in a narrow window: at
        /// the first free cell, and its stored cell does not change.
        static let lastColumn = 5

        init(card: String, size: CardSize, column: Int, row: Int) {
            self.card = card
            self.size = size
            self.column = column
            self.row = row
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            card = try container.decode(String.self, forKey: .card)
            size = try container.decode(CardSize.self, forKey: .size)
            column = try container.decode(Int.self, forKey: .column)
            row = try container.decode(Int.self, forKey: .row)
            guard (0 ... Self.lastColumn).contains(column) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .column, in: container,
                    debugDescription: "column: \(column) is not 0 to \(Self.lastColumn)"
                )
            }
            guard (0 ... Self.lastRow).contains(row) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .row, in: container,
                    debugDescription: "row: \(row) is not 0 to \(Self.lastRow)"
                )
            }
        }
    }

    struct InsightsEntry: Codable, Equatable {
        var card: String
    }

    var screen: [ScreenEntry]?
    var insights: [InsightsEntry]?
    var seen: [String]?

    static let schemaModeline =
        "# yaml-language-server: $schema=https://macterm.thdxg.dev/schemas/cards.schema.json"

    init(_ arrangement: CardArrangement) {
        screen = arrangement.screen.map {
            ScreenEntry(card: $0.card, size: $0.size, column: $0.cell.column, row: $0.cell.row)
        }
        insights = arrangement.insights.map(InsightsEntry.init(card:))
        seen = arrangement.seen
    }

    var arrangement: CardArrangement {
        CardArrangement(
            screen: CardArrangement.onWholeCells((screen ?? []).map {
                CardArrangement.Placed(card: $0.card, size: $0.size, cell: CardLattice.Cell(column: $0.column, row: $0.row))
            }),
            insights: (insights ?? []).map(\.card),
            seen: seen ?? []
        )
    }

    static func parse(yaml: String) throws -> CardLayoutFile {
        do {
            return try YAMLDecoder().decode(CardLayoutFile.self, from: yaml)
        } catch {
            throw LayoutFileError.parse(underlying: error)
        }
    }

    func yaml() throws -> String {
        let encoder = YAMLEncoder()
        encoder.options.sortKeys = false
        encoder.options.allowUnicode = true
        return try "\(Self.schemaModeline)\n\(encoder.encode(self))"
    }
}

@MainActor
struct CardLayoutStore {
    static let filename = "cards.yaml"

    /// `~/.config/macterm`, as for `widgets.yaml`
    /// (`ProjectFileStore.configDirectoryURL`, so tests isolate it).
    let directoryURL: URL

    var fileURL: URL { directoryURL.appendingPathComponent(Self.filename) }

    enum ReadResult {
        /// No file, or an empty one: the arrangement is derived
        /// (`CardArrangement.derived`). An editor can empty the file for a
        /// short time when it saves. That is not "no cards".
        case absent
        case file(CardArrangement, text: String)
        /// Present but not valid. A caller writes nothing over it, so a
        /// typo in an edit is not lost.
        case invalid(BilingualMessage)
    }

    /// The name of the file before cards were called cards (issue 0964).
    static let oldFilename = "panels.yaml"

    var oldFileURL: URL { directoryURL.appendingPathComponent(Self.oldFilename) }

    /// Moves `panels.yaml` to `cards.yaml` one time, so an arrangement of
    /// that time stays. The entries of `screen:` and `insights:` get the key
    /// `card:` in place of `panel:`. The comments of the old file are not
    /// kept. A file that is not YAML moves as it is, so the user sees its
    /// error and the text is not lost. When `cards.yaml` is there, this
    /// does nothing: `cards.yaml` is the arrangement, and `panels.yaml`
    /// stays where it is.
    func moveOldFile() {
        let manager = FileManager.default
        guard manager.fileExists(atPath: oldFileURL.path), !manager.fileExists(atPath: fileURL.path) else { return }
        do {
            let text = try String(contentsOf: oldFileURL, encoding: .utf8)
            try Self.renamingOldKeys(text).write(to: fileURL, atomically: true, encoding: .utf8)
            try manager.removeItem(at: oldFileURL)
            logger.info("Moved \(Self.oldFilename, privacy: .public) to \(Self.filename, privacy: .public)")
        } catch {
            let reason = EnglishErrorText.describe(error)
            let move = "\(Self.oldFilename) to \(Self.filename)"
            logger.error("cannot move \(move, privacy: .public): \(reason, privacy: .public)")
        }
    }

    /// The text of `panels.yaml` with `card:` in place of `panel:` in each
    /// entry of `screen:` and `insights:`. Text that is not YAML, or that
    /// is empty, comes back as it is.
    nonisolated static func renamingOldKeys(_ text: String) -> String {
        guard let root = try? Yams.compose(yaml: text), case let .mapping(mapping) = root else { return text }
        let pairs = mapping.map { key, value -> (Node, Node) in
            guard ["screen", "insights"].contains(key.string), case let .sequence(entries) = value else { return (key, value) }
            let renamed = entries.map { entry -> Node in
                guard case let .mapping(fields) = entry else { return entry }
                return .mapping(Node.Mapping(fields.map { field, value in
                    (field.string == "panel" ? Node("card") : field, value)
                }))
            }
            return (key, .sequence(Node.Sequence(renamed)))
        }
        guard let body = try? Yams.serialize(node: .mapping(Node.Mapping(pairs)), allowUnicode: true) else { return text }
        return "\(CardLayoutFile.schemaModeline)\n\(body)"
    }

    func read() -> ReadResult {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return .absent }
        let text: String
        do {
            text = try String(contentsOf: fileURL, encoding: .utf8)
        } catch {
            return .invalid(BilingualMessage({ "could not read \(Self.filename): \($0)" }, error: error))
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .absent }
        do {
            return try .file(CardLayoutFile.parse(yaml: text).arrangement, text: text)
        } catch {
            return .invalid(BilingualMessage({ "\(Self.filename) is not valid: \($0)" }, error: error))
        }
    }

    /// Writes the file. Returns the exact text written, the caller's
    /// baseline to see an edit from outside.
    @discardableResult
    func write(_ arrangement: CardArrangement) throws -> String {
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let header = """
        # Managed by Macterm: the arrangement of the cards, the same for all
        # projects. You can edit it. A card in seen: and in no list stays
        # removed.
        """
        let text = try "\(header)\n\(CardLayoutFile(arrangement).yaml())"
        try text.write(to: fileURL, atomically: true, encoding: .utf8)
        logger.info("Wrote \(Self.filename, privacy: .public) with \(arrangement.screen.count, privacy: .public) screen cards")
        return text
    }
}
