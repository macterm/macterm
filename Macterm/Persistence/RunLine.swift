import Foundation

/// The `run:` line that Macterm writes for a foreground job. The line must run
/// the same again, so nil is the answer when nothing shows that it does.
///
/// There are two sources. The shell's OSC 133 marks give the line that the user
/// typed, with its quotes and its pipes. A program in the pane can write those
/// marks, so the line counts only when its words are the arguments of the
/// job's processes. The arguments give each word of one command, but no pipe
/// and no redirect.
enum RunLine {
    /// One process of the job: its arguments, and whether its standard input
    /// and output are the terminal.
    struct Process: Equatable {
        var argv: [String]
        var onTerminal: Bool
    }

    static func line(typed: String?, job: [Process]) -> String? {
        guard !job.isEmpty else { return nil }
        if let typed {
            guard let commands = Command.parse(typed), let first = commands.first, let last = commands.last,
                  last.next == nil, commands.dropLast().allSatisfy({ $0.next == "|" })
            else { return nil }
            // A file that a redirect names and a variable before the command
            // do not show on the job, so a line with one is never taken and
            // never cut down to its arguments.
            guard !commands.contains(where: { $0.redirects || $0.assigns }) else { return nil }
            // A loop or a block runs more than the process that is in front.
            if let word = first.words.first.flatMap(\.self), keywords.contains(word) { return nil }
            if matches(commands, job) {
                let line = typed[first.start ..< last.end]
                    .replacingOccurrences(of: "\\\n", with: "")
                    .replacingOccurrences(of: "|\n", with: "| ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return line.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) ? nil : line
            }
            if commands.count > 1 { return nil }
        }
        guard job.count == 1, job[0].onTerminal else { return nil }
        return quoted(job[0].argv)
    }

    /// The command line of one argument vector, nil for a word that no quote
    /// writes the same in sh, zsh, fish and nushell.
    static func quoted(_ argv: [String]) -> String? {
        guard let program = argv.first, !program.isEmpty else { return nil }
        // A program that sets its own title (`npm run dev`) has one argument
        // that is the whole line. A name such as `nginx: master` is no line.
        if let title = title(argv) {
            let parts = title.split(separator: " ")
            return parts.allSatisfy { $0.allSatisfy(isPlain) && !$0.hasSuffix(":") } ? title : nil
        }
        // A title of one word (`pnpm`) leaves empty arguments where the real
        // ones were.
        if argv.count > 1, argv.dropFirst().allSatisfy(\.isEmpty) { return nil }
        // nushell does not run a quoted program.
        guard program.allSatisfy(isPlain) else { return nil }
        var quoted: [String] = []
        for word in argv {
            if !word.isEmpty, word.allSatisfy(isPlain), !word.hasPrefix("="), !word.hasPrefix("~") {
                quoted.append(word)
            } else if word.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) {
                return nil
            } else if !word.contains("'"), !word.contains("\\\\") {
                quoted.append("'\(word)'")
            } else if !word.contains(where: { "\"\\$`!".contains($0) }) {
                quoted.append("\"\(word)\"")
            } else {
                return nil
            }
        }
        return quoted.joined(separator: " ")
    }

    private static func isPlain(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || "_@%+=:,./-~".contains(character)
    }

    private static func title(_ argv: [String]) -> String? {
        guard let first = argv.first, first.contains(" "), !first.contains("/"),
              argv.dropFirst().allSatisfy(\.isEmpty)
        else { return nil }
        return first
    }

    private static let keywords: Set<String> = ["for", "while", "until", "if", "case", "loop", "function", "{"]
    /// Words before a command that become the command, or go away.
    private static let wrappers: Set<String> = ["command", "exec", "nice", "nohup", "noglob", "time"]
    /// The options that an alias of a system adds to `ls` and `grep`. No other
    /// option can be missing from a line: it can be one that keeps a command
    /// harmless, such as `--dry-run`.
    private static let aliasOptions = ["--color", "--colour", "--exclude-dir"]

    private static func matches(_ commands: [Command], _ job: [Process]) -> Bool {
        guard commands.count == job.count else { return false }
        // A command with no pipe whose process is not on the terminal has a
        // redirect that the line does not show.
        if commands.count == 1, !job[0].onTerminal { return false }
        var unused = job
        return commands.allSatisfy { command in
            guard let index = unused.firstIndex(where: { matches(command.words, $0.argv) }) else { return false }
            unused.remove(at: index)
            return true
        }
    }

    /// Whether the words of a typed command are the arguments `argv`. A word
    /// is nil when the shell changes it (a variable), so it matches nothing.
    private static func matches(_ typed: [String?], _ argv: [String]) -> Bool {
        var words = typed[...]
        while let word = words.first.flatMap(\.self), wrappers.contains(word) {
            words = words.dropFirst()
        }
        guard var head = words.first.flatMap(\.self) else { return false }
        // nushell's `^` says that the word is a program.
        if head.hasPrefix("^") { head.removeFirst() }
        if let title = title(argv) { return ([head] + words.dropFirst().map { $0 ?? "" }).joined(separator: " ") == title }
        for start in argv.indices {
            // Words before the program are an interpreter and its options.
            guard start < 2 || argv[1 ..< start].allSatisfy({ $0.hasPrefix("-") }) else { break }
            guard isProgram(head, argv[start]) else { continue }
            var rest = words.dropFirst()
            var arguments = argv[(start + 1)...]
            while let argument = arguments.first {
                if let word = rest.first, word == argument {
                    rest = rest.dropFirst()
                } else if start == 0, aliasOptions.contains(where: argument.hasPrefix) {
                    // `grep` runs `grep --color=auto`.
                } else {
                    break
                }
                arguments = arguments.dropFirst()
            }
            if rest.isEmpty, arguments.isEmpty { return true }
        }
        return false
    }

    private static func isProgram(_ word: String, _ argument: String) -> Bool {
        if word == argument { return true }
        let path = word.hasPrefix("~/") || word.hasPrefix("./") ? String(word.dropFirst()) : "/" + word
        return argument.hasSuffix(path)
    }

    private static func isAssignment(_ word: String) -> Bool {
        guard let equals = word.firstIndex(of: "="), equals != word.startIndex else { return false }
        return word[..<equals].allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    /// One command of a typed line.
    private struct Command {
        var words: [String?] = []
        /// A redirect names a file.
        var redirects = false
        /// A variable is set before the command.
        var assigns = false
        /// The operator after it, nil at the end of the line.
        var next: String?
        var start: String.Index
        var end: String.Index

        /// The commands of `line`, nil when it does not read: an open quote, a
        /// subshell or a substitution.
        static func parse(_ line: String) -> [Command]? {
            var commands: [Command] = []
            var command = Command(start: line.startIndex, end: line.startIndex)
            var word: String?
            var changed = false
            // The next word is the file of a redirect.
            var isTarget = false
            var index = line.startIndex

            func endWord() {
                if isTarget, word != nil || changed {
                    isTarget = false
                } else if word != nil || changed {
                    let isCommand = command.words.allSatisfy { $0.map(wrappers.contains) ?? false }
                    if isCommand, word.map(isAssignment) ?? false || word == "env" { command.assigns = true }
                    command.words.append(changed ? nil : word)
                }
                word = nil
                changed = false
            }
            func take() -> Character? {
                guard index < line.endIndex else { return nil }
                defer { index = line.index(after: index) }
                return line[index]
            }
            func peek() -> Character? {
                index < line.endIndex ? line[index] : nil
            }

            while let character = take() {
                switch character {
                case " ",
                     "\t":
                    endWord()
                case "'":
                    var text = word ?? ""
                    while true {
                        guard let next = take() else { return nil }
                        if next == "'" { break }
                        text.append(next)
                    }
                    word = text
                case "\"":
                    var text = word ?? ""
                    while true {
                        guard var next = take() else { return nil }
                        if next == "\"" { break }
                        if next == "$" || next == "`" { changed = true }
                        if next == "\\", let escaped = peek(), "\"\\$`".contains(escaped) { next = take() ?? next }
                        text.append(next)
                    }
                    word = text
                case "\\":
                    guard let next = take() else { return nil }
                    if next != "\n" { word = (word ?? "") + String(next) }
                case "<",
                     ">":
                    // `2>` names its stream in the word before.
                    let stream = word
                    let isStream = stream.map { !$0.isEmpty && $0.allSatisfy(\.isNumber) } ?? false
                    if isStream { word = nil }
                    endWord()
                    if peek() == ">" { index = line.index(after: index) }
                    if peek() == "&" {
                        index = line.index(after: index)
                        while let next = peek(), next.isNumber || next == "-" {
                            index = line.index(after: index)
                        }
                    } else {
                        command.redirects = true
                        isTarget = true
                    }
                case "|",
                     "&",
                     ";",
                     "\n":
                    let operatorStart = line.index(before: index)
                    var name = String(character)
                    if character != "\n", peek() == character || (character == "|" && peek() == "&"), let next = take() {
                        name.append(next)
                    }
                    endWord()
                    if command.words.isEmpty {
                        // A line break after an operator continues the line.
                        if character == "\n" { continue }
                        return nil
                    }
                    command.next = name == "|&" ? "|" : name == "\n" ? ";" : name
                    command.end = operatorStart
                    commands.append(command)
                    command = Command(start: index, end: index)
                case "(",
                     ")":
                    return nil
                default:
                    // The shell changes these words.
                    if "$`*?[{".contains(character) || (character == "~" && word == nil && !command.words.isEmpty) {
                        changed = true
                    }
                    word = (word ?? "") + String(character)
                }
            }
            endWord()
            if !command.words.isEmpty {
                command.end = line.endIndex
                commands.append(command)
            }
            // `;` at the end of a line ends it.
            if commands.last?.next == ";" { commands[commands.count - 1].next = nil }
            return commands.isEmpty ? nil : commands
        }
    }
}
