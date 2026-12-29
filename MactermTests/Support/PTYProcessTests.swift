import Darwin
import Foundation
import Testing

struct PTYProcessTests {
    /// Many programs start and end at one time, as parallel tests start
    /// them. Each program's pty gets all of its output and no other output,
    /// also when a new pty gets the number of an fd that closed (issue 1408).
    @Test
    func programs_that_start_at_one_time_each_get_their_own_output() async {
        for round in 0 ..< 4 {
            let lost = await withTaskGroup(of: String?.self) { group in
                for index in 0 ..< 16 {
                    group.addTask {
                        let marker = "M\(round)x\(index)."
                        let program: PTYProcess
                        do {
                            program = try PTYProcess(
                                ["/bin/sh", "-c", "echo \(marker); exec /bin/sleep 0.0\(index % 5 + 1)"],
                                environment: ["PATH": "/usr/bin:/bin"]
                            )
                        } catch {
                            return "\(marker) did not start: \(error)"
                        }
                        defer { program.terminate() }
                        guard await program.wait(for: marker) else { return "\(marker) got \(program.output.debugDescription)" }
                        let others = program.output.replacingOccurrences(of: marker, with: "")
                        return others.contains("M") ? "\(marker) got \(program.output.debugDescription)" : nil
                    }
                }
                return await group.reduce(into: [String]()) { if let text = $1 { $0.append(text) } }
            }
            #expect(lost.isEmpty, "\(lost)")
        }
    }

    /// The pty is the controlling terminal of the program, with no
    /// script(1): `ps` shows the program in the foreground group of its
    /// terminal. zsh is the program here because zsh does not get a
    /// controlling terminal from its own start, as sh does.
    @Test
    func the_pty_is_the_controlling_terminal_of_the_program() async throws {
        let program = try PTYProcess(
            ["/bin/zsh", "-f", "-c", "/bin/ps -o stat=,tty= -p $$; echo END."],
            environment: ["PATH": "/usr/bin:/bin"]
        )
        defer { program.terminate() }
        #expect(await program.wait(for: "END."), "\(program.output)")
        let fields = try #require(program.output.split(whereSeparator: \.isNewline).first).split(whereSeparator: \.isWhitespace)
        #expect(fields.count == 2 && fields[0].contains("+") && fields[1].hasPrefix("ttys"), "\(program.output)")
    }

    /// A program that exits with no such text ends the wait at once.
    @Test
    func the_wait_ends_when_the_program_exits_with_no_such_text() async throws {
        let program = try PTYProcess(["/bin/sh", "-c", "exit 3"], environment: ["PATH": "/usr/bin:/bin"])
        defer { program.terminate() }
        let clock = ContinuousClock()
        let started = clock.now
        #expect(await program.wait(for: "never") == false)
        #expect(started.duration(to: clock.now) < .seconds(10))
        #expect(await program.waitForExit() == 3)
    }
}
