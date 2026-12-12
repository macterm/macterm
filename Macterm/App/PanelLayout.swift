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

    init(store: PanelLayoutStore) {
        self.store = store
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

    /// The arrangement for the panels that are there now
    /// (`PanelArrangement.resolve`).
    func arrangement(in palettes: CustomPaletteStore) -> PanelArrangement {
        let read = ExtensionPanel.read(palettes)
        return PanelArrangement.resolve(stored: stored, extensionOffers: read.panels.map(\.offer), settled: read.settled)
    }
}
