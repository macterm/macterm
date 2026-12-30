import Foundation
import Observation
import os

private let logger = Logger(subsystem: appBundleID, category: "PreferenceFile")

/// A preference that is a key of `settings.yaml` (design 022): its key there,
/// its property, and the key that it had in UserDefaults.
///
/// `Preferences.InFile` has each one. `SettingsKey` checks a value and has
/// the limits; this type only turns the value of the file into the value of
/// the property and back.
@MainActor
struct FilePreference<Value: PreferenceValue & Equatable> {
    let key: SettingsKey
    /// The key in UserDefaults. Its value is read one time, for the copy to
    /// the file (`PreferenceFile.copyOnce`).
    let old: PreferenceStorageKey<Value>
    let property: ReferenceWritableKeyPath<Preferences, Value>
    let decode: (SettingsValue) -> Value?
    /// The value for the file, from the property and what the file has now.
    /// nil removes the key: "not set" is not a value.
    let encode: (Value, SettingsValue) -> SettingsValue?

    init(
        _ path: String,
        _ property: ReferenceWritableKeyPath<Preferences, Value>,
        old: PreferenceStorageKey<Value>,
        decode: @escaping (SettingsValue) -> Value?,
        encode: @escaping (Value, SettingsValue) -> SettingsValue?
    ) {
        let parts = path.split(separator: ".", maxSplits: 1).map(String.init)
        guard let key = SettingsKey.named(parts[0], parts[1]) else {
            preconditionFailure("\(path) is not in SettingsKey.all")
        }
        self.key = key
        self.old = old
        self.property = property
        self.decode = decode
        self.encode = encode
    }
}

extension FilePreference where Value == Bool {
    init(_ path: String, _ property: ReferenceWritableKeyPath<Preferences, Value>, old: PreferenceStorageKey<Value>) {
        self.init(
            path,
            property,
            old: old,
            decode: { if case let .bool(value) = $0 { value } else { nil } },
            encode: { value, _ in .bool(value) }
        )
    }

    /// One word of a list, which other preferences share.
    init(_ path: String, word: String, _ property: ReferenceWritableKeyPath<Preferences, Value>, old: PreferenceStorageKey<Value>) {
        self.init(path, property, old: old, decode: {
            if case let .list(words) = $0 { words.contains(word) } else { nil }
        }, encode: { value, current in
            guard case let .list(words) = current else { return nil }
            if words.contains(word) == value { return current }
            return .list(value ? words + [word] : words.filter { $0 != word })
        })
    }
}

extension FilePreference where Value == Double {
    init(_ path: String, _ property: ReferenceWritableKeyPath<Preferences, Value>, old: PreferenceStorageKey<Value>) {
        self.init(
            path,
            property,
            old: old,
            decode: { if case let .number(value) = $0 { value } else { nil } },
            encode: { value, _ in .number(value) }
        )
    }
}

extension FilePreference where Value == Int {
    /// A padding with two values reads as the first one, which is what its
    /// slider shows. The slider sets both sides.
    init(_ path: String, _ property: ReferenceWritableKeyPath<Preferences, Value>, old: PreferenceStorageKey<Value>) {
        self.init(path, property, old: old, decode: {
            switch $0 {
            case let .integer(value),
                 let .pair(value, _): value
            default: nil
            }
        }, encode: { value, _ in .integer(value) })
    }
}

extension FilePreference where Value == String {
    init(_ path: String, _ property: ReferenceWritableKeyPath<Preferences, Value>, old: PreferenceStorageKey<Value>) {
        self.init(
            path,
            property,
            old: old,
            decode: { if case let .text(value) = $0 { value } else { nil } },
            encode: { value, _ in .text(value) }
        )
    }
}

/// A choice, and its word in `settings.yaml`.
protocol SettingsWord: CaseIterable, Equatable, PreferenceValue {
    /// nil when the case means "not set": the file then has no key.
    var settingsWord: String? { get }
}

extension SettingsWord where Self: RawRepresentable, RawValue == String {
    var settingsWord: String? { rawValue }
}

extension FilePreference where Value: SettingsWord {
    init(_ path: String, _ property: ReferenceWritableKeyPath<Preferences, Value>, old: PreferenceStorageKey<Value>) {
        self.init(path, property, old: old, decode: { value in
            guard case let .text(word) = value else { return nil }
            return Value.allCases.first { $0.settingsWord == word }
        }, encode: { value, _ in value.settingsWord.map { .text($0) } })
    }
}

/// A setting that an older Macterm kept in UserDefaults, for the copy.
@MainActor
struct OldSetting {
    /// What UserDefaults has for a preference.
    enum Old {
        case none
        case value(SettingsValue?)
        /// The file has no form for it: a theme that is a path.
        case notForTheFile
    }

    let key: SettingsKey
    /// `current` is what the file has for the key, or will have.
    let value: (UserDefaults, _ current: SettingsValue) -> Old
}

/// A `FilePreference` with no type, for the lists of them.
@MainActor
struct AnyFilePreference {
    let key: SettingsKey
    let oldName: String
    /// The default of the preference, as the file would have it.
    let defaultValue: SettingsValue?
    let old: OldSetting
    /// Sets the property to the value of the file, if it is another one.
    let apply: (Preferences) -> Void
    /// Notes the value of now. The result writes a later value to
    /// UserDefaults, if it is another one.
    let noteForOldBuild: (Preferences) -> (UserDefaults) -> Void

    init(_ preference: FilePreference<some Any>) {
        key = preference.key
        oldName = preference.old.name
        defaultValue = preference.encode(preference.old.defaultValue, preference.key.defaultValue)
        old = OldSetting(key: preference.key) { defaults, current in
            guard let value = preference.old.readStored(defaults) else { return .none }
            let new = preference.encode(value, current)
            if let new, preference.key.checked(new).value == nil { return .notForTheFile }
            return .value(new)
        }
        apply = { preferences in
            let value = preferences.file.value(of: preference)
            if preferences[keyPath: preference.property] != value { preferences[keyPath: preference.property] = value }
        }
        noteForOldBuild = { preferences in
            let before = preferences[keyPath: preference.property]
            return { defaults in
                let now = preferences[keyPath: preference.property]
                if now != before { preference.old.write(now, to: defaults) }
            }
        }
    }
}

/// How `Preferences` reads and writes `settings.yaml`: the one-time copy of
/// the old values of UserDefaults, and the writes of Settings, which wait a
/// moment, so that a slider does not write the file at each step.
///
/// **No old value gets lost.** `copied` has the keys whose old value is in
/// the file, or that the user changed since. A key that is not there still
/// reads its old value: the file did not take the write, or it has no form
/// for the value. The old values stay in UserDefaults for one release, for a
/// user who goes back to an older Macterm.
@MainActor @Observable
final class PreferenceFile {
    let store: SettingsFileStore

    /// Why the last write failed. nil after a write that worked.
    private(set) var writeError: SettingsFileError?

    /// The file was there before the first copy, for example from the
    /// dotfiles of another Mac. It wins: nothing of this Mac goes into it.
    @ObservationIgnored private(set) var wasThereFirst = false

    /// The file was there before Macterm on this Mac wrote one, also at an
    /// earlier launch. False when the build that made it kept no mark.
    var cameFromElsewhere: Bool { wasThereFirst || (try? Data(contentsOf: origin)) == Data(Self.foundMark.utf8) }

    /// Beside the record of the copied keys: whether the first copy of this
    /// Mac found the file or made it. It is not in the file, which the user
    /// can sync.
    @ObservationIgnored private let origin: URL
    private static let foundMark = "found"
    private static let madeMark = "made"

    @ObservationIgnored private let defaults: UserDefaults
    /// The paths of the copied keys. The record is beside the app's data and
    /// not in UserDefaults, because a scripted run has its own file and the
    /// UserDefaults of the user.
    @ObservationIgnored private var copied: Set<String>
    @ObservationIgnored private let record: URL
    /// Every setting that the copy asks for.
    @ObservationIgnored private let old: [OldSetting]

    private struct Change {
        let key: SettingsKey
        let value: SettingsValue?
    }

    /// The changes that are not in the file yet, by path.
    @ObservationIgnored private var pending: [String: Change] = [:]
    @ObservationIgnored private var write: Task<Void, Never>?

    /// How long a write waits for the next change.
    private static let writeDelay = Duration.milliseconds(250)

    init(location: SettingsFileLocation, defaults: UserDefaults) {
        store = SettingsFileStore(location: location)
        self.defaults = defaults
        record = location.copied
        origin = location.origin
        old = Preferences.InFile.all.map(\.old) + OldKeybinds.all(in: defaults)
        let paths = (try? Data(contentsOf: record)).flatMap { try? JSONDecoder().decode([String].self, from: $0) }
        copied = Set(paths ?? [])
        // A first copy that stopped after its write has the mark only.
        let madeIt = (try? Data(contentsOf: origin)) == Data(Self.madeMark.utf8)
        if case .bad = store.state {
            wasThereFirst = copied.isEmpty && !madeIt
        } else {
            wasThereFirst = copied.isEmpty && !madeIt && store.hasFile
        }
    }

    /// The user can change a setting: the file reads, and no newer Macterm
    /// wrote it.
    var isWritable: Bool { store.state == .good }

    // MARK: - Reading

    /// What the file has, or will have after the write that waits.
    func current(_ key: SettingsKey) -> SettingsValue {
        if let change = pending[key.path] { return change.value ?? key.defaultValue }
        return store.value(for: key)
    }

    /// The old value of UserDefaults is still in use, if there is one.
    func usesOldValue(_ key: SettingsKey) -> Bool {
        !copied.contains(key.path) && pending[key.path] == nil && !store.contents.written.contains(key)
    }

    func value<Value>(of preference: FilePreference<Value>) -> Value {
        let key = preference.key
        if usesOldValue(key), let old = preference.old.readStored(defaults) { return old }
        return preference.decode(current(key)).map(preference.old.normalized) ?? preference.old.defaultValue
    }

    // MARK: - The copy

    /// Copies the old values into the file, in one write. A key that a later
    /// build adds to the file is copied at its first launch. Returns the
    /// paths of the keys that this call finished.
    @discardableResult
    func copyOnce() -> Set<String> {
        let left = old.filter { !copied.contains($0.key.path) }
        // The old values are in use until the file reads, and until this
        // Macterm can write it.
        guard !left.isEmpty, isWritable else { return [] }
        var batch: [String: Change] = [:]
        var done: Set<String> = []
        for preference in left {
            let path = preference.key.path
            let isWritten = store.contents.written.contains(preference.key)
            let current = batch[path]?.value ?? store.value(for: preference.key)
            switch preference.value(defaults, current) {
            case .notForTheFile where !isWritten:
                logger.info("\(path, privacy: .public) keeps its old value: the file has no form for it")
            case let .value(value) where !isWritten && !wasThereFirst:
                batch[path] = Change(key: preference.key, value: value)
                done.insert(path)
            default:
                done.insert(path)
            }
        }
        guard !done.isEmpty else { return [] }
        do {
            // A record of copied keys with no mark is from an earlier build.
            if copied.isEmpty { try markOrigin() }
            try store.set(Self.ordered(batch))
            markCopied(done)
            writeError = nil
            logger.info("copied \(batch.count, privacy: .public) settings to the settings file")
            return done
        } catch {
            // The next launch tries again.
            note(error)
            return []
        }
    }

    /// The mark goes before the first write, so that a copy that stops there
    /// does not make this Mac's own file a file of another Mac.
    private func markOrigin() throws {
        guard !FileManager.default.fileExists(atPath: origin.path) else { return }
        try FileManager.default.createDirectory(at: origin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((wasThereFirst ? Self.foundMark : Self.madeMark).utf8).write(to: origin, options: .atomic)
    }

    /// A value from the file is the user's, so the old value is over.
    func markCopied(_ paths: Set<String>) {
        guard !paths.isSubset(of: copied) else { return }
        copied.formUnion(paths)
        saveRecord()
    }

    private func saveRecord() {
        do {
            try FileManager.default.createDirectory(at: record.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(copied.sorted()).write(to: record, options: .atomic)
        } catch {
            logger.error("cannot save which settings are copied: \(EnglishErrorText.describe(error), privacy: .public)")
        }
    }

    // MARK: - Writing

    func set<Value>(_ value: Value, for preference: FilePreference<Value>) {
        // When the copy at the launch failed. A key that two preferences
        // share must have the old value of the other one first.
        copyOnce()
        let key = preference.key
        let new = preference.encode(value, current(key))
        if let new, key.checked(new).value == nil {
            // A theme that is a path, which an earlier build stored. The file has
            // no form for it, so it stays in UserDefaults.
            remove(key)
            flush()
            preference.old.write(value, to: defaults)
            copied.remove(key.path)
            saveRecord()
            return
        }
        add(Change(key: key, value: new))
    }

    /// A setting that is no `FilePreference`: a keybind. The default takes
    /// the key out of the file.
    func set(_ value: SettingsValue, for key: SettingsKey) {
        copyOnce()
        guard key.checked(value).value != nil else {
            logger.error("\(key.path, privacy: .public) has a value that the settings file does not take")
            return
        }
        add(Change(key: key, value: value == key.defaultValue ? nil : value))
    }

    /// Makes the file when there is none, for an editor to open. A file
    /// that is there wins over the old values, so they go in first.
    func makeFile() throws {
        flush()
        copyOnce()
        if isWritable, copied.isEmpty { throw writeError ?? .readOnly }
        try store.makeFile()
    }

    /// Writes some values at once, all of them or none.
    func take(_ values: [(key: SettingsKey, value: SettingsValue)]) throws {
        guard flush() else { throw writeError ?? .readOnly }
        do {
            let changes = values.map { ($0.key.path, Change(key: $0.key, value: $0.value)) }
            try store.set(Self.ordered(Dictionary(changes) { _, last in last }))
        } catch {
            note(error)
            throw error
        }
        markCopied(Set(values.map(\.key.path)))
        writeError = nil
    }

    func remove(_ key: SettingsKey) {
        add(Change(key: key, value: nil))
    }

    private func add(_ change: Change) {
        pending[change.key.path] = change
        write?.cancel()
        write = Task { [weak self] in
            try? await Task.sleep(for: Self.writeDelay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Writes the changes that wait. Returns false when the file did not
    /// take one of them: it then applies until Macterm quits.
    @discardableResult
    func flush() -> Bool {
        write?.cancel()
        write = nil
        guard !pending.isEmpty else { return true }
        let changes = pending
        pending = [:]
        do {
            try store.set(Self.ordered(changes))
            markCopied(Set(changes.keys))
            writeError = nil
            return true
        } catch SettingsFileError.notEditable where changes.count > 1 {
            // One key in a form that the editor does not change must not
            // stop the others.
            var failed: SettingsFileError?
            for (key, value) in Self.ordered(changes) {
                do {
                    try store.set(value, for: key)
                    markCopied([key.path])
                } catch {
                    note(error)
                    failed = writeError
                }
            }
            writeError = failed
            return failed == nil
        } catch {
            note(error)
            return false
        }
    }

    private func note(_ error: any Error) {
        logger.error("cannot write the settings file: \(EnglishErrorText.describe(error), privacy: .public)")
        writeError = error as? SettingsFileError ?? .unwritable(detail: EnglishErrorText.describe(error))
    }

    /// In the order of `SettingsKey.all`, so that a new file has it too. The
    /// chords, which that list does not have, go before the other keys of
    /// their group: the actions in their order, then the palettes by name.
    private static func ordered(_ changes: [String: Change]) -> [(key: SettingsKey, value: SettingsValue?)] {
        let fixed = SettingsKey.all.map(\.path)
        let split = SettingsKey.all.firstIndex { $0.group == SettingsKey.bindingsGroup } ?? fixed.count
        let actions = HotkeyAction.allCases.map { "\(SettingsKey.bindingsGroup).\($0.rawValue)" }
        let palettes = Set(changes.keys).subtracting(fixed).subtracting(actions).sorted()
        return (fixed[..<split] + actions + palettes + fixed[split...]).compactMap { path in
            changes[path].map { ($0.key, $0.value) }
        }
    }
}
