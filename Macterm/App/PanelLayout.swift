import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "PanelLayout")

/// The arrangement of the panels as the app draws it (design 018): what
/// `panels.yaml` stores, or nil while there is no file and the arrangement
/// is derived. One for all projects and windows.
@MainActor @Observable
final class PanelLayout {
    /// The file's arrangement; nil with no file. A file that does not read
    /// keeps the last arrangement that read, so a typo in an edit changes
    /// nothing on the screen.
    private(set) var stored: PanelArrangement?
    /// The file is there and does not read. An edit then writes nothing
    /// over it (`AppState.beginEditingPanels`), so the typo is not lost.
    private(set) var isInvalid = false
    @ObservationIgnored let store: PanelLayoutStore
    @ObservationIgnored private var readDate: Date?
    @ObservationIgnored private var hasRead = false

    /// Reads the file at once, so the first project screen draws the
    /// stored arrangement and not the default.
    init(store: PanelLayoutStore) {
        self.store = store
        reloadIfChanged()
    }

    /// Reads the file again when it changed since the last read. The project
    /// screen calls it when it shows, so an edit from outside shows there.
    func reloadIfChanged() {
        let date = try? store.fileURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        guard !hasRead || date != readDate else { return }
        hasRead = true
        readDate = date
        isInvalid = false
        switch store.read() {
        case .absent:
            stored = nil
        case let .file(arrangement, _):
            stored = arrangement
        case let .invalid(message):
            isInvalid = true
            logger.error("\(PanelLayoutStore.filename, privacy: .public) not used: \(message.english, privacy: .public)")
        }
    }

    /// Writes `arrangement` to the file (an edit of the panels), and takes it
    /// as the stored arrangement. The file's new date is the date of the
    /// last read, so the next `reloadIfChanged` does not read it again.
    func write(_ arrangement: PanelArrangement) throws {
        try store.write(arrangement)
        stored = arrangement
        isInvalid = false
        hasRead = true
        readDate = try? store.fileURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}
