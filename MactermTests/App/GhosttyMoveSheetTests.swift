import Foundation
@testable import Macterm
import Testing

/// When the sheet about the move of the Ghostty config shows, and its words.
@MainActor
struct GhosttyMoveSheetTests {
    private let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("ghostty-move-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent("ghostty-move.json")

    private func shown(_ change: (inout GhosttyMoveRecord) -> Void) throws -> GhosttyMoveRecord? {
        var record = GhosttyMoveRecord()
        change(&record)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try record.write(to: url)
        return present()
    }

    private func present() -> GhosttyMoveRecord? {
        let window = WindowState()
        TestModel.appState().presentGhosttyMoveIfNeeded(in: window, record: url)
        return window.ghosttyMove
    }

    @Test
    func a_move_that_copied_shows_until_it_is_seen() throws {
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let record = try shown {
            $0.outcome = .done
            $0.copied = ["terminal.font-size"]
        }
        #expect(record != nil)
        #expect(present() != nil, "a quit before the user closed it")
        GhosttyMoveRecord.markSeen(at: url)
        #expect(present() == nil)
        #expect(GhosttyMoveRecord.read(from: url)?.copied == ["terminal.font-size"])
    }

    @Test
    func a_user_with_no_ghostty_config_sees_nothing() throws {
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(try shown { $0.outcome = .done } == nil)
        #expect(try shown { $0.outcome = .settingsFromElsewhere } == nil)
    }

    @Test
    func no_record_shows_nothing() {
        #expect(present() == nil)
    }

    @Test
    func a_move_that_waits_shows_nothing() throws {
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(try shown { $0.foundConfig = true } == nil)
    }

    /// The value of a line that can hold a secret is not in the list, and
    /// the row does not invent one.
    @Test
    func a_row_has_the_key_with_no_hidden_value() {
        let lines = GhosttyMoveLine.parse("env = TOKEN=abc\nmystery abc\n", file: "/c")
        let rows = lines.map { GhosttyMoveText.title(of: GhosttyMoveItem($0, reason: .noSetting)) }
        #expect(rows.first == "env = TOKEN")
        #expect(rows.allSatisfy { $0?.contains("abc") == false })
        #expect(GhosttyMoveText.title(of: GhosttyMoveItem(file: "/c", reason: .fileNotRead)) == nil)
    }
}
