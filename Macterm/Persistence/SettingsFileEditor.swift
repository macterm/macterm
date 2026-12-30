import Foundation
import Yams

/// Changes one key in a text of `settings.yaml` and leaves every other line
/// as the user wrote it: comments, order, blank lines, unknown keys, quotes.
///
/// Yams writes a whole document again and drops the comments. So this editor
/// finds the key with Yams' marks and changes the text at that place.
///
/// **It checks its own result.** The new text must read as the old one with
/// only this key changed. If it does not (a form of YAML that the editor does
/// not know), the change throws `SettingsFileError.notEditable`, and the
/// caller writes nothing.
struct SettingsFileEditor {
    /// The text as scalars, because libyaml counts columns in scalars.
    private var text: [Unicode.Scalar]
    /// Where each line starts. The last line can be empty.
    private var lines: [Int] = []
    private let key: SettingsKey
    private let newline: String

    /// `text` with `value` for `key`. No value removes the key.
    static func setting(_ value: SettingsValue?, for key: SettingsKey, in text: String) throws -> String {
        // libyaml counts no column for a byte order mark.
        let mark = text.unicodeScalars.first == "\u{FEFF}" ? "\u{FEFF}" : ""
        let old = String(text.unicodeScalars.dropFirst(mark.isEmpty ? 0 : 1))
        let root = try SettingsFileContents.compose(old)
        var editor = SettingsFileEditor(old, key: key)
        if let value { try editor.set(value, in: root) } else { try editor.remove(from: root) }
        let new = String(String.UnicodeScalarView(editor.text))
        let tree = Tree(root)
        let expected = value.map { $0.trees(for: key).map { tree.setting($0, group: key.group, name: key.name) } }
            ?? tree.removing(group: key.group, name: key.name)
        guard let result = try? Tree(SettingsFileContents.compose(new)), expected.contains(result) else {
            throw SettingsFileError.notEditable(path: key.path)
        }
        return mark + new
    }

    private init(_ text: String, key: SettingsKey) {
        self.text = Array(text.unicodeScalars)
        self.key = key
        newline = text.contains("\r\n") ? "\r\n" : "\n"
        findLines()
    }

    private var failure: SettingsFileError { .notEditable(path: key.path) }

    // MARK: - The change

    private mutating func set(_ value: SettingsValue, in root: Node.Mapping?) throws {
        guard let root else {
            insert(["\(key.group):", "  \(entry(value, inFlow: false))"], afterLine: lines.count - 1)
            return
        }
        guard let (groupKey, groupNode) = root.first(where: { $0.key.string == key.group }) else {
            try addGroup(value, to: root)
            return
        }
        let groupPlace = try place(ofValueFor: groupKey, inFlow: isFlow(root))
        guard case let .mapping(group) = groupNode else {
            guard groupNode.isNull else { throw failure }
            try fillGroup(value, groupKey: groupKey, at: groupPlace, inFlow: isFlow(root))
            return
        }
        // The marks of an alias are those of its anchor, in another place.
        if case let .inline(range) = groupPlace, text[range.lowerBound] == "*" { throw failure }
        guard let (nameNode, valueNode) = group.first(where: { $0.key.string == key.name }) else {
            try addKey(value, to: group, at: groupPlace)
            return
        }
        try replace(valueNode, of: nameNode, with: value, inFlow: isFlow(group))
    }

    private mutating func replace(_ old: Node, of nameNode: Node, with value: SettingsValue, inFlow: Bool) throws {
        let new = Self.rendered(value, of: key, inFlow: inFlow)
        var comments: [String] = []
        switch try place(ofValueFor: nameNode, inFlow: inFlow) {
        case let .none(position):
            replaceText(position ..< position, with: " " + new)
        case let .inline(range):
            comments = try self.comments(in: range)
            replaceText(range, with: new)
        case let .block(position, block):
            if case let .list(names) = value, !names.isEmpty, case let .sequence(items) = old, try replaceItems(
                items,
                in: block,
                with: names
            ) {
                return
            }
            let range = lines[block.lowerBound] ..< end(ofLine: block.upperBound)
            comments = try self.comments(in: range)
            replaceText(range, with: "")
            replaceText(position ..< position, with: " " + new)
        }
        // The comments that were in the old value go above the key.
        guard !comments.isEmpty else { return }
        let start = try lineStart(of: nameNode)
        let indent = String(repeating: " ", count: (nameNode.mark?.column ?? 1) - 1)
        replaceText(start ..< start, with: comments.map { indent + $0 + newline }.joined())
    }

    /// Removes the lines of the key, with the comment beside its value.
    private mutating func remove(from root: Node.Mapping?) throws {
        guard let group = root?.first(where: { $0.key.string == key.group })?.value.mapping,
              let index = Array(group).firstIndex(where: { $0.key.string == key.name }),
              let mark = Array(group)[index].key.mark
        else { return }
        let entries = Array(group)
        guard isFlow(group) else {
            let last = try lastLine(ofEntry: entries[index].key, inFlow: false)
            try replaceText(lineStart(of: entries[index].key) ..< end(ofLine: last), with: "")
            return
        }
        func valueEnd(_ entry: Int) throws -> Int {
            guard case let .inline(range) = try place(ofValueFor: entries[entry].key, inFlow: true) else { throw failure }
            return range.upperBound
        }
        var range = try position(of: mark) ..< valueEnd(index)
        if index + 1 < entries.count, let next = entries[index + 1].key.mark {
            range = range.lowerBound ..< position(of: next)
        } else if index > 0 {
            range = try valueEnd(index - 1) ..< range.upperBound
        }
        guard try comments(in: range).isEmpty else { throw failure }
        replaceText(range, with: "")
    }

    /// The start of the line of `keyNode`, when only spaces are before it.
    private func lineStart(of keyNode: Node) throws -> Int {
        guard let mark = keyNode.mark else { throw failure }
        let start = position(of: mark)
        let first = lines[line(at: start)]
        guard text[first ..< start].allSatisfy({ $0 == " " }) else { throw failure }
        return first
    }

    /// Changes a list with one item in each line. A line of an item that
    /// stays keeps its comment, and the comment lines above it. The comment
    /// lines above the first item always stay: they can be about the list.
    private mutating func replaceItems(_ items: Node.Sequence, in block: ClosedRange<Int>, with names: [String]) throws -> Bool {
        let indent = indent(ofLine: block.lowerBound)
        var chunks: [ClosedRange<Int>] = []
        for line in block where isContent(line) && self.indent(ofLine: line) == indent && startsItem(line) {
            if let last = chunks.last { chunks[chunks.count - 1] = last.lowerBound ... lastContent(before: line) }
            chunks.append((chunks.last.map { $0.upperBound + 1 } ?? block.lowerBound) ... block.upperBound)
        }
        guard chunks.count == items.count else { return false }
        var old = zip(items.map(\.string), chunks).map { (name: $0, text: lineText($1)) }
        var new = ""
        for name in names {
            if let index = old.firstIndex(where: { $0.name == name }) {
                new += old.remove(at: index).text
            } else {
                new += String(repeating: " ", count: indent) + "- " + Self.quoted(name, inFlow: false) + newline
            }
            // The last line of the file can have no line break.
            if new.unicodeScalars.last.map(Self.isBreak) == false { new += newline }
        }
        replaceText(lines[block.lowerBound] ..< end(ofLine: block.upperBound), with: new)
        return true
    }

    private mutating func addKey(_ value: SettingsValue, to group: Node.Mapping, at groupPlace: Place) throws {
        if case let .inline(range) = groupPlace {
            try addFlowEntry(entry(value, inFlow: true), to: group, startingAt: range.lowerBound)
            return
        }
        guard let last = Array(group).last, let first = group.first, let mark = first.key.mark else { throw failure }
        let indent = String(repeating: " ", count: mark.column - 1)
        try insert([indent + entry(value, inFlow: false)], afterLine: lastLine(ofEntry: last.key, inFlow: false))
    }

    /// A group that is there with no key in it.
    private mutating func fillGroup(_ value: SettingsValue, groupKey: Node, at place: Place, inFlow: Bool) throws {
        var position = 0
        switch place {
        case let .none(start): position = start
        // A null that the user wrote (`~`).
        case let .inline(range):
            replaceText(range, with: "")
            position = range.lowerBound
        case .block: throw failure
        }
        if inFlow {
            replaceText(position ..< position, with: " { \(entry(value, inFlow: true)) }")
        } else {
            let column = groupKey.mark?.column ?? 1
            insert([String(repeating: " ", count: column + 1) + entry(value, inFlow: false)], afterLine: line(at: position))
        }
    }

    private mutating func addGroup(_ value: SettingsValue, to root: Node.Mapping) throws {
        guard let mark = root.mark else { throw failure }
        if isFlow(root) {
            try addFlowEntry("\(key.group): { \(entry(value, inFlow: true)) }", to: root, startingAt: position(of: mark))
            return
        }
        guard let first = root.first?.key.mark, let last = Array(root).last?.key else { throw failure }
        let indent = String(repeating: " ", count: first.column - 1)
        try insert(
            ["\(indent)\(key.group):", "\(indent)  \(entry(value, inFlow: false))"],
            afterLine: lastLine(ofEntry: last, inFlow: false)
        )
    }

    /// Adds `entry` to a mapping in braces.
    private mutating func addFlowEntry(_ entry: String, to mapping: Node.Mapping, startingAt start: Int) throws {
        guard let last = Array(mapping).last?.key else {
            guard let brace = text[start...].firstIndex(of: "{") else { throw failure }
            replaceText(brace + 1 ..< brace + 1, with: " \(entry) ")
            return
        }
        guard case let .inline(range) = try place(ofValueFor: last, inFlow: true) else { throw failure }
        replaceText(range.upperBound ..< range.upperBound, with: ", " + entry)
    }

    private func entry(_ value: SettingsValue, inFlow: Bool) -> String {
        // The file name of an extension is in the name of its keybind.
        "\(Self.quoted(key.name, inFlow: inFlow)): \(Self.rendered(value, of: key, inFlow: inFlow))"
    }

    // MARK: - Where a value is

    private enum Place {
        /// No value. One goes at the position, after the colon.
        case none(Int)
        /// A value that starts in the line of the key.
        case inline(Range<Int>)
        /// Lines under the key. `after` is the position after the colon.
        case block(after: Int, ClosedRange<Int>)
    }

    private func place(ofValueFor keyNode: Node, inFlow: Bool) throws -> Place {
        guard let mark = keyNode.mark else { throw failure }
        let start = position(of: mark)
        var position = start
        if position < text.count, text[position] == "\"" || text[position] == "'" {
            position = try end(ofQuoted: position)
        }
        let isQuoted = position > start
        while position < text.count, text[position] != ":" || !(isQuoted || isKeyEnd(position + 1)) {
            guard !Self.isBreak(text[position]) else { throw failure }
            position += 1
        }
        guard position < text.count else { throw failure }
        let colon = position + 1
        let value = skipSpaces(colon)
        let content = skipProperties(value)
        if inFlow {
            guard content < text.count, !Self.isBreak(text[content]), !isComment(content) else { throw failure }
            return try .inline(value ..< end(ofFlowValue: content))
        }
        let indent = mark.column - 1
        if content >= text.count || Self.isBreak(text[content]) || isComment(content) {
            guard let block = block(after: line(at: colon), deeperThan: indent) else {
                return value == content ? .none(colon) : .inline(value ..< content)
            }
            // A value with a tag or an anchor before its lines.
            guard value == content else { throw failure }
            return .block(after: colon, block)
        }
        if text[content] == "|" || text[content] == ">" {
            let block = block(after: line(at: colon), deeperThan: indent)
            return .inline(value ..< contentEnd(ofLine: block?.upperBound ?? line(at: colon)))
        }
        if "\"'[{".unicodeScalars.contains(text[content]) {
            return try .inline(value ..< end(ofFlowValue: content))
        }
        // Plain text. It can go on in deeper lines.
        var end = plainEnd(content)
        if end == contentEnd(ofLine: line(at: colon)), let more = block(after: line(at: colon), deeperThan: indent) {
            end = contentEnd(ofLine: more.upperBound)
        }
        return .inline(value ..< end)
    }

    /// The lines after `line` that belong to a key at column `indent`, from
    /// the first one with content to the last.
    private func block(after line: Int, deeperThan indent: Int) -> ClosedRange<Int>? {
        var range: ClosedRange<Int>?
        for next in lines.indices.dropFirst(line + 1) where isContent(next) {
            let depth = self.indent(ofLine: next)
            // The items of a list can be at the column of its key.
            guard depth > indent || (depth == indent && startsItem(next)) else { break }
            range = (range?.lowerBound ?? next) ... next
        }
        return range
    }

    private func lastLine(ofEntry keyNode: Node, inFlow: Bool) throws -> Int {
        switch try place(ofValueFor: keyNode, inFlow: inFlow) {
        case let .none(position): line(at: position)
        case let .inline(range): line(at: max(range.lowerBound, range.upperBound - 1))
        case let .block(_, block): block.upperBound
        }
    }

    // MARK: - Scanning

    private func isFlow(_ mapping: Node.Mapping) -> Bool {
        guard let mark = mapping.mark else { return false }
        let start = skipProperties(position(of: mark))
        return start < text.count && text[start] == "{"
    }

    private func end(ofQuoted start: Int) throws -> Int {
        let quote = text[start]
        var position = start + 1
        while position < text.count {
            if text[position] == quote {
                guard quote == "'", position + 1 < text.count, text[position + 1] == "'" else { return position + 1 }
                position += 1
            } else if quote == "\"", text[position] == "\\" {
                position += 1
            }
            position += 1
        }
        throw failure
    }

    /// The end of a value in quotes, in brackets, or of plain text in
    /// brackets.
    private func end(ofFlowValue start: Int) throws -> Int {
        switch text[start] {
        case "\"",
             "'":
            return try end(ofQuoted: start)
        case "[",
             "{":
            break
        default:
            var position = start
            while position < text.count, !Self.isBreak(text[position]), !isComment(position),
                  !",[]{}".unicodeScalars.contains(text[position])
            {
                position += 1
            }
            return trimmedEnd(position, from: start)
        }
        var depth = 0
        var position = start
        // Whether a quote here starts a text, and is not a letter of one.
        var startsValue = true
        while position < text.count {
            let scalar = text[position]
            if isComment(position) {
                position = contentEnd(ofLine: line(at: position), withComment: true)
                continue
            }
            if startsValue, scalar == "\"" || scalar == "'" {
                position = try end(ofQuoted: position)
                startsValue = false
                continue
            }
            if scalar == "[" || scalar == "{" { depth += 1 }
            if scalar == "]" || scalar == "}" { depth -= 1 }
            position += 1
            if depth == 0 { return position }
            if "[{,:".unicodeScalars.contains(scalar) {
                startsValue = true
            } else if scalar != " ", scalar != "\t", !Self.isBreak(scalar) {
                startsValue = false
            }
        }
        throw failure
    }

    /// The comments in the text of a value.
    private func comments(in range: Range<Int>) throws -> [String] {
        var comments: [String] = []
        // The text of a block scalar has no comments, only its first line.
        let start = skipProperties(range.lowerBound)
        let isBlockScalar = start < text.count && (text[start] == "|" || text[start] == ">")
        var position = range.lowerBound
        var startsValue = true
        while position < range.upperBound {
            let scalar = text[position]
            if isComment(position) {
                let end = contentEnd(ofLine: line(at: position))
                comments.append(String(String.UnicodeScalarView(text[position ..< end])))
                position = max(end, position + 1)
                continue
            }
            if isBlockScalar, Self.isBreak(scalar) { break }
            if startsValue, scalar == "\"" || scalar == "'" {
                position = try end(ofQuoted: position)
                startsValue = false
                continue
            }
            position += 1
            if "[{,:-".unicodeScalars.contains(scalar) || Self.isBreak(scalar) {
                startsValue = true
            } else if scalar != " ", scalar != "\t" {
                startsValue = false
            }
        }
        return comments
    }

    private func plainEnd(_ start: Int) -> Int {
        var position = start
        while position < text.count, !Self.isBreak(text[position]), !isComment(position) {
            position += 1
        }
        return trimmedEnd(position, from: start)
    }

    private func trimmedEnd(_ end: Int, from start: Int) -> Int {
        var end = end
        while end > start, text[end - 1] == " " || text[end - 1] == "\t" {
            end -= 1
        }
        return end
    }

    private func skipSpaces(_ start: Int) -> Int {
        var position = start
        while position < text.count, text[position] == " " || text[position] == "\t" {
            position += 1
        }
        return position
    }

    /// Skips an anchor (`&name`) and a tag (`!!str`).
    private func skipProperties(_ start: Int) -> Int {
        var position = start
        while position < text.count, text[position] == "&" || text[position] == "!" {
            while position < text.count, text[position] != " ", text[position] != "\t", !Self.isBreak(text[position]) {
                position += 1
            }
            position = skipSpaces(position)
        }
        return position
    }

    /// A colon in a plain key ends it only before a space or a line break.
    private func isKeyEnd(_ position: Int) -> Bool {
        guard position < text.count else { return true }
        return text[position] == " " || text[position] == "\t" || Self.isBreak(text[position])
    }

    private func isComment(_ position: Int) -> Bool {
        guard text[position] == "#" else { return false }
        return position == 0 || text[position - 1] == " " || text[position - 1] == "\t" || Self.isBreak(text[position - 1])
    }

    /// The line breaks of libyaml.
    private static func isBreak(_ scalar: Unicode.Scalar) -> Bool {
        ["\n", "\r", "\u{85}", "\u{2028}", "\u{2029}"].contains(scalar)
    }

    // MARK: - Lines

    private mutating func findLines() {
        lines = [0]
        for index in text.indices where Self.isBreak(text[index]) {
            if text[index] == "\r", index + 1 < text.count, text[index + 1] == "\n" { continue }
            lines.append(index + 1)
        }
    }

    private func position(of mark: Mark) -> Int {
        guard lines.indices.contains(mark.line - 1) else { return text.count }
        return min(lines[mark.line - 1] + mark.column - 1, text.count)
    }

    private func line(at position: Int) -> Int {
        lines.lastIndex { $0 <= position } ?? 0
    }

    /// After the line break.
    private func end(ofLine line: Int) -> Int {
        line + 1 < lines.count ? lines[line + 1] : text.count
    }

    /// Before the spaces and the line break at the end.
    private func contentEnd(ofLine line: Int, withComment: Bool = false) -> Int {
        var end = end(ofLine: line)
        while end > lines[line], Self.isBreak(text[end - 1]) || (!withComment && (text[end - 1] == " " || text[end - 1] == "\t")) {
            end -= 1
        }
        return end
    }

    private func indent(ofLine line: Int) -> Int {
        text[lines[line] ..< end(ofLine: line)].prefix { $0 == " " }.count
    }

    /// Not blank and not a comment.
    private func isContent(_ line: Int) -> Bool {
        let start = skipSpaces(lines[line])
        return start < end(ofLine: line) && !Self.isBreak(text[start]) && text[start] != "#"
    }

    private func startsItem(_ line: Int) -> Bool {
        let start = lines[line] + indent(ofLine: line)
        return text[start] == "-" && (start + 1 == text.count || text[start + 1] == " " || Self.isBreak(text[start + 1]))
    }

    private func lastContent(before line: Int) -> Int {
        lines.indices.prefix(line).last(where: isContent) ?? line
    }

    private func lineText(_ range: ClosedRange<Int>) -> String {
        String(String.UnicodeScalarView(text[lines[range.lowerBound] ..< end(ofLine: range.upperBound)]))
    }

    private mutating func replaceText(_ range: Range<Int>, with new: String) {
        text.replaceSubrange(range, with: new.unicodeScalars)
        findLines()
    }

    private mutating func insert(_ new: [String], afterLine line: Int) {
        let position = end(ofLine: line)
        let needsBreak = position > 0 && !Self.isBreak(text[position - 1])
        replaceText(position ..< position, with: (needsBreak ? newline : "") + new.map { $0 + newline }.joined())
    }
}

// MARK: - Writing a value

extension SettingsFileEditor {
    static func rendered(_ value: SettingsValue, of key: SettingsKey, inFlow: Bool) -> String {
        switch value {
        case let .list(names) where key.kind == .names && names.count == 1:
            quoted(names[0], inFlow: inFlow)
        case let .list(names):
            "[" + names.map { quoted($0, inFlow: true) }.joined(separator: ", ") + "]"
        case let .text(text):
            // A word of Macterm's own (`off`) is not a boolean here.
            if [.theme, .font, .chord].contains(key.kind) { quoted(text, inFlow: inFlow) } else { text }
        case .bool,
             .integer,
             .number: value.scalarText
        // YAML has the quotes, so that nobody reads it as a number.
        case .pair: "\"\(value.scalarText)\""
        }
    }

    /// `text` as the user would write it: without quotes when it reads as
    /// the same text that way.
    static func quoted(_ text: String, inFlow: Bool) -> String {
        let scalars = Array(text.unicodeScalars)
        let special = inFlow ? "\"#:,[]{}" : "\"#:"
        let isPlain = scalars.first.map { $0.properties.isAlphabetic || ("0" ... "9").contains($0) } == true
            && scalars.last != " "
            && scalars.allSatisfy {
                !special.unicodeScalars.contains($0) && ((" " ... "~").contains($0) || $0.properties.isAlphabetic)
            }
            && Node(text).tag == Tag(.str)
        guard !isPlain else { return text }
        let escaped = scalars.map { scalar -> String in
            if scalar == "\"" || scalar == "\\" { return "\\\(scalar)" }
            let isShown = (" " ... "~").contains(scalar) || scalar.properties.isAlphabetic || scalar.properties.isEmoji
            return isShown ? String(scalar) : String(format: "\\U%08X", scalar.value)
        }
        return "\"" + escaped.joined() + "\""
    }
}

private extension SettingsValue {
    /// The text of a value that is not a list.
    var scalarText: String {
        switch self {
        case let .bool(value): value ? "true" : "false"
        case let .integer(value): String(value)
        case let .number(value): TerminalSettings.format(value)
        case let .text(value): value
        case let .pair(first, second): "\(first),\(second)"
        case .list: ""
        }
    }
}

// MARK: - The check

/// What a text says, with no comments, marks or quotes.
private indirect enum Tree: Equatable {
    case text(String)
    case list([Tree])
    case map([Entry])

    struct Entry: Equatable {
        let key: Tree
        var value: Tree
    }

    init(_ root: Node.Mapping?) {
        self = root.map { Tree(.mapping($0)) } ?? .map([])
    }

    init(_ node: Node) {
        switch node {
        case let .scalar(scalar): self = .text(scalar.string)
        case let .sequence(sequence): self = .list(sequence.map { Tree($0) })
        case let .mapping(mapping): self = .map(mapping.map { Entry(key: Tree($0.key), value: Tree($0.value)) })
        case let .alias(alias): self = .text("*\(alias.anchor.rawValue)")
        }
    }

    func setting(_ value: Tree, group: String, name: String) -> Tree {
        guard case var .map(groups) = self else { return self }
        let index = groups.firstIndex { $0.key == .text(group) } ?? groups.endIndex
        if index == groups.endIndex { groups.append(Entry(key: .text(group), value: .map([]))) }
        var keys: [Entry] = []
        if case let .map(entries) = groups[index].value { keys = entries }
        if let place = keys.firstIndex(where: { $0.key == .text(name) }) {
            keys[place].value = value
        } else {
            keys.append(Entry(key: .text(name), value: value))
        }
        groups[index].value = .map(keys)
        return .map(groups)
    }

    /// The forms that this can have with no such key. A group with no key
    /// left is `{}` or has no value.
    func removing(group: String, name: String) -> [Tree] {
        guard case var .map(groups) = self, let index = groups.firstIndex(where: { $0.key == .text(group) }),
              case let .map(keys) = groups[index].value
        else { return [self] }
        let rest = keys.filter { $0.key != .text(name) }
        let values: [Tree] = rest.isEmpty ? [.map([]), .text("")] : [.map(rest)]
        return values.map {
            groups[index].value = $0
            return .map(groups)
        }
    }
}

private extension SettingsValue {
    /// The forms that the value can have in the file. One name is text, or
    /// the last item of a list with one item in each line.
    func trees(for key: SettingsKey) -> [Tree] {
        guard case let .list(names) = self else { return [.text(scalarText)] }
        let texts = names.map { Tree.text($0) }
        return key.kind == .names && texts.count == 1 ? [.list(texts), texts[0]] : [.list(texts)]
    }
}
