import Foundation
@testable import Macterm
import Testing

/// The app's copy of `panels.yaml`: no file is the derived default, a file
/// is read when it changes, and a file that does not read keeps the last
/// arrangement that read.
@MainActor
struct PanelLayoutTests {
    private let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("PanelLayoutTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private var store: PanelLayoutStore { PanelLayoutStore(directoryURL: directory) }

    private static let moved = PanelArrangement(
        screen: [PanelArrangement.Placed(panel: "macterm/title", size: .small, cell: PanelLattice.Cell(column: 3, row: 1))],
        insights: ["macterm/recent"],
        seen: PanelOffer.builtIn.map(\.id)
    )

    /// Writes `text` with a modification date `seconds` from now, so a
    /// second write in the same second still counts as a change.
    private func write(_ text: String, seconds: TimeInterval) throws {
        try text.write(to: store.fileURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: seconds)], ofItemAtPath: store.fileURL.path)
    }

    @Test
    func with_no_file_there_is_no_stored_arrangement() {
        let layout = PanelLayout(store: store)
        layout.reloadIfChanged()
        #expect(layout.stored == nil)
    }

    @Test
    func a_file_is_read_when_it_changes() throws {
        let layout = PanelLayout(store: store)
        layout.reloadIfChanged()
        try write(PanelLayoutFile(Self.moved).yaml(), seconds: 10)
        layout.reloadIfChanged()
        #expect(layout.stored == Self.moved)
    }

    @Test
    func a_file_that_does_not_read_keeps_the_last_arrangement() throws {
        let layout = PanelLayout(store: store)
        try write(PanelLayoutFile(Self.moved).yaml(), seconds: 10)
        layout.reloadIfChanged()
        try write("screen: [", seconds: 20)
        layout.reloadIfChanged()
        #expect(layout.stored == Self.moved)
    }

    @Test
    func a_removed_file_is_the_derived_default_again() throws {
        let layout = PanelLayout(store: store)
        try write(PanelLayoutFile(Self.moved).yaml(), seconds: 10)
        layout.reloadIfChanged()
        try FileManager.default.removeItem(at: store.fileURL)
        layout.reloadIfChanged()
        #expect(layout.stored == nil)
    }

    @Test
    func an_edit_writes_the_file_and_takes_it_as_stored() throws {
        let layout = PanelLayout(store: store)
        try layout.write(Self.moved)
        #expect(layout.stored == Self.moved)
        guard case let .file(arrangement, _) = store.read() else {
            Issue.record("panels.yaml was not written")
            return
        }
        #expect(arrangement == Self.moved)
        // A second copy reads the same file: another window shows the edit.
        #expect(PanelLayout(store: store).stored == Self.moved)
    }

    @Test
    func a_file_that_does_not_read_is_marked_invalid() throws {
        try write("screen: [", seconds: 10)
        let layout = PanelLayout(store: store)
        #expect(layout.isInvalid)
        try layout.write(Self.moved)
        #expect(!layout.isInvalid)
    }
}
