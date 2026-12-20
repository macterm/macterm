import Foundation
@testable import Macterm
import Testing

/// `~/.config/macterm/panels.yaml` (design 018 §6).
@MainActor
struct PanelLayoutStoreTests {
    private func makeStore() -> (store: PanelLayoutStore, dir: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-tests-panels-\(UUID().uuidString)", isDirectory: true)
        return (PanelLayoutStore(directoryURL: dir), dir)
    }

    private static let arrangement = PanelArrangement(
        screen: [
            PanelArrangement.Placed(panel: "macterm/title", size: .small, cell: PanelLattice.Cell(column: 0, row: 0)),
            PanelArrangement.Placed(panel: "docker/Containers", size: .large, cell: PanelLattice.Cell(column: 3, row: 2)),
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
    func an_empty_file_is_absent_not_no_panels() throws {
        let (store, dir) = makeStore()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try " \n".write(to: store.fileURL, atomically: true, encoding: .utf8)
        guard case .absent = store.read() else {
            Issue.record("expected .absent for an empty file")
            return
        }
    }

    @Test
    func write_then_read_gives_the_same_arrangement() throws {
        let (store, _) = makeStore()
        let text = try store.write(Self.arrangement)
        #expect(text.contains(PanelLayoutFile.schemaModeline))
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
          - { panel: macterm/title, size: medium, column: 0, row: 0 }
        insights:
          - panel: macterm/git
        """.write(to: store.fileURL, atomically: true, encoding: .utf8)
        guard case let .file(read, _) = store.read() else {
            Issue.record("expected .file")
            return
        }
        #expect(read.screen == [PanelArrangement.Placed(panel: "macterm/title", size: .medium, cell: PanelLattice.Cell(column: 0, row: 0))])
        #expect(read.insights == ["macterm/git"])
        #expect(read.seen.isEmpty, "no seen: is an empty one")
    }

    /// The lattice had 6 columns before issue 0982. A file of that time
    /// still reads, and keeps its cells; the grid reflows them.
    @Test
    func a_file_of_the_six_column_lattice_reads() throws {
        let (store, dir) = makeStore()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "screen:\n  - { panel: docker/Images, size: small, column: 5, row: 0 }\n"
            .write(to: store.fileURL, atomically: true, encoding: .utf8)
        guard case let .file(read, _) = store.read() else {
            Issue.record("expected .file")
            return
        }
        #expect(read.screen == [PanelArrangement.Placed(panel: "docker/Images", size: .small, cell: PanelLattice.Cell(column: 5, row: 0))])
    }

    @Test
    func a_file_that_does_not_read_is_invalid() throws {
        let (store, dir) = makeStore()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let texts = [
            "screen: [",
            "screen:\n  - { panel: macterm/title, size: huge, column: 0, row: 0 }\n",
            // A value out of the lattice would overflow it.
            "screen:\n  - { panel: macterm/title, size: small, column: 9223372036854775807, row: 0 }\n",
            // Past the 6 columns of the lattice before issue 0982.
            "screen:\n  - { panel: macterm/title, size: small, column: 6, row: 0 }\n",
            "screen:\n  - { panel: macterm/title, size: small, column: -1, row: 0 }\n",
            "screen:\n  - { panel: macterm/title, size: small, column: 0, row: 1000 }\n",
            "screen:\n  - { panel: macterm/title, size: small, column: 0, row: -2 }\n",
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
            .appendingPathComponent("assets/panels.schema.json")
        let schema = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        func keys(_ object: Any?) -> Set<String> {
            Set(((object as? [String: Any])?["properties"] as? [String: Any] ?? [:]).keys)
        }
        let defs = try #require(schema["$defs"] as? [String: Any])
        // The coding keys are the file's keys, in JSON as in YAML.
        let file = try #require(JSONSerialization
            .jsonObject(with: JSONEncoder().encode(PanelLayoutFile(Self.arrangement))) as? [String: Any])
        #expect(Set(file.keys) == keys(schema))
        let screen = try #require((file["screen"] as? [[String: Any]])?.first)
        #expect(Set(screen.keys) == keys(defs["screenPanel"]))
        let insights = try #require((file["insights"] as? [[String: Any]])?.first)
        #expect(Set(insights.keys) == keys(defs["insightsPanel"]))
        let sizes = try #require(((defs["screenPanel"] as? [String: Any])?["properties"] as? [String: Any])?["size"] as? [String: Any])
        #expect(sizes["enum"] as? [String] == PanelSize.allCases.map(\.rawValue))
        #expect(schema["$id"] as? String == PanelLayoutFile.schemaModeline.components(separatedBy: "$schema=").last)
    }
}
