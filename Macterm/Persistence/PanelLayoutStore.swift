import Foundation
import os
import Yams

private let logger = Logger(subsystem: appBundleID, category: "PanelLayoutStore")

// The arrangement of the panels (design 018): `~/.config/macterm/panels.yaml`,
// beside `widgets.yaml`. Macterm writes it, starting at the first edit of
// the arrangement, and the user can edit it. Schema `assets/panels.schema.json`:
//
//     screen:                      # the project screen, on the lattice
//       - panel: macterm/project   # macterm/<name>, or <extension id>/<name>
//         size: wide               # small, medium, large or wide
//         column: 0                # the cell of its top-left corner, from
//         row: 0                   #   the top-left of the lattice (a row
//                                  #   is half a column high)
//     insights:                    # Project Insights, in order
//       - panel: macterm/summary
//     seen: [docker/Containers]    # the panels that Macterm already added
//
// `PanelArrangement.resolve` applies the rules of `seen` and of an
// extension that is not installed.

/// The file itself.
struct PanelLayoutFile: Codable, Equatable {
    struct ScreenEntry: Codable, Equatable {
        var panel: String
        var size: PanelSize
        var column: Int
        var row: Int

        /// The highest row that the file can name. A hand-edited file with
        /// a larger value does not read, so the lattice never overflows.
        static let lastRow = 999

        /// The highest column that the file can name. The lattice had 6
        /// columns before issue 0982, so a file of that time can name
        /// columns 4 and 5. Such a panel draws as in a narrow window: at
        /// the first free cell, and its stored cell does not change.
        static let lastColumn = 5

        init(panel: String, size: PanelSize, column: Int, row: Int) {
            self.panel = panel
            self.size = size
            self.column = column
            self.row = row
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            panel = try container.decode(String.self, forKey: .panel)
            size = try container.decode(PanelSize.self, forKey: .size)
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
        var panel: String
    }

    var screen: [ScreenEntry]?
    var insights: [InsightsEntry]?
    var seen: [String]?

    static let schemaModeline =
        "# yaml-language-server: $schema=https://macterm.thdxg.dev/schemas/panels.schema.json"

    init(_ arrangement: PanelArrangement) {
        screen = arrangement.screen.map {
            ScreenEntry(panel: $0.panel, size: $0.size, column: $0.cell.column, row: $0.cell.row)
        }
        insights = arrangement.insights.map(InsightsEntry.init(panel:))
        seen = arrangement.seen
    }

    var arrangement: PanelArrangement {
        PanelArrangement(
            screen: (screen ?? []).map {
                PanelArrangement.Placed(panel: $0.panel, size: $0.size, cell: PanelLattice.Cell(column: $0.column, row: $0.row))
            },
            insights: (insights ?? []).map(\.panel),
            seen: seen ?? []
        )
    }

    static func parse(yaml: String) throws -> PanelLayoutFile {
        do {
            return try YAMLDecoder().decode(PanelLayoutFile.self, from: yaml)
        } catch {
            throw LayoutFileError.parse(underlying: error)
        }
    }

    func yaml() throws -> String {
        let encoder = YAMLEncoder()
        encoder.options.sortKeys = false
        return try "\(Self.schemaModeline)\n\(encoder.encode(self))"
    }
}

@MainActor
struct PanelLayoutStore {
    static let filename = "panels.yaml"

    /// `~/.config/macterm`, as for `widgets.yaml`
    /// (`ProjectFileStore.configDirectoryURL`, so tests isolate it).
    let directoryURL: URL

    var fileURL: URL { directoryURL.appendingPathComponent(Self.filename) }

    enum ReadResult {
        /// No file, or an empty one: the arrangement is derived
        /// (`PanelArrangement.derived`). An editor can empty the file for a
        /// short time when it saves. That is not "no panels".
        case absent
        case file(PanelArrangement, text: String)
        /// Present but not valid. A caller writes nothing over it, so a
        /// typo in an edit is not lost.
        case invalid(BilingualMessage)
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
            return try .file(PanelLayoutFile.parse(yaml: text).arrangement, text: text)
        } catch {
            return .invalid(BilingualMessage({ "\(Self.filename) is not valid: \($0)" }, error: error))
        }
    }

    /// Writes the file. Returns the exact text written, the caller's
    /// baseline to see an edit from outside.
    @discardableResult
    func write(_ arrangement: PanelArrangement) throws -> String {
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let header = """
        # Managed by Macterm: the arrangement of the panels, the same for all
        # projects. You can edit it. A panel in seen: and in no list stays
        # removed.
        """
        let text = try "\(header)\n\(PanelLayoutFile(arrangement).yaml())"
        try text.write(to: fileURL, atomically: true, encoding: .utf8)
        logger.info("Wrote \(Self.filename, privacy: .public) with \(arrangement.screen.count, privacy: .public) screen panels")
        return text
    }
}
