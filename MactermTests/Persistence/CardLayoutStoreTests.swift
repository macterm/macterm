import Foundation
@testable import Macterm
import Testing

/// `~/.config/macterm/cards.yaml` (design 018 §6).
@MainActor
struct CardLayoutStoreTests {
    private func makeStore() -> (store: CardLayoutStore, dir: URL) {
        let dir = TestRunFolder.url
            .appendingPathComponent("macterm-tests-cards-\(UUID().uuidString)", isDirectory: true)
        return (CardLayoutStore(directoryURL: dir), dir)
    }

    private static let arrangement = CardArrangement(
        screen: [
            CardArrangement.Placed(card: "macterm/title", size: .small, cell: CardLattice.Cell(column: 0, row: 0)),
            CardArrangement.Placed(card: "docker/Containers", size: .large, cell: CardLattice.Cell(column: 3, row: 2)),
        ],
        insights: ["docker/Containers", "macterm/git"],
        seen: ["macterm/title", "docker/Containers", "github/Pull Requests"]
    )

    @Test
    func no_file_is_absent() {
        let (store, _) = makeStore()
        guard case .absent = store.read() else {
            Issue.record("expected .absent")
            return
        }
    }

    @Test
    func an_empty_file_is_absent_not_no_cards() throws {
        let (store, dir) = makeStore()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try " \n".write(to: store.fileURL, atomically: true, encoding: .utf8)
        guard case .absent = store.read() else {
            Issue.record("expected .absent for an empty file")
            return
        }
    }

    /// `panels.yaml` of the time before cards (issue 0964) moves to
    /// `cards.yaml` one time, with `card:` in place of `panel:`.
    @Test
    func the_old_file_moves_with_its_arrangement() throws {
        let (store, dir) = makeStore()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try """
        # yaml-language-server: $schema=https://macterm.thdxg.dev/schemas/panels.schema.json
        screen:
          - panel: docker/Containers
            size: large
            column: 2
            row: 4
          - { panel: macterm/project, size: wide, column: 0, row: 0 }
        insights:
          - panel: macterm/git
        seen: [docker/Containers, macterm/project, macterm/git]
        """.write(to: store.oldFileURL, atomically: true, encoding: .utf8)
        store.moveOldFile()
        #expect(!FileManager.default.fileExists(atPath: store.oldFileURL.path))
        guard case let .file(read, text) = store.read() else {
            Issue.record("expected .file")
            return
        }
        #expect(read == CardArrangement(
            screen: [
                CardArrangement.Placed(card: "docker/Containers", size: .large, cell: CardLattice.Cell(column: 2, row: 4)),
                CardArrangement.Placed(card: "macterm/project", size: .wide, cell: CardLattice.Cell(column: 0, row: 0)),
            ],
            insights: ["macterm/git"],
            seen: ["docker/Containers", "macterm/project", "macterm/git"]
        ))
        #expect(text.hasPrefix(CardLayoutFile.schemaModeline))
    }

    /// With `cards.yaml` there, the move does nothing: both files stay as
    /// they are.
    @Test
    func the_old_file_does_not_replace_a_new_one() throws {
        let (store, dir) = makeStore()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let text = try store.write(Self.arrangement)
        try "screen: []\n".write(to: store.oldFileURL, atomically: true, encoding: .utf8)
        store.moveOldFile()
        #expect(try String(contentsOf: store.fileURL, encoding: .utf8) == text)
        #expect(try String(contentsOf: store.oldFileURL, encoding: .utf8) == "screen: []\n")
    }

    /// An old file that is not YAML moves as it is, so its text is not lost
    /// and the new file shows the error.
    @Test
    func an_old_file_that_does_not_read_moves_as_it_is() throws {
        let (store, dir) = makeStore()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let broken = "screen: [ { panel: x\n"
        try broken.write(to: store.oldFileURL, atomically: true, encoding: .utf8)
        store.moveOldFile()
        #expect(try String(contentsOf: store.fileURL, encoding: .utf8) == broken)
        #expect(!FileManager.default.fileExists(atPath: store.oldFileURL.path))
        guard case .invalid = store.read() else {
            Issue.record("expected .invalid")
            return
        }
    }

    @Test
    func write_then_read_gives_the_same_arrangement() throws {
        let (store, _) = makeStore()
        let text = try store.write(Self.arrangement)
        #expect(text.contains(CardLayoutFile.schemaModeline))
        guard case let .file(read, readText) = store.read() else {
            Issue.record("expected .file")
            return
        }
        #expect(read == Self.arrangement)
        #expect(readText == text)
    }

    @Test
    func a_file_written_by_hand_reads() throws {
        let (store, dir) = makeStore()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try """
        screen:
          - { card: macterm/title, size: medium, column: 0, row: 0 }
        insights:
          - card: macterm/git
        """.write(to: store.fileURL, atomically: true, encoding: .utf8)
        guard case let .file(read, _) = store.read() else {
            Issue.record("expected .file")
            return
        }
        #expect(read.screen == [CardArrangement.Placed(card: "macterm/title", size: .medium, cell: CardLattice.Cell(column: 0, row: 0))])
        #expect(read.insights == ["macterm/git"])
        #expect(read.seen.isEmpty, "no seen: is an empty one")
    }

    /// A file of a Macterm where `wide` was half a cell high reads on
    /// whole cells, in the same order, with no gap (issue 1580). The layout
    /// is Ethan's own, as the 1574 clip writes it
    /// (`scripts/record-demos/desktop/08-project-cards.sh`): the cards
    /// under the project card go down one row, the large cards under them
    /// too.
    @Test
    func an_old_file_reads_on_whole_cells() throws {
        let (store, dir) = makeStore()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try """
        screen:
          - {card: macterm/project, size: wide, column: 0, row: 0}
          - {card: macterm/cpu, size: small, column: 0, row: 1}
          - {card: macterm/memory, size: small, column: 1, row: 1}
          - {card: macterm/network, size: small, column: 2, row: 1}
          - {card: github/Pull Requests, size: large, column: 0, row: 3}
          - {card: git/Branches, size: large, column: 2, row: 3}
        """.write(to: store.fileURL, atomically: true, encoding: .utf8)
        guard case let .file(read, _) = store.read() else {
            Issue.record("expected .file")
            return
        }
        func placed(_ card: String, _ size: CardSize, _ column: Int, _ row: Int) -> CardArrangement.Placed {
            CardArrangement.Placed(card: card, size: size, cell: CardLattice.Cell(column: column, row: row))
        }
        #expect(read.screen == [
            placed("macterm/project", .wide, 0, 0),
            placed("macterm/cpu", .small, 0, 2),
            placed("macterm/memory", .small, 1, 2),
            placed("macterm/network", .small, 2, 2),
            placed("github/Pull Requests", .large, 0, 4),
            placed("git/Branches", .large, 2, 4),
        ])
        #expect(CardArrangement.closingEmptyRows(read.screen) == read.screen, "no gap")
        // The new file keeps these rows, and an older Macterm reads every
        // card of it: the rows stay half rows.
        try store.write(read)
        guard case let .file(again, _) = store.read() else {
            Issue.record("expected .file")
            return
        }
        #expect(again.screen == read.screen)
    }

    /// The lattice had 6 columns before issue 0982. A file of that time
    /// still reads, and keeps its cells; the grid reflows them.
    @Test
    func a_file_of_the_six_column_lattice_reads() throws {
        let (store, dir) = makeStore()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "screen:\n  - { card: docker/Images, size: small, column: 5, row: 0 }\n"
            .write(to: store.fileURL, atomically: true, encoding: .utf8)
        guard case let .file(read, _) = store.read() else {
            Issue.record("expected .file")
            return
        }
        #expect(read.screen == [CardArrangement.Placed(card: "docker/Images", size: .small, cell: CardLattice.Cell(column: 5, row: 0))])
    }

    @Test
    func a_file_that_does_not_read_is_invalid() throws {
        let (store, dir) = makeStore()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let texts = [
            "screen: [",
            "screen:\n  - { card: macterm/title, size: huge, column: 0, row: 0 }\n",
            // A value out of the lattice would overflow it.
            "screen:\n  - { card: macterm/title, size: small, column: 9223372036854775807, row: 0 }\n",
            // Past the 6 columns of the lattice before issue 0982.
            "screen:\n  - { card: macterm/title, size: small, column: 6, row: 0 }\n",
            "screen:\n  - { card: macterm/title, size: small, column: -1, row: 0 }\n",
            "screen:\n  - { card: macterm/title, size: small, column: 0, row: 1000 }\n",
            "screen:\n  - { card: macterm/title, size: small, column: 0, row: -2 }\n",
        ]
        for text in texts {
            try text.write(to: store.fileURL, atomically: true, encoding: .utf8)
            guard case .invalid = store.read() else {
                Issue.record("expected .invalid for \(text)")
                continue
            }
        }
    }

    /// The keys that the store writes are the schema's.
    @Test
    func the_file_keys_are_the_schemas() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("assets/cards.schema.json")
        let schema = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        func keys(_ object: Any?) -> Set<String> {
            Set(((object as? [String: Any])?["properties"] as? [String: Any] ?? [:]).keys)
        }
        let defs = try #require(schema["$defs"] as? [String: Any])
        // The coding keys are the file's keys, in JSON as in YAML.
        let file = try #require(JSONSerialization
            .jsonObject(with: JSONEncoder().encode(CardLayoutFile(Self.arrangement))) as? [String: Any])
        #expect(Set(file.keys) == keys(schema))
        let screen = try #require((file["screen"] as? [[String: Any]])?.first)
        #expect(Set(screen.keys) == keys(defs["screenCard"]))
        let insights = try #require((file["insights"] as? [[String: Any]])?.first)
        #expect(Set(insights.keys) == keys(defs["insightsCard"]))
        let sizes = try #require(((defs["screenCard"] as? [String: Any])?["properties"] as? [String: Any])?["size"] as? [String: Any])
        #expect(sizes["enum"] as? [String] == CardSize.allCases.map(\.rawValue))
        #expect(schema["$id"] as? String == CardLayoutFile.schemaModeline.components(separatedBy: "$schema=").last)
    }
}
