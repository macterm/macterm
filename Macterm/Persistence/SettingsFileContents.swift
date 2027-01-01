import Foundation
import Yams

/// A line of `settings.yaml` that Macterm does not use as it is written. The
/// line stays in the file.
struct SettingsProblem: Equatable {
    enum Reason: Equatable {
        case unknownKey
        /// The key has its default.
        case wrongValue
        /// The key has the nearest limit.
        case outOfRange(used: SettingsValue)
        /// A name in a list of keybinds that no keybind has.
        case unknownName(String)
        /// The value of a group is not a list of keys.
        case notAGroup
    }

    /// `terminal.font-size`, or the name of a key of the top level.
    let path: String
    let line: Int?
    let reason: Reason
}

/// Why `settings.yaml` does not read, or why Macterm does not write it.
enum SettingsFileError: Error, Equatable {
    /// Not YAML, or not a file with groups. `detail` is for the log.
    case syntax(line: Int?, detail: String)
    /// A group has the key two times, or the file has the group two times.
    /// `line` has the second one.
    case repeatedKey(String, line: Int)
    /// The file is there, but it does not open. `detail` is for the log.
    case unreadable(detail: String)
    case notUTF8
    /// A newer Macterm wrote the file.
    case newerVersion(Int)
    /// The user does not let Macterm write the file.
    case readOnly
    case folderReadOnly
    case diskFull
    /// Any other failed write. `detail` is for the log.
    case unwritable(detail: String)
    /// The key has a form that the line editor does not change safely.
    case notEditable(path: String)
    case wrongValue(path: String)

    /// The line to look at in the editor.
    var line: Int? {
        switch self {
        case let .syntax(line, _): line
        case let .repeatedKey(_, line): line
        default: nil
        }
    }
}

/// What a text of `settings.yaml` says.
struct SettingsFileContents: Equatable {
    /// The version of the format that this build reads and writes. It goes
    /// up only when an old reader would read a file wrong.
    static let currentVersion = 1

    var version = currentVersion
    /// The good values. A key that is not here has its default.
    var values: [SettingsKey: SettingsValue] = [:]
    /// The known keys that the text has, also with a wrong value.
    var written: Set<SettingsKey> = []
    var problems: [SettingsProblem] = []

    func value(for key: SettingsKey) -> SettingsValue {
        values[key] ?? key.defaultValue
    }

    /// The keys that have another value in `other`.
    func changes(to other: SettingsFileContents) -> Set<SettingsKey> {
        Set(values.keys).union(other.values.keys).filter { value(for: $0) != other.value(for: $0) }
    }

    /// Whether the text says exactly `value` for `key`. A value out of range
    /// reads as its limit, but the text does not say the limit.
    func says(_ value: SettingsValue, for key: SettingsKey) -> Bool {
        values[key] == value && !problems.contains {
            if case .outOfRange = $0.reason { $0.path == key.path } else { false }
        }
    }

    init() {}

    init(parsing text: String) throws {
        guard let root = try Self.compose(text) else { return }
        for (key, node) in root {
            let name = key.string ?? ""
            let line = key.mark?.line
            if name == "version" {
                readVersion(node, line: line)
            } else if SettingsKey.groups.contains(name) {
                readGroup(name, node, line: line)
            } else {
                problems.append(SettingsProblem(path: name, line: line, reason: .unknownKey))
            }
        }
    }

    private mutating func readVersion(_ node: Node, line: Int?) {
        // Up, so that 1.5 is newer than 1.
        guard let number = node.scalar.flatMap({ Double($0.string) }), number.isFinite, number >= 1 else {
            problems.append(SettingsProblem(path: "version", line: line, reason: .wrongValue))
            return
        }
        version = Int(min(number, 1_000_000).rounded(.up))
    }

    private mutating func readGroup(_ group: String, _ node: Node, line: Int?) {
        // A group with each of its keys in a comment.
        if node.isNull { return }
        guard case let .mapping(mapping) = node else {
            problems.append(SettingsProblem(path: group, line: line, reason: .notAGroup))
            return
        }
        for (nameNode, valueNode) in mapping {
            let name = nameNode.string ?? ""
            let line = nameNode.mark?.line
            guard let key = SettingsKey.named(group, name) else {
                if group == SettingsKey.bindingsGroup, SettingsKey.removedActions.contains(name) { continue }
                let path = "\(group).\(name)"
                if SettingsKey.removedPaths.contains(path) { continue }
                problems.append(SettingsProblem(path: path, line: line, reason: .unknownKey))
                continue
            }
            let reading = key.read(valueNode)
            written.insert(key)
            values[key] = reading.value
            problems += reading.problems.map { SettingsProblem(path: key.path, line: line, reason: $0) }
        }
    }

    /// The top level of `text`, or nil when it has only comments.
    static func compose(_ text: String) throws -> Node.Mapping? {
        let root: Node?
        do {
            // Yams counts a byte order mark as a part of the first key.
            root = try Yams.compose(yaml: text.unicodeScalars.first == "\u{FEFF}" ? String(text.unicodeScalars.dropFirst()) : text)
        } catch let error as YamlError {
            throw SettingsFileError(error)
        }
        guard let root, !root.isNull else { return nil }
        guard case let .mapping(mapping) = root else {
            throw SettingsFileError.syntax(line: root.mark?.line, detail: "the file has no groups")
        }
        return mapping
    }
}

extension Node {
    var isNull: Bool { scalar != nil && tag == Tag(.null) }
}

private extension SettingsFileError {
    init(_ error: YamlError) {
        switch error {
        case let .scanner(context, problem, mark, yaml):
            // The start of the text that does not end, or that has no colon.
            self = .syntax(line: Self.line(context?.mark ?? mark, in: yaml), detail: problem)
        case let .parser(context, problem, mark, yaml):
            // A `[` or `{` with no end shows as an error in a later line.
            let isOpen = context?.text.contains("flow") == true
            self = .syntax(line: Self.line(isOpen ? context?.mark ?? mark : mark, in: yaml), detail: problem)
        case let .composer(_, problem, mark, yaml):
            self = .syntax(line: Self.line(mark, in: yaml), detail: problem)
        case let .duplicatedKeysInMapping(duplicates, _):
            // The second of the two is the one to look at.
            let repeats = duplicates.values.flatMap { $0.dropFirst() }
            let first = repeats.min { ($0.mark?.line ?? 0) < ($1.mark?.line ?? 0) }
            if let name = first?.string, let line = first?.mark?.line {
                self = .repeatedKey(name, line: line)
            } else {
                self = .syntax(line: nil, detail: "a key is there two times")
            }
        case let .reader(problem, _, _, _):
            self = .syntax(line: nil, detail: problem)
        default:
            self = .syntax(line: nil, detail: EnglishErrorText.describe(error))
        }
    }

    /// The line of `mark`, or the last line with text: an error at the end
    /// of the text has the line after it.
    private static func line(_ mark: Mark, in yaml: String) -> Int {
        let lines = yaml.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let last = lines.lastIndex { !$0.allSatisfy(\.isWhitespace) } ?? 0
        return min(mark.line, last + 1)
    }
}
