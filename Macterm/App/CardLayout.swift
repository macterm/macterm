import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "CardLayout")

/// The arrangement of the cards as the app draws it (design 018): what
/// `cards.yaml` stores, or nil while there is no file and the arrangement
/// is derived. One for all projects and windows.
@MainActor @Observable
final class CardLayout {
    /// The file's arrangement; nil with no file. A file that does not read
    /// keeps the last arrangement that read, so a typo in an edit changes
    /// nothing on the screen.
    private(set) var stored: CardArrangement?
    /// The file is there and does not read. An edit then writes nothing
    /// over it (`AppState.beginEditingCards`), so the typo is not lost.
    private(set) var isInvalid = false
    @ObservationIgnored let store: CardLayoutStore
    @ObservationIgnored private var readDate: Date?
    @ObservationIgnored private var hasRead = false

    /// Reads the file at once, so the first project screen draws the
    /// stored arrangement and not the default.
    init(store: CardLayoutStore) {
        self.store = store
        store.moveOldFile()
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
            logger.error("\(CardLayoutStore.filename, privacy: .public) not used: \(message.english, privacy: .public)")
        }
    }

    /// Writes `arrangement` to the file (an edit of the cards), and takes it
    /// as the stored arrangement. The file's new date is the date of the
    /// last read, so the next `reloadIfChanged` does not read it again.
    func write(_ arrangement: CardArrangement) throws {
        try store.write(arrangement)
        stored = arrangement
        isInvalid = false
        hasRead = true
        readDate = try? store.fileURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}
