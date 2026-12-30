import Foundation
@testable import Macterm
import Testing

@MainActor
struct RunLineTests {
    private func process(_ argv: String..., onTerminal: Bool = true) -> RunLine.Process {
        RunLine.Process(argv: argv, onTerminal: onTerminal)
    }

    @Test
    func typedLineKeepsItsQuotes() {
        let job = [process("tail", "-f", "harvest notes.log")]
        #expect(RunLine.line(typed: "tail -f 'harvest notes.log'", job: job) == "tail -f 'harvest notes.log'")
    }

    @Test
    func typedPipelineIsKept() {
        let job = [
            process("tail", "-f", "notes.md", onTerminal: false),
            process("grep", "--color=auto", "clover", onTerminal: false),
        ]
        let line = "tail -f notes.md | grep clover"
        #expect(RunLine.line(typed: line, job: job) == line)
        #expect(RunLine.line(typed: "tail -f notes.md |\ngrep clover", job: job) == line)
    }

    @Test
    func pipelineWithoutItsLineIsNotWritten() {
        let job = [process("tail", "-f", "notes.md", onTerminal: false), process("grep", "clover", onTerminal: false)]
        #expect(RunLine.line(typed: nil, job: job) == nil)
        #expect(RunLine.line(typed: "tail -f other.md | grep clover", job: job) == nil)
        #expect(RunLine.line(typed: nil, job: [process("tail", "-f", "notes.md", onTerminal: false)]) == nil)
    }

    @Test
    func scriptIsWrittenAsTyped() {
        #expect(RunLine.line(typed: "./graze.sh", job: [process("/bin/bash", "./graze.sh")]) == "./graze.sh")
        #expect(
            RunLine.line(typed: "sh loop.sh \"two words\"", job: [process("sh", "loop.sh", "two words")])
                == "sh loop.sh \"two words\""
        )
    }

    @Test
    func argumentsAloneAreQuoted() {
        #expect(RunLine.line(typed: nil, job: [process("sh", "loop.sh", "two words")]) == nil)
        #expect(RunLine.quoted(["sh", "loop.sh", "two words"]) == "sh loop.sh 'two words'")
        #expect(RunLine.line(typed: nil, job: [process("/bin/bash", "./graze.sh")]) == "/bin/bash ./graze.sh")
        #expect(RunLine.quoted(["echo", "it's", "a b"]) == "echo \"it's\" 'a b'")
        #expect(RunLine.quoted(["echo", "it's $HOME"]) == nil)
        #expect(RunLine.quoted(["echo", "two\nlines"]) == nil)
        #expect(RunLine.quoted(["grep", "", "a.log"]) == "grep '' a.log")
        #expect(RunLine.quoted(["/Applications/My App/bin/x"]) == nil)
    }

    @Test
    func aTitleThatAProgramSetsIsItsLine() {
        #expect(RunLine.quoted(["npm run dev", "", ""]) == "npm run dev")
        #expect(RunLine.quoted(["nginx: master process"]) == nil)
        #expect(RunLine.line(typed: "npm run dev", job: [process("npm run dev")]) == "npm run dev")
    }

    @Test
    func aTitleOfOneWordIsNotALine() {
        #expect(RunLine.quoted(["pnpm", "", ""]) == nil)
        #expect(RunLine.line(typed: "pnpm dev", job: [process("pnpm", "", "")]) == nil)
        #expect(RunLine.line(typed: "grep ''", job: [process("grep", "")]) == "grep ''")
    }

    @Test(arguments: [
        "sleep 1 && make", "cd web && sleep 1", "for i in 1 2; do sleep 1; done", "(sleep 1)", "sleep 1 'open",
        "X=$Y sleep 1", "PATH=/tmp sleep 1", "env X=1 sleep 1", "sleep 1 > notes.md", "sleep 1 2>~/.zshrc",
    ])
    func aLineThatTheJobCannotShowGivesNoLine(typed: String) {
        #expect(RunLine.line(typed: typed, job: [process("sleep", "1")]) == nil)
    }

    @Test
    func aVariableOrAPatternGivesTheExpandedArgument() {
        #expect(RunLine.line(typed: "tail -f $LOG", job: [process("tail", "-f", "a.log")]) == "tail -f a.log")
        #expect(RunLine.line(typed: "tail -f *.log", job: [process("tail", "-f", "a.log")]) == "tail -f a.log")
    }

    /// Output in a pane can write the marks. A line that drops an option or a
    /// quote, or adds a command, is not taken.
    @Test
    func aLineThatTheJobDoesNotShowIsNotTaken() {
        let job = [process("rsync", "--dry-run", "a.txt", "b.txt")]
        #expect(RunLine.line(typed: "rsync a.txt b.txt", job: job) == "rsync --dry-run a.txt b.txt")
        #expect(RunLine.line(typed: "curl example.test", job: job) == "rsync --dry-run a.txt b.txt")
        #expect(RunLine.line(typed: "rsync a.txt b.txt | sh", job: job) == nil)
        #expect(RunLine.line(typed: "find . -name *.log", job: [process("find", ".", "-name", "*.log")]) == "find . -name '*.log'")
    }

    @Test
    func wrappersAndNushellsCaretStayInTheLine() {
        #expect(RunLine.line(typed: "nice node s.js", job: [process("node", "s.js")]) == "nice node s.js")
        #expect(RunLine.line(typed: "^find . -newer x", job: [process("find", ".", "-newer", "x")]) == "^find . -newer x")
    }

    @Test
    func aDuplicatedStreamIsNoFile() {
        let job = [process("make", onTerminal: false), process("tee", "build.log", onTerminal: false)]
        #expect(RunLine.line(typed: "make 2>&1 | tee build.log", job: job) == "make 2>&1 | tee build.log")
    }

    @Test(arguments: [
        ("tail -f ~/demo/a.md | grep x", "/Users/x/demo/a.md"),
        ("tail -f \"$HOME/demo/a.md\" | grep x", "/Users/x/demo/a.md"),
        ("tail -f ${HOME}/demo/a.md | grep x", "/Users/x/demo/a.md"),
        ("tail -f ~ | grep x", "/Users/x"),
    ])
    func theHomeFolderIsExpandedAsTheShellDoes(typed: String, argument: String) {
        let job = [process("tail", "-f", argument, onTerminal: false), process("grep", "x", onTerminal: false)]
        #expect(RunLine.line(typed: typed, job: job, shell: .init(home: "/Users/x")) == typed)
        #expect(RunLine.line(typed: typed, job: job, shell: .init(home: "/Users/y")) == nil)
        #expect(RunLine.line(typed: typed, job: job) == nil)
    }

    /// Each of these can stand for any argument, or runs a command.
    @Test(arguments: [
        "tail -f $LOG | grep x", "tail -f $HOMEDIR | grep x", "tail -f $HOME:h | grep x", "tail -f ~x | grep x",
        "tail -f `echo a.md` | grep x", "tail -f \"$(echo a.md)\" | grep x", "tail -f {a,b}.md | grep x",
        "tail -f **/a.md | grep x", "tail -f =ls | grep x", "tail -f '~/a.md' | grep x",
    ])
    func aWordThatMactermCannotExpandMatchesNothing(typed: String) {
        let job = [process("tail", "-f", "/Users/x/a.md", onTerminal: false), process("grep", "x", onTerminal: false)]
        #expect(RunLine.line(typed: typed, job: job, shell: .init(home: "/Users/x", folder: "/")) == nil)
    }

    @Test
    func aPatternCountsWhenItNamesTheArgumentsNow() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("run line [1] \(getpid())")
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["a.md", "b.md", ".c.md"] {
            try Data().write(to: folder.appendingPathComponent(name))
        }
        let shell = RunLine.Shell(folder: folder.path)
        func line(_ typed: String, _ files: String...) -> String? {
            let tail = RunLine.Process(argv: ["tail", "-f"] + files, onTerminal: false)
            return RunLine.line(typed: typed, job: [tail, process("grep", "x", onTerminal: false)], shell: shell)
        }
        #expect(line("tail -f *.md | grep x", "a.md", "b.md") == "tail -f *.md | grep x")
        #expect(line("tail -f ./?.md | grep x", "./a.md", "./b.md") == "tail -f ./?.md | grep x")
        let quoted = folder.path.replacingOccurrences(of: " ", with: "\\ ")
            .replacingOccurrences(of: "[1]", with: "\\[1\\]")
        #expect(line("tail -f \(quoted)/[a].md | grep x", folder.path + "/a.md") != nil)
        // The files changed, or the pattern names other files than the job has.
        #expect(line("tail -f *.md | grep x", "a.md") == nil)
        #expect(line("tail -f *.txt | grep x", "*.txt") == nil)
        #expect(line("tail -f '*.md' | grep x", "a.md", "b.md") == nil)
    }

    nonisolated private static let forged: [(String, [String])] = [
        ("vim >&notes.md", ["vim", "notes.md"]),
        ("make >&2026-12-31", ["make"]),
        ("reboot", ["bash", "./scripts/reboot"]),
        ("x foo.pl", ["perl", "-I/lib/x", "foo.pl"]),
        ("diff a >& b", ["diff", "a", "b"]),
        ("rm -rf build", ["watch", "rm", "-rf", "build"]),
        ("rm web", ["docker", "rm", "web"]),
        ("reboot .", ["grep", "-r", "reboot", "."]),
        ("./deploy.sh", ["bash", "-n", "./deploy.sh"]),
        ("./npm ci", ["node", "/opt/homebrew/bin/npm", "ci"]),
        ("local/bin/node s.js", ["/usr/local/bin/node", "s.js"]),
        ("git log --grep !important", ["git", "log", "--grep", "!important"]),
        ("grep 'a\\\nb'", ["grep", "a\\\nb"]),
        ("cat [^a]", ["cat", "a"]),
        ("make '0'>&2", ["make"]),
        ("repeat 5 sleep 1", ["sleep", "1"]),
        ("noglob cat *.md", ["cat", "q.md"]),
    ]

    /// Lines that a program can forge, each for a job that does something else.
    @Test(arguments: forged)
    func aForgedLineIsNotTaken(typed: String, argv: [String]) {
        let job = [RunLine.Process(argv: argv, onTerminal: true)]
        #expect(RunLine.line(typed: typed, job: job, shell: .init(folder: "/tmp")) != typed)
    }

    @Test
    func aPipelineCountsInItsOrderOnly() {
        let job = [process("cat", "a", onTerminal: false), process("tee", "b", onTerminal: false)]
        #expect(RunLine.line(typed: "cat a | tee b", job: job) == "cat a | tee b")
        #expect(RunLine.line(typed: "tee b | cat a", job: job) == nil)
    }

    @Test(arguments: [
        ("grep \"error$\"", "error$"), ("grep x$", "x$"), ("grep 'a$|b'", "a$|b"), ("grep @{u}", "@{u}"),
        ("grep $HOME:/d", "/Users/x:/d"),
    ])
    func anOrdinaryWordStaysInAPipeline(typed: String, argument: String) {
        let job = [process("tail", "a.log", onTerminal: false), process("grep", argument, onTerminal: false)]
        let line = "tail a.log | " + typed
        #expect(RunLine.line(typed: line, job: job, shell: .init(home: "/Users/x")) == line)
    }

    @Test
    func aPythonOfAFrameworkIsTheTypedPython() {
        let python = "/opt/x/Python.app/Contents/MacOS/Python"
        #expect(RunLine.line(typed: "python3 a.py", job: [process(python, "a.py")]) == "python3 a.py")
        #expect(RunLine.quoted([python, "a.py"]) == nil)
        #expect(RunLine.line(typed: "python-config a.py", job: [process(python, "a.py")]) != "python-config a.py")
    }

    @Test
    func aMarkOnALetterKeepsTheLine() {
        let cafe = "cafe\u{301}.js"
        #expect(RunLine.line(typed: "PORT=1 node \(cafe)", job: [process("node", cafe)]) == nil)
        #expect(RunLine.line(typed: "node \(cafe)", job: [process("node", cafe)]) == "node \(cafe)")
        #expect(RunLine.line(typed: "node a;\u{301}", job: [process("node", "a")]) == nil)
    }

    /// Made-up values that a shell could have put in the place of a variable.
    nonisolated private static let secrets: [(String?, [String])] = [
        ("curl -H $TOKEN http://x.test", ["curl", "-H", "tok_Fake123", "http://x.test"]),
        ("curl -H \"Authorization: Bearer $TOKEN\" x", ["curl", "-H", "Authorization: Bearer tok_Fake123", "x"]),
        ("login $PASS", ["login", "swordfish"]),
        ("login `cat key`", ["login", "swordfish"]),
        ("login --password=$PASS", ["login", "--password=swordfish"]),
        (nil, ["curl", "-H", "tok_Fake123"]),
        (nil, ["mysql", "-pSwordfish"]),
        (nil, ["mysql", "-p", "swordfish"]),
        (nil, ["login", "--password=swordfish"]),
        (nil, ["login", "0123456789"]),
        ("api", ["curl", "-H", "Authorization: Bearer tok_Fake123"]),
        (nil, ["curl -H tok_Fake123", "", ""]),
        ("unlock -p $PIN", ["unlock", "-p", "48213"]),
        ("unlock --pin=$PIN", ["unlock", "--pin=48213"]),
        ("unlock -p$PIN", ["unlock", "-p42"]),
        ("bash", ["login", "swordfish"]),
        (nil, ["login", "swordfish"]),
        (nil, ["vault", "login", "swordfish"]),
        (nil, ["login", "--password", "correct.horse"]),
        (nil, ["git", "config", "user.password", "swordfish"]),
    ]

    @Test(arguments: secrets)
    func aValueOfAVariableIsNeverWritten(typed: String?, argv: [String]) {
        let job = [RunLine.Process(argv: argv, onTerminal: true)]
        #expect(RunLine.line(typed: typed, job: job, shell: .init(folder: "/tmp")) == nil)
    }

    @Test(arguments: [
        ["npm", "start"], ["npm", "run", "test:unit"], ["hx", "a.txt"], ["make", "-j8"], ["vite", "--port=3000"],
        ["tail", "-n", "100", "-f", "app.log"], ["cargo", "watch", "--no-gitignore"], ["npm run dev", "", ""],
        ["docker", "compose", "up"], ["python3", "server.py"],
        ["node", "/opt/bin/yarn.js", "dev"], ["ruby", "bin/rails", "server"],
    ])
    func aPlainCommandWithNoTypedLineIsWritten(argv: [String]) {
        #expect(RunLine.line(typed: nil, job: [RunLine.Process(argv: argv, onTerminal: true)]) != nil)
    }

    @Test
    func aWordOfTheTypedLineOrAFileThatIsThereIsWritten() throws {
        // An alias: the typed line has the words, and not the program.
        #expect(RunLine.line(typed: "k Pods_2", job: [process("kubectl", "Pods_2")]) == "kubectl Pods_2")
        #expect(RunLine.line(typed: "v $HOME/x", job: [process("vim", "swordfish")]) == nil)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("RunLineTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data().write(to: folder.appendingPathComponent("Notes_2.md"))
        let job = [process("glow", "Notes_2.md")]
        #expect(RunLine.line(typed: nil, job: job, shell: .init(folder: folder.path)) == "glow Notes_2.md")
        #expect(RunLine.line(typed: nil, job: job) == nil)
    }
}
