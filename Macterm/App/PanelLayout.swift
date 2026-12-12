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
        switch store.read() {
        case .absent:
            stored = nil
        case let .file(arrangement, _):
            stored = arrangement
        case let .invalid(message):
            logger.error("\(PanelLayoutStore.filename, privacy: .public) not used: \(message.english, privacy: .public)")
        }
    }
}
