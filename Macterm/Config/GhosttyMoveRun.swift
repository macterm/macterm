import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "GhosttyMove")

/// What Macterm keeps about the one-time move of the Ghostty config: whether
/// it is done, and the list for the user. It is a file of this Mac, in the
/// app's data folder, and only the user can read it.
struct GhosttyMoveRecord: Codable, Equatable, Identifiable {
    enum Outcome: String, Codable {
        /// The move started, and it did not end.
        case started
        case done
        /// `settings.yaml` came from another Mac, so nothing was copied.
        case settingsFromElsewhere
        /// The app stopped in the move two times. Macterm uses its defaults.
        case gaveUp
    }

    var outcome = Outcome.started
    /// The launches that started the move.
    var attempts = 0
    /// The paths of the settings that the move wrote.
    var copied: [String] = []
    var items: [GhosttyMoveItem] = []
    /// The Ghostty config had at least one line.
    var foundConfig = false
    /// The user saw the list.
    var isSeen = false

    /// There is one move.
    var id: String { "ghostty-move" }

    var isOver: Bool { outcome != .started }

    /// The user has something to know: a setting was copied, or a line did
    /// not come over.
    var hasNews: Bool {
        switch outcome {
        case .started: false
        case .done: !copied.isEmpty || !items.isEmpty
        case .settingsFromElsewhere,
             .gaveUp: foundConfig
        }
    }

    static func url(in directory: URL = FileStorage.appSupportDirectory()) -> URL {
        directory.appendingPathComponent("ghostty-move.json")
    }

    /// A file that does not read counts as no move.
    static func read(from url: URL) -> GhosttyMoveRecord? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(GhosttyMoveRecord.self, from: $0) }
    }

    static func markSeen(at url: URL) {
        guard var record = read(from: url), !record.isSeen else { return }
        record.isSeen = true
        do {
            try record.write(to: url)
        } catch {
            logger.error("cannot save that the list was seen: \(EnglishErrorText.describe(error), privacy: .public)")
        }
    }

    func write(to url: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // The new file has its permissions before it has the text.
        let new = url.appendingPathExtension("new")
        try? manager.removeItem(at: new)
        guard manager.createFile(atPath: new.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let handle = try FileHandle(forWritingTo: new)
        defer { try? handle.close() }
        try handle.write(contentsOf: encoder.encode(self))
        guard rename(new.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}

/// Runs the move one time (design 022, "The move"). Each step can stop:
/// - The theme files come first. A second run finds the same files and uses
///   them again.
/// - The settings go into `settings.yaml` in one write, all or none.
/// - The record says "done" last. A run that finds the settings in the file
///   changes none of them.
@MainActor
struct GhosttyMoveRun {
    let source: GhosttyConfigSource
    let preferences: Preferences
    let themes: GhosttyMoveThemes
    let record: URL

    /// The starts of a move that does not end, before Macterm gives up. A
    /// config that breaks the move must not break each launch.
    static let mostAttempts = 2

    /// The move of this app: the choices of the old Ghostty Config section,
    /// the themes folder of Ghostty, the bundle and Macterm's themes folder.
    static var live: GhosttyMoveRun {
        GhosttyMoveRun(
            source: GhosttyConfigSource(selection: Preferences.shared.ghosttyConfigSelection),
            preferences: Preferences.shared,
            themes: GhosttyMoveThemes(
                userDirectory: GhosttyConfigSource.userThemesDirectory,
                bundledDirectory: TerminalThemeCatalog.bundledDirectory,
                ownDirectory: TerminalThemeCatalog.ownDirectory,
                rejectedLines: GhosttyMoveLine.rejectedLines
            ),
            record: GhosttyMoveRecord.url()
        )
    }

    /// The record after this launch.
    @discardableResult
    func runOnce() -> GhosttyMoveRecord {
        var state = GhosttyMoveRecord.read(from: record) ?? GhosttyMoveRecord()
        guard !state.isOver else { return state }
        // The next launch tries again: the settings file does not take a
        // write now, and that is no fault of the config.
        guard preferences.file.isWritable else { return state }
        let files = source.files()
        state.foundConfig = files.contains { file in
            file.text.map { !GhosttyMoveLine.parse($0, file: file.path).isEmpty } ?? file.isExpected
        }
        guard state.attempts < Self.mostAttempts else {
            state.outcome = .gaveUp
            save(state)
            logger.error("the move of the Ghostty config did not end two times: it does not run again")
            return state
        }
        state.attempts += 1
        guard save(state) else { return state }

        if preferences.file.cameFromElsewhere {
            state.outcome = .settingsFromElsewhere
            save(state)
            return state
        }
        let move = GhosttyMove(files: files, before: preferences.beforeGhosttyMove, themes: themes)
        do {
            try writeThemes(move.themeFiles)
            try preferences.take(move.settings)
        } catch {
            logger.error("cannot move the Ghostty config: \(EnglishErrorText.describe(error), privacy: .public)")
            // The app did not stop, so this start does not count.
            state.attempts -= 1
            save(state)
            return state
        }
        state.outcome = .done
        state.copied = move.settings.map(\.key.path)
        state.items = move.items
        save(state)
        // Never a value or a line: a config can hold a secret.
        logger
            .info("moved the Ghostty config: \(state.copied, privacy: .public), \(state.items.count, privacy: .public) entries on the list")
        return state
    }

    @discardableResult
    private func save(_ state: GhosttyMoveRecord) -> Bool {
        do {
            try state.write(to: record)
            return true
        } catch {
            logger.error("cannot save the state of the move: \(EnglishErrorText.describe(error), privacy: .public)")
            return false
        }
    }

    private func writeThemes(_ files: [String: String]) throws {
        guard !files.isEmpty else { return }
        let folder = URL(fileURLWithPath: themes.ownDirectory, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text) in files.sorted(by: { $0.key < $1.key }) {
            try Data(text.utf8).write(to: folder.appendingPathComponent(name), options: .atomic)
        }
    }
}
