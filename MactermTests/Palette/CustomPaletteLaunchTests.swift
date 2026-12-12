import Foundation
@testable import Macterm
import Testing

/// How a palette `run:` starts before the pane's shell (`CustomPaletteLaunch`):
/// the arguments the surface puts in front of the resolved command, and the
/// runner reading them back.
struct CustomPaletteLaunchTests {
    @Test
    func every_shell_is_started_interactive_and_login_unless_it_spells_that_its_own_way() {
        for shell in [
            "/bin/zsh",
            "/bin/bash",
            "/opt/homebrew/bin/fish",
            "/opt/homebrew/bin/nu",
            "/usr/local/bin/xonsh",
            "/bin/ksh",
            "/bin/dash",
        ] {
            #expect(CustomPaletteLaunch.flags(forShell: shell) == ["-i", "-l", "-c"], "\(shell)")
        }
        #expect(CustomPaletteLaunch.flags(forShell: "/bin/tcsh") == ["-c"])
        #expect(CustomPaletteLaunch.flags(forShell: "/bin/csh") == ["-c"])
        #expect(CustomPaletteLaunch.flags(forShell: "/opt/homebrew/bin/elvish") == ["-c"])
        #expect(CustomPaletteLaunch.flags(forShell: "/usr/local/bin/pwsh") == ["-Login", "-Interactive", "-Command"])
    }

    /// A check's or a listing's shell: zsh and bash as an action
    /// (interactive login, with marked output); every other shell as a
    /// login shell with no interactive flag, and plain `-c` for the shells
    /// that refuse `-l` beside it.
    @Test
    func a_listing_starts_zsh_and_bash_as_an_action_and_other_shells_as_login_shells() {
        #expect(CustomPaletteLaunch.commandFlags(forShell: "/bin/zsh") == ["-i", "-l", "-c"])
        #expect(CustomPaletteLaunch.commandFlags(forShell: "/opt/homebrew/bin/bash") == ["-i", "-l", "-c"])
        #expect(CustomPaletteLaunch.commandFlags(forShell: "/opt/homebrew/bin/nu") == ["-l", "-c"])
        #expect(CustomPaletteLaunch.commandFlags(forShell: "/opt/homebrew/bin/fish") == ["-l", "-c"])
        #expect(CustomPaletteLaunch.commandFlags(forShell: "/bin/sh") == ["-l", "-c"])
        #expect(CustomPaletteLaunch.commandFlags(forShell: "/bin/tcsh") == ["-c"])
        #expect(CustomPaletteLaunch.commandFlags(forShell: "/opt/homebrew/bin/elvish") == ["-c"])
        #expect(CustomPaletteLaunch.commandFlags(forShell: "/usr/local/bin/pwsh") == ["-Login", "-Command"])
        #expect(CustomPaletteLaunch.marksOutput(forShell: "/bin/zsh"))
        #expect(!CustomPaletteLaunch.marksOutput(forShell: "/opt/homebrew/bin/nu"))
    }

    /// Only the text between the markers is the command's, and a run that
    /// did not pass through both markers fails closed.
    @Test
    func only_the_text_between_the_markers_is_the_commands() {
        let result = { (stdout: String, stderr: String, status: Int32) in
            CustomPaletteOutputMarker.result(stdout: stdout, stderr: stderr, status: status, marker: "M")
        }
        #expect(result("hello\nM\nrow 1\nrow 2\n\nM\nbye\n", "warn\nM\nerr\nM\n", 0)
            == CustomPaletteCommandResult(stdout: "row 1\nrow 2\n", stderr: "err", status: 0))
        #expect(
            result("M\nno newline\nM\n", "M\n\nM\n", 3)
                == CustomPaletteCommandResult(stdout: "no newline", stderr: "", status: 3),
            "the status is the command's"
        )
        #expect(result("M\n\nM\n", "", 0).stdout.isEmpty)
        // Ended before the last marker: its text stays, and a 0 is no pass.
        #expect(result("M\nrow 1", "M\n", 143) == CustomPaletteCommandResult(stdout: "row 1", stderr: "", status: 143))
        #expect(result("M\nrow 1\n", "M\n", 0).status == 1)
        // An rc that ran `exec` or `exit`: the command never ran.
        #expect(result("replaced\n", "rc: error\n", 0) == CustomPaletteCommandResult(stdout: "", stderr: "rc: error\n", status: 1))
        #expect(result("", "", 2).status == 2)
    }

    @Test
    func the_runner_reads_back_the_shell_it_was_given_and_the_argv_ghostty_appended() throws {
        let wrapper = CustomPaletteLaunch.wrapperArgv(cli: "/App/bin/macterm", shell: "/opt/homebrew/bin/nu")
        #expect(wrapper == ["/App/bin/macterm", "_internal", "palette-exec", "/opt/homebrew/bin/nu", "-i", "-l", "-c", "--"])

        // What the runner's own arguments are once ghostty has appended the
        // resolved launch: everything after `_internal palette-exec`.
        let resolved = ["/usr/bin/login", "-flp", "me", "/bin/bash", "--noprofile", "--norc", "-c", "exec -l /opt/homebrew/bin/nu"]
        let launch = try #require(CustomPaletteLaunch.parse(Array(wrapper.dropFirst(3)) + resolved))
        #expect(launch.shell == ["/opt/homebrew/bin/nu", "-i", "-l", "-c"])
        #expect(launch.exec == resolved, "the resolved launch is exec'd untouched, its own -- included")

        let withSeparatorInside = ["/bin/zsh", "-i", "-l", "-c", "--", "/bin/sh", "-c", "echo", "--", "x"]
        #expect(CustomPaletteLaunch.parse(withSeparatorInside)?.exec == ["/bin/sh", "-c", "echo", "--", "x"])

        #expect(CustomPaletteLaunch.parse(["/bin/zsh", "-c"]) == nil, "no separator")
        #expect(CustomPaletteLaunch.parse(["--", "/bin/zsh"]) == nil, "no shell")
        #expect(CustomPaletteLaunch.parse(["/bin/zsh", "--"]) == nil, "nothing to exec")
    }

    /// The Zig runner (`server/src/cli/palette_exec.zig`) embeds the
    /// trampoline from `fixtures/palette-trampoline.txt`, so the two runners
    /// run the same line.
    @Test
    func the_zig_runner_has_the_same_trampoline() throws {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Palette
            .deletingLastPathComponent() // MactermTests
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("server/src/cli/fixtures/palette-trampoline.txt")
        #expect(try String(contentsOf: fixture, encoding: .utf8) == CustomPaletteScript.trampoline)
    }
}
