import Foundation

/// The `run:` line that Macterm writes for a foreground job. The line must run
/// the same again, so nil is the answer when nothing shows that it does.
///
/// There are two sources. The shell's OSC 133 marks give the line that the user
/// typed, with its quotes and its pipes. A program in the pane can write those
/// marks, so the line counts only when its words are the arguments of the
/// job's processes. The arguments give each word of one command, but no pipe
/// and no redirect.
///
/// A typed word that the shell expands counts only when Macterm expands it to
/// the same arguments: `~`, `$HOME` and a file pattern. Nothing else that the
/// shell changes can be shown, so it matches no argument.
///
/// An argument can also be the value of a variable, such as a token. With no
/// line that matches, the arguments are written only when none of them is likely
/// to be one (`shown`).
enum RunLine {
    /// One process of the job: its arguments, and whether its standard input
    /// and output are the terminal.
    struct Process: Equatable {
        var argv: [String]
        var onTerminal: Bool
    }

    /// What expands the words of a typed line as the shell of the job did. With
    /// neither value, a word that needs it matches nothing.
    struct Shell {
        var home: String?
        /// The folder of the job, on this Mac.
        var folder: String?
    }

    static func line(typed: String?, job: [Process], shell: Shell = Shell()) -> String? {
        guard !job.isEmpty else { return nil }
        if let typed {
            if typed.contains(where: hidesASCII) { return nil }
            guard let commands = Command.parse(typed, home: shell.home), let first = commands.first, let last = commands.last,
                  last.next == nil, commands.dropLast().allSatisfy({ $0.next == "|" })
            else { return nil }
            // A file that a redirect names and a variable before the command
            // do not show on the job, so a line with one is never taken and
            // never cut down to its arguments.
            guard !commands.contains(where: { $0.redirects || $0.assigns }) else { return nil }
            // A loop or a block runs more than the process that is in front.
            if let word = first.words.first?.text, keywords.contains(word) { return nil }
            if matches(commands, job, folder: shell.folder) {
                let line = typed[first.start ..< last.end]
                    .replacingOccurrences(of: "\\\n", with: "")
                    .replacingOccurrences(of: "|\n", with: "| ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return line.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) ? nil : line
            }
            if commands.count > 1 { return nil }
        }
        guard job.count == 1, job[0].onTerminal else { return nil }
        let argv = job[0].argv
        let words = title(argv)?.split(separator: " ").map(String.init) ?? argv
        guard !shown(words, typed: typed, shell: shell).contains(false) else { return nil }
        return quoted(argv)
    }

    /// Which words of a command a file or a message can have, because they are
    /// not likely to be the value of a variable. The first word names the
    /// program. Each other word is one of these:
    /// - a word that the typed line has as it is,
    /// - the name of a file or folder that is there, or a name with a usual
    ///   file extension,
    /// - a flag with no value (`-la`, `-j8`, `--watch`),
    /// - a number of five digits or less,
    /// - a subcommand: the first or second word after a tool that has them
    ///   (`npm run dev`), with no flag before it.
    ///
    /// A typed line with a `$` or a backtick takes the numbers and the
    /// subcommands away, because such a word can then be the value.
    static func shown(_ words: [String], typed: String?, shell: Shell = Shell()) -> [Bool] {
        let literals = Set(typed.flatMap { Command.parse($0, home: shell.home) }?
            .flatMap(\.words).filter { !$0.isUnknown }.map(\.text) ?? [])
        let expands = typed?.contains { $0 == "$" || $0 == "`" } ?? false
        // A script tool runs as its interpreter and its file (`node …/yarn`).
        let names = words.prefix(2).map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
        let tool = words.first.map(isInterpreter) == true ? 1 : 0
        let isTool = names.count > tool && tools.contains(names[tool])
        var afterFlag = false
        return words.enumerated().map { index, word in
            defer { afterFlag = word.hasPrefix("-") }
            if index == 0 || isTool && index == tool || literals.contains(word) || isFile(word, in: shell.folder) { return true }
            let isValue: (String) -> Bool = { !expands && isNumber($0) }
            if isValue(word) { return true }
            if word.hasPrefix("-") {
                let parts = word.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                guard isFlag(parts[0]), !expands || parts[0].allSatisfy({ !$0.isNumber }) else { return false }
                return parts.count == 1 || isValue(parts[1]) || isFile(parts[1], in: shell.folder)
            }
            return !expands && isTool && index <= tool + 2 && !afterFlag && word.count <= 20
                && word.allSatisfy { isSmall($0) || "-:".contains($0) }
        }
    }

    private static let tools: Set<String> = [
        "brew",
        "bun",
        "cargo",
        "deno",
        "docker",
        "git",
        "go",
        "gradle",
        "just",
        "kubectl",
        "make",
        "mise",
        "mvn",
        "npm",
        "pip",
        "pnpm",
        "podman",
        "poetry",
        "rails",
        "rake",
        "swift",
        "terraform",
        "uv",
        "yarn",
        "zig",
    ]

    private static let extensions: Set<String> = [
        "c", "conf", "cpp", "css", "csv", "go", "h", "html", "java", "js", "json", "jsx", "kt", "lock", "log", "lua",
        "md", "nix", "php", "py", "rb", "rs", "sh", "sql", "swift", "toml", "ts", "tsx", "txt", "xml", "yaml", "yml", "zig",
    ]

    private static func isFile(_ word: String, in folder: String?) -> Bool {
        if isThere(word, in: folder) { return true }
        let name = (word as NSString).lastPathComponent
        return word.count <= 60 && !word.hasPrefix("-")
            && word.allSatisfy { isSmall($0) || $0.isASCII && $0.isNumber || "-_./".contains($0) }
            && extensions.contains((name as NSString).pathExtension)
    }

    private static func isSmall(_ character: Character) -> Bool {
        character.isASCII && character.isLowercase
    }

    private static func isNumber(_ word: String) -> Bool {
        !word.isEmpty && word.count <= 5 && word.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// A flag alone. A short one has three letters at most, or one letter and
    /// two digits, because a longer word can hold its value (`-pSECRET`).
    private static func isFlag(_ word: String) -> Bool {
        if word == "-" || word == "--" { return true }
        if word.hasPrefix("--") {
            return word.count <= 30 && word.dropFirst(2).allSatisfy { isSmall($0) || $0 == "-" }
        }
        let letters = word.dropFirst()
        guard word.hasPrefix("-"), let first = letters.first, letters.count <= 3, first.isASCII, first.isLetter else { return false }
        let rest = letters.dropFirst()
        return rest.allSatisfy { $0.isASCII && $0.isLetter } || rest.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private static func isThere(_ word: String, in folder: String?) -> Bool {
        guard !word.isEmpty else { return false }
        let path = word.hasPrefix("/") ? word : folder.map { "\($0)/\(word)" }
        return path.map { FileManager.default.fileExists(atPath: $0) } ?? false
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
        // This path loses the virtual environment that started Python.
        if program.hasSuffix(pythonApp) { return nil }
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

    private static let keywords: Set<String> = [
        "for",
        "while",
        "until",
        "if",
        "case",
        "loop",
        "function",
        "{",
        "repeat",
        "select",
        "coproc",
    ]
    /// Words before a command that become the command, or go away.
    private static let wrappers: Set<String> = ["command", "exec", "nice", "nohup", "noglob", "time"]
    /// The options that an alias of a system adds to `ls` and `grep`. No other
    /// option can be missing from a line: it can be one that keeps a command
    /// harmless, such as `--dry-run`.
    private static let aliasOptions = ["--color", "--colour", "--exclude-dir"]

    /// `job` is in the order of its process ids, which is the order in which a
    /// shell starts the commands of a pipeline.
    private static func matches(_ commands: [Command], _ job: [Process], folder: String?) -> Bool {
        guard commands.count == job.count else { return false }
        // A command with no pipe whose process is not on the terminal has a
        // redirect that the line does not show.
        if commands.count == 1, !job[0].onTerminal { return false }
        return zip(commands, job).allSatisfy { matches($0.words, $1.argv, folder: folder) }
    }

    /// A character that reads as one, such as `;` with a combining mark, while
    /// the shell reads the ASCII character in it.
    private static func hidesASCII(_ character: Character) -> Bool {
        // A letter with a mark (a decomposed `é`) is a letter to the shell too.
        character.unicodeScalars.count > 1 && character.unicodeScalars.first?.isASCII == true
            && !character.isLetter && !character.isNumber && character != "\r\n"
    }

    /// Whether the words of a typed command are the arguments `argv`.
    private static func matches(_ typed: [Word], _ argv: [String], folder: String?) -> Bool {
        var words = typed[...]
        // `noglob` hands a pattern to the program as it is.
        if words.first?.text == "noglob", words.contains(where: \.isPattern) { return false }
        while let word = words.first, word.isLiteral, wrappers.contains(word.text) {
            words = words.dropFirst()
        }
        guard let program = words.first, program.isLiteral else { return false }
        var head = program.text
        // nushell's `^` says that the word is a program.
        if head.hasPrefix("^") { head.removeFirst() }
        if let title = title(argv) {
            return words.allSatisfy(\.isLiteral)
                && ([head] + words.dropFirst().map(\.text)).joined(separator: " ") == title
        }
        // The arguments that each word stands for: one, or the files of a
        // pattern.
        var expected: [[String]] = []
        for word in words.dropFirst() {
            if word.isUnknown { return false }
            if word.isLiteral {
                expected.append([word.text])
            } else {
                let files = folder.map { files(word.pattern, in: $0) } ?? []
                if files.isEmpty { return false }
                expected.append(files)
            }
        }
        for start in argv.indices {
            // The one word before a program is the interpreter of its script.
            // With an option, such as `bash -n`, the script does not run as
            // it does alone.
            guard start == 0 || (start == 1 && isInterpreter(argv[0]) && argv[1].contains("/") && !argv[1].hasPrefix("-")) else { break }
            guard isProgram(head, argv[start], folder: folder) else { continue }
            var rest = expected[...]
            var arguments = argv[(start + 1)...]
            while let argument = arguments.first {
                if let next = rest.first, Array(arguments.prefix(next.count)) == next {
                    rest = rest.dropFirst()
                    arguments = arguments.dropFirst(next.count)
                } else if start == 0, aliasOptions.contains(where: argument.hasPrefix) {
                    // `grep` runs `grep --color=auto`.
                    arguments = arguments.dropFirst()
                } else {
                    break
                }
            }
            if rest.isEmpty, arguments.isEmpty { return true }
        }
        return false
    }

    /// The files that the pattern of a typed word names in `folder` now, in the
    /// spelling of the pattern. Empty when they are too many to be a command.
    private static func files(_ pattern: String, in folder: String) -> [String] {
        let base = pattern.hasPrefix("/") ? "" : escaped(folder) + "/"
        var result = glob_t()
        defer { globfree(&result) }
        guard glob(base + pattern, 0, nil, &result) == 0, result.gl_pathc <= 1000 else { return [] }
        let dropped = base.isEmpty ? 0 : folder.utf8.count + 1
        return (0 ..< Int(result.gl_pathc)).compactMap { index in
            result.gl_pathv[index].map { String(decoding: Array(String(cString: $0).utf8.dropFirst(dropped)), as: UTF8.self) }
        }
    }

    private static func escaped(_ text: String) -> String {
        text.reduce(into: "") { result, character in
            if "*?[]\\{}".contains(character) { result.append("\\") }
            result.append(character)
        }
    }

    private static func isProgram(_ word: String, _ argument: String, folder: String?) -> Bool {
        if word == argument { return true }
        // A name that the shell finds in `PATH`.
        if !word.contains("/") {
            // macOS runs a Python of a framework under another name.
            if argument.hasSuffix(pythonApp) { return isPython(word) }
            // A relative argument is a script of the folder, not of `PATH`.
            return argument.hasPrefix("/") && argument.hasSuffix("/" + word)
        }
        // A path is from the folder, so another program can have the same end.
        guard let folder else { return false }
        let path = word.hasPrefix("/") ? word : folder + "/" + word
        // A Python of a framework by its path, such as that of a virtual
        // environment: a link to the same version of the framework.
        if argument.hasSuffix(pythonApp) {
            let version = argument.dropLast(pythonApp.count).dropLast("/Resources".count)
            return URL(fileURLWithPath: path).resolvingSymlinksInPath().path.hasPrefix(version + "/bin/python")
        }
        return !word.hasPrefix("/") && URL(fileURLWithPath: path).standardized.path == argument
    }

    private static let pythonApp = "/Python.app/Contents/MacOS/Python"

    /// `python`, `python3` or `python3.13`.
    private static func isPython(_ name: String) -> Bool {
        name.hasPrefix("python") && name.dropFirst("python".count).allSatisfy { $0.isNumber || $0 == "." }
    }

    private static func isInterpreter(_ argument: String) -> Bool {
        let name = URL(fileURLWithPath: argument).lastPathComponent
        return interpreters.contains(name) || isPython(name) || name == "Python"
    }

    private static let interpreters: Set<String> = [
        "sh", "bash", "zsh", "fish", "nu", "dash", "ksh", "node", "ruby", "perl", "php", "deno", "bun",
    ]

    private static func isAssignment(_ word: String) -> Bool {
        guard let equals = word.firstIndex(of: "="), equals != word.startIndex else { return false }
        return word[..<equals].allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    /// One word of a typed line, as far as the shell's expansion is known.
    private struct Word {
        /// The word with no quotes and with `~` and `$HOME` expanded.
        var text = ""
        /// `text` as a `glob` pattern, with what was quoted escaped.
        var pattern = ""
        var isPattern = false
        /// The shell changes it in a way that Macterm does not know.
        var isUnknown = false
        /// A part of it was in quotes or after a backslash.
        var isQuoted = false

        var isLiteral: Bool { !isPattern && !isUnknown }

        mutating func append(_ literal: some StringProtocol) {
            text += literal
            pattern += RunLine.escaped(String(literal))
        }
    }

    /// One command of a typed line.
    private struct Command {
        var words: [Word] = []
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
        static func parse(_ line: String, home: String?) -> [Command]? {
            var commands: [Command] = []
            var command = Command(start: line.startIndex, end: line.startIndex)
            var word: Word?
            // The next word is the file of a redirect.
            var isTarget = false
            var index = line.startIndex

            func endWord() {
                if isTarget, word != nil {
                    isTarget = false
                } else if let word {
                    let isCommand = command.words.allSatisfy { wrappers.contains($0.text) || $0.text == "env" }
                    // `env` with words after it can set variables.
                    if isCommand, isAssignment(word.text) || command.words.last?.text == "env" { command.assigns = true }
                    command.words.append(word)
                }
                word = nil
            }
            func take() -> Character? {
                guard index < line.endIndex else { return nil }
                defer { index = line.index(after: index) }
                return line[index]
            }
            func peek() -> Character? {
                index < line.endIndex ? line[index] : nil
            }
            func literal(_ text: some StringProtocol) {
                word = word ?? Word()
                word?.append(text)
            }
            func pattern(_ text: String) {
                word = word ?? Word()
                word?.text += text
                word?.pattern += text
                word?.isPattern = true
            }
            func unknown(_ character: Character) {
                literal(String(character))
                word?.isUnknown = true
            }
            func expandHome() {
                if let home, !home.isEmpty { literal(home) } else { unknown("~") }
            }
            func quoted() {
                word = word ?? Word()
                word?.isQuoted = true
            }
            /// An interactive shell replaces `!` with a line of its history.
            func history() {
                if peek().map({ " \t=\"".contains($0) }) ?? true { literal("!") } else { unknown("!") }
            }
            /// A `$`. `$HOME` is the one variable whose value Macterm knows.
            func variable(inQuotes: Bool) {
                // A `$` that ends a word is itself. bash reads `$"…"` outside
                // quotes as another string.
                if peek().map({ " \t|&;<>\n".contains($0) || inQuotes && $0 == "\"" }) ?? true { return literal("$") }
                let rest = line[index...]
                for name in ["HOME", "{HOME}"] where rest.hasPrefix(name) {
                    let after = rest.dropFirst(name.count).first
                    // A longer name, or a zsh modifier such as `$HOME:t`.
                    let modifier = rest.dropFirst(name.count + 1).first
                    let isModified = after == ":" && (modifier.map { $0.isLetter || $0 == "&" } ?? false)
                    let goesOn = isModified || after == "["
                    let isLonger = name == "HOME" && (after.map { $0.isLetter || $0.isNumber || $0 == "_" } ?? false)
                    if goesOn || isLonger { break }
                    index = line.index(index, offsetBy: name.count)
                    return expandHome()
                }
                unknown("$")
            }

            while let character = take() {
                switch character {
                case " ",
                     "\t":
                    endWord()
                case "'":
                    quoted()
                    while true {
                        // A line break in quotes does not stay as it is.
                        guard let next = take(), !next.isNewline else { return nil }
                        if next == "'" { break }
                        literal(String(next))
                    }
                case "\"":
                    quoted()
                    while true {
                        guard var next = take(), !next.isNewline else { return nil }
                        if next == "\"" { break }
                        if next == "$" {
                            variable(inQuotes: true)
                            continue
                        }
                        if next == "`" { word?.isUnknown = true }
                        if next == "!" {
                            history()
                            continue
                        }
                        if next == "\\", let escaped = peek(), "\"\\$`".contains(escaped) { next = take() ?? next }
                        literal(String(next))
                    }
                case "\\":
                    guard let next = take() else { return nil }
                    if next != "\n" {
                        quoted()
                        literal(String(next))
                    }
                case "<",
                     ">":
                    // `2>` names its stream in the word before.
                    let isStream = word.map { !$0.isQuoted && !$0.text.isEmpty && $0.text.allSatisfy(\.isNumber) } ?? false
                    if isStream { word = nil }
                    endWord()
                    if peek() == ">" { index = line.index(after: index) }
                    // `>&2` and `>&-` copy a stream. `>&name` writes a file.
                    let rest = line[index...]
                    let digits = rest.dropFirst().prefix { $0.isNumber || $0 == "-" }
                    let end = rest.dropFirst(digits.count + 1).first
                    if peek() == "&", digits == "-" || (!digits.isEmpty && digits.allSatisfy(\.isNumber)),
                       end.map({ " \t|&;<>\n".contains($0) }) ?? true
                    {
                        index = line.index(index, offsetBy: digits.count + 1)
                    } else {
                        if peek() == "&" { index = line.index(after: index) }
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
                case "$":
                    variable(inQuotes: false)
                case "!":
                    history()
                case "~" where word == nil:
                    // `~name` and `~+` are other folders.
                    if peek().map({ "/ \t|&;<>\n".contains($0) }) ?? true { expandHome() } else { unknown("~") }
                case "*",
                     "?":
                    // `**` goes into folders, which `glob` does not.
                    let isDeep = character == "*" && peek() == "*"
                    pattern(String(character))
                    if isDeep { word?.isUnknown = true }
                case "[":
                    // `[a-z]` is one pattern. A `[` alone is a word, the
                    // command `[`. `[^a]` and `[[:digit:]]` are not the same
                    // for `glob` and the shell.
                    let rest = line[index...]
                    let set = rest.prefix { $0.isLetter || $0.isNumber || "-_.!,".contains($0) }
                    if !set.isEmpty, rest.dropFirst(set.count).first == "]" {
                        pattern("[\(set)]")
                        index = line.index(index, offsetBy: set.count + 1)
                    } else if peek().map({ " \t".contains($0) }) ?? true {
                        literal("[")
                    } else {
                        unknown("[")
                    }
                case "{":
                    // With no `,` and no `..`, braces are themselves (`@{u}`).
                    let rest = line[index...]
                    let inside = rest.prefix { $0.isLetter || $0.isNumber || "-_.".contains($0) }
                    if rest.dropFirst(inside.count).first == "}", !inside.contains("..") {
                        literal("{\(inside)}")
                        index = line.index(index, offsetBy: inside.count + 1)
                    } else {
                        unknown(character)
                    }
                case "`":
                    unknown(character)
                case "=" where word == nil && !command.words.isEmpty:
                    // zsh's `=name` is the path of a program.
                    unknown(character)
                default:
                    literal(String(character))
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
