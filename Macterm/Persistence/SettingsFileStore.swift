import Foundation
import Observation
import os

private let logger = Logger(subsystem: appBundleID, category: "SettingsFileStore")

/// `~/.config/macterm/settings.yaml`: the settings that the user chose and
/// that mean the same on each Mac (design 022). Macterm and the user both
/// write it.
///
/// - Only a value that is not the default goes in the file. A key that is in
///   the file stays in it.
/// - A write reads the file again and changes only the lines of its key
///   (`SettingsFileEditor`). It goes to the target of a symlink.
/// - A file that does not read is never written over. The last good values
///   stay, also at the next launch.
@MainActor @Observable
final class SettingsFileStore {
    enum State: Equatable {
        case good
        /// The file does not read: `SettingsFileError.syntax` or
        /// `.unreadable`. The values are the last good ones.
        case bad(SettingsFileError)
        /// A newer Macterm wrote the file. Macterm reads what it knows.
        case newer(Int)
    }

    nonisolated static let schemaModeline =
        "# yaml-language-server: $schema=https://macterm.thdxg.dev/schemas/settings.schema.json"

    /// A file that Macterm makes. It has a version, so that a newer build
    /// can tell how old it is.
    nonisolated static let newFile = "\(schemaModeline)\nversion: \(SettingsFileContents.currentVersion)\n"

    private(set) var contents = SettingsFileContents()
    private(set) var state = State.good

    /// The keys that got another value or a first line from the file, not
    /// from `set`. The set is empty when a file that did not read, or that a
    /// newer Macterm wrote, is good again with the same values.
    @ObservationIgnored var onChange: (Set<SettingsKey>) -> Void = { _ in }

    @ObservationIgnored private let location: SettingsFileLocation
    /// How long the file can be gone before its values go. A `git checkout`
    /// removes it for a moment.
    @ObservationIgnored private let goneTime: Duration
    /// The text of `contents`. nil when there is no file.
    @ObservationIgnored private var text: String?
    @ObservationIgnored private var gone: Task<Void, Never>?
    @ObservationIgnored private var watcher: SettingsFileWatcher?

    /// Reads the file. It watches nothing until `watch`.
    init(location: SettingsFileLocation, goneTime: Duration = .seconds(1)) {
        self.location = location
        self.goneTime = goneTime
        do {
            try location.copySource()
        } catch {
            logger.error("cannot copy the settings file: \(EnglishErrorText.describe(error), privacy: .public)")
        }
        reload()
        if case .bad = state, let lastGood = try? String(contentsOf: location.lastGood, encoding: .utf8),
           let contents = try? SettingsFileContents(parsing: lastGood)
        {
            self.contents = contents
            text = lastGood
        }
    }

    /// Follows each change of the file from now on.
    func watch() {
        watcher = SettingsFileWatcher(url: location.file) { [weak self] in self?.reload() }
        // A change between `init` and here.
        reload()
    }

    /// There is a file with some text, or there was one a moment ago.
    var hasFile: Bool { text != nil }

    /// The path that the user knows.
    var file: URL { location.file }

    func value(for key: SettingsKey) -> SettingsValue {
        contents.value(for: key)
    }

    // MARK: - Reading

    private enum Disk {
        /// No file, or one with no text. An editor can empty the file for a
        /// moment when it saves.
        case absent
        case text(String, SettingsFileContents)
        case bad(SettingsFileError)
    }

    private func readDisk() -> Disk {
        let data: Data
        do {
            data = try Data(contentsOf: location.file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .absent
        } catch {
            return .bad(.unreadable(detail: EnglishErrorText.describe(error)))
        }
        guard String(data: data, encoding: .utf8) != nil else { return .bad(.notUTF8) }
        // This keeps a byte order mark, which `String(data:encoding:)` drops.
        let text = String(decoding: data, as: UTF8.self)
        guard !text.allSatisfy(\.isWhitespace) else { return .absent }
        do {
            return try .text(text, SettingsFileContents(parsing: text))
        } catch {
            return .bad(error as? SettingsFileError ?? .syntax(line: nil, detail: EnglishErrorText.describe(error)))
        }
    }

    /// Reads the file and takes what it says.
    func reload() {
        let before = state
        report(take(readDisk()), since: before)
    }

    private func report(_ changed: Set<SettingsKey>, since before: State) {
        if !changed.isEmpty || (before != .good && state == .good) { onChange(changed) }
    }

    /// Returns the keys that have another value or a first line now.
    private func take(_ disk: Disk) -> Set<SettingsKey> {
        switch disk {
        case .absent:
            waitForFile()
            return []
        case let .bad(error):
            stopWaiting()
            if state != .bad(error) {
                state = .bad(error)
                logger.error("the settings file does not read: \(String(describing: error), privacy: .public)")
            }
            return []
        case let .text(new, contents):
            stopWaiting()
            return take(new, contents)
        }
    }

    private func take(_ new: String, _ contents: SettingsFileContents) -> Set<SettingsKey> {
        let newState: State = contents.version > SettingsFileContents.currentVersion ? .newer(contents.version) : .good
        if state != newState { state = newState }
        guard new != text else { return [] }
        // A first line with the default is a change too: the setting can still
        // have its old value of UserDefaults (`PreferenceFile.usesOldValue`).
        let changed = self.contents.changes(to: contents).union(contents.written.subtracting(self.contents.written))
        text = new
        self.contents = contents
        do {
            try new.write(to: location.lastGood, atomically: true, encoding: .utf8)
        } catch {
            logger.error("cannot keep a copy of the settings: \(EnglishErrorText.describe(error), privacy: .public)")
        }
        return changed
    }

    private func stopWaiting() {
        gone?.cancel()
        gone = nil
    }

    private func waitForFile() {
        guard gone == nil else { return }
        gone = Task { [weak self, goneTime] in
            try? await Task.sleep(for: goneTime)
            guard !Task.isCancelled, let self else { return }
            gone = nil
            let disk = readDisk()
            guard case .absent = disk else {
                reload()
                return
            }
            // A bad file that comes later must not bring the old values back.
            try? FileManager.default.removeItem(at: location.lastGood)
            guard text != nil || state != .good else { return }
            let changed = contents.changes(to: SettingsFileContents())
            text = nil
            contents = SettingsFileContents()
            state = .good
            logger.info("the settings file is gone: each setting has its default")
            if !changed.isEmpty { onChange(changed) }
        }
    }

    // MARK: - Writing

    /// No value removes the key from the file.
    func set(_ value: SettingsValue?, for key: SettingsKey) throws {
        try set([(key, value)])
    }

    /// Writes some values in one write, or throws and writes nothing. A
    /// value out of range is written as the nearest limit.
    func set(_ changes: [(key: SettingsKey, value: SettingsValue?)]) throws {
        let disk = readDisk()
        let before = state
        let others = take(disk)
        defer { report(others, since: before) }
        switch state {
        case let .bad(error): throw error
        case let .newer(version): throw SettingsFileError.newerVersion(version)
        case .good: break
        }
        // A version that does not read can be a newer one.
        guard !contents.problems.contains(where: { $0.path == "version" }) else {
            throw SettingsFileError.notEditable(path: "version")
        }
        // While the file is gone for a moment, its last text is the user's
        // file, so a write does not lose the rest of it.
        let old = text ?? Self.newFile
        var new = old
        var newContents = try SettingsFileContents(parsing: new)
        for (key, value) in changes {
            let isWritten = newContents.written.contains(key)
            var checked: SettingsValue?
            if let value {
                checked = key.checked(value).value
                guard let checked else { throw SettingsFileError.wrongValue(path: key.path) }
                guard isWritten ? !newContents.says(checked, for: key) : checked != key.defaultValue else { continue }
            } else if !isWritten {
                continue
            }
            new = try SettingsFileEditor.setting(checked, for: key, in: new)
            newContents = try SettingsFileContents(parsing: new)
        }
        guard new != old else { return }
        try write(new)
        stopWaiting()
        _ = take(new, newContents)
    }

    /// Makes the file when there is none, for an editor to open.
    func makeFile() throws {
        guard case .absent = readDisk() else { return }
        let new = text ?? Self.newFile
        try write(new)
        stopWaiting()
        _ = try take(new, SettingsFileContents(parsing: new))
    }

    /// Writes the file itself, not a symlink to it. An atomic write to the
    /// path of a link puts a file in the place of the link.
    private func write(_ text: String) throws {
        do {
            try writeTarget(text)
        } catch let error as SettingsFileError {
            throw error
        } catch {
            let detail = EnglishErrorText.describe(error)
            logger.error("the settings file does not take a write: \(detail, privacy: .public)")
            switch (error as? CocoaError)?.code {
            case .fileWriteNoPermission,
                 .fileWriteVolumeReadOnly: throw SettingsFileError.folderReadOnly
            case .fileWriteOutOfSpace: throw SettingsFileError.diskFull
            default: throw SettingsFileError.unwritable(detail: detail)
            }
        }
    }

    private func writeTarget(_ text: String) throws {
        let manager = FileManager.default
        let path = ResolvedPath(location.file)
        let target = path.target.path
        let permissions = (try? manager.attributesOfItem(atPath: target))?[.posixPermissions]
        if permissions != nil {
            // A new file would take the place of one that the user locked.
            guard manager.isWritableFile(atPath: target) else { throw SettingsFileError.readOnly }
        } else if !path.isLink {
            try manager.createDirectory(
                at: path.target.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        try Data(text.utf8).write(to: path.target, options: .atomic)
        if let permissions { try manager.setAttributes([.posixPermissions: permissions], ofItemAtPath: target) }
        logger.info("wrote \(self.location.file.lastPathComponent, privacy: .public)")
    }
}
