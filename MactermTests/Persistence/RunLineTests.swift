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
        #expect(RunLine.line(typed: nil, job: [process("sh", "loop.sh", "two words")]) == "sh loop.sh 'two words'")
        #expect(RunLine.line(typed: nil, job: [process("/bin/bash", "./graze.sh")]) == "/bin/bash ./graze.sh")
        #expect(RunLine.quoted(["echo", "it's", "a b"]) == "echo \"it's\" 'a b'")
        #expect(RunLine.quoted(["echo", "it's $HOME"]) == nil)
        #expect(RunLine.quoted(["echo", "two\nlines"]) == nil)
        #expect(RunLine.quoted(["echo", ""]) == "echo ''")
    }

    @Test
    func aTitleThatAProgramSetsIsItsLine() {
        #expect(RunLine.quoted(["npm run dev", "", ""]) == "npm run dev")
        #expect(RunLine.quoted(["nginx: master process"]) == nil)
        #expect(RunLine.line(typed: "npm run dev", job: [process("npm run dev")]) == "npm run dev")
    }

    @Test
    func aCdBeforeTheCommandGoes() {
        #expect(RunLine.line(typed: "cd web && npm test", job: [process("npm", "test")]) == "npm test")
    }

    @Test
    func aLineThatRunsMoreThanTheJobIsNotWritten() {
        let job = [process("sleep", "1")]
        #expect(RunLine.line(typed: "sleep 1 && make", job: job) == nil)
        #expect(RunLine.line(typed: "for i in 1 2; do sleep 1; done", job: job) == nil)
        #expect(RunLine.line(typed: "(sleep 1)", job: job) == nil)
        #expect(RunLine.line(typed: "sleep 1 'open", job: job) == nil)
    }

    @Test
    func aVariableGivesTheExpandedArgument() {
        #expect(RunLine.line(typed: "tail -f $LOG", job: [process("tail", "-f", "a.log")]) == "tail -f a.log")
    }

    @Test
    func redirectsFollowTheProcess() {
        let redirected = [process("make", onTerminal: false)]
        #expect(RunLine.line(typed: "make > build.log 2>&1", job: redirected) == "make > build.log 2>&1")
        #expect(RunLine.line(typed: "make 2>build.log", job: [process("make")]) == "make 2>build.log")
    }

    /// Output in a pane can write the marks. A line that adds to what runs is
    /// not taken.
    @Test
    func aLineThatTheJobDoesNotShowIsNotTaken() {
        let job = [process("tail", "-f", "a.log")]
        #expect(RunLine.line(typed: "tail -f a.log > notes.md", job: job) == "tail -f a.log")
        #expect(RunLine.line(typed: "curl example.test", job: job) == "tail -f a.log")
        #expect(RunLine.line(typed: "tail -f a.log | sh", job: job) == nil)
    }

    @Test
    func wrappersAndAssignmentsStayInTheLine() {
        #expect(RunLine.line(typed: "PORT=3000 nice node s.js", job: [process("node", "s.js")]) == "PORT=3000 nice node s.js")
    }
}
