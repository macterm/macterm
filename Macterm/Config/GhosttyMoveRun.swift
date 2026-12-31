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
        /// The move did not end two times. Macterm uses its defaults.
        case gaveUp
    }

    struct Plan: Codable, Equatable {
        struct Setting: Codable, Equatable {
            let path: String
            let value: SettingsValue
            /// It wins over a value in the file (`GhosttyMove.replaced`).
            let replaces: Bool
        }

        /// The theme files to make, by name. They have color lines only.
        let themes: [String: String]
        let settings: [Setting]
        let items: [GhosttyMoveItem]
        /// nil in a record of an older build.
        var colorThemes: ColorThemes?
    }

    /// The new themes that have the user's color lines, by the mode that
    /// uses them.
    struct ColorThemes: Codable, Equatable {
        var light: String?
        var dark: String?
    }

    var outcome = Outcome.started
    /// The launches that started the move.
    var attempts = 0
    /// The paths of the settings that the move wrote.
    var copied: [String] = []
    var items: [GhosttyMoveItem] = []
    /// nil in a record of an older build.
    var colorThemes: ColorThemes?
    /// What a start of the move does, until it is done.
    var plan: Plan?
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
/// - The record gets the whole plan before the first write. A second run does
///   the same plan, because the settings that it reads can be those of the
///   first one.
/// - The theme files come first, so that a setting never names a file that is
///   not there.
/// - The settings go into `settings.yaml` in one write, all or none.
/// - The record says "done" last.
@MainActor
struct GhosttyMoveRun {
    let source: GhosttyConfigSource
    let preferences: Preferences
    let themes: GhosttyMoveThemes
    let record: URL

    /// The starts of a move that does not end, before Macterm gives up: the
    /// app stopped, or a file did not take a write. A config that breaks the
    /// move must not break each launch.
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
        // The next launch tries again: the settings file has an
        // error now, Settings says so, and that is no fault of the config.
        guard preferences.file.isWritable else { return state }
        guard state.attempts < Self.mostAttempts else {
            state.outcome = .gaveUp
            state.plan = nil
            save(state)
            logger.error("the move of the Ghostty config did not end two times: it does not run again")
            return state
        }
        // The count goes first, so that a stop in any later line counts.
        // Until the files are read, there can be a config.
        state.attempts += 1
        if state.plan == nil { state.foundConfig = true }
        guard save(state) else { return state }
        guard let plan = state.plan ?? makePlan(&state) else { return state }
        do {
            try writeThemes(plan.themes)
            // The write is one, all or none. A key that is there now has the
            // value of this move, or one that the user set since.
            let written = preferences.file.store.contents.written
            try preferences.take(plan.settings.compactMap { setting in
                SettingsKey.all.first { $0.path == setting.path }
                    .flatMap { !written.contains($0) || setting.replaces ? ($0, setting.value) : nil }
            })
        } catch {
            logger.error("cannot move the Ghostty config: \(EnglishErrorText.describe(error), privacy: .public)")
            return state
        }
        state.outcome = .done
        state.copied = plan.settings.map(\.path)
        state.items = plan.items
        state.colorThemes = plan.colorThemes
        state.plan = nil
        save(state)
        // Never a value or a line: a config can hold a secret.
        logger
            .info("moved the Ghostty config: \(state.copied, privacy: .public), \(state.items.count, privacy: .public) entries on the list")
        return state
    }

    /// Reads the files of the user, and saves what the move will do. nil when
    /// there is nothing to do, or when the plan does not save.
    private func makePlan(_ state: inout GhosttyMoveRecord) -> GhosttyMoveRecord.Plan? {
        let files = source.files()
        state.foundConfig = files.contains { file in
            file.text.map { !GhosttyMoveLine.parse($0, file: file.path).isEmpty } ?? file.isExpected
        }
        if preferences.file.cameFromElsewhere {
            state.outcome = .settingsFromElsewhere
            save(state)
            return nil
        }
        let move = GhosttyMove(files: files, before: preferences.beforeGhosttyMove, themes: themes)
        let plan = GhosttyMoveRecord.Plan(
            themes: move.themeFiles,
            settings: move.settings.map { .init(path: $0.key.path, value: $0.value, replaces: move.replaced.contains($0.key.path)) },
            items: move.items,
            colorThemes: move.colorThemes
        )
        state.plan = plan
        return save(state) ? plan : nil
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
            let file = folder.appendingPathComponent(name)
            // An earlier start made it.
            guard !FileManager.default.fileExists(atPath: file.path) else { continue }
            try Data(text.utf8).write(to: file, options: .atomic)
        }
    }
}
