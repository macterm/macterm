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

    /// Only the text between the markers is the command's.
    @Test
    func only_the_text_between_the_markers_is_the_commands() {
        let cut = { (text: String, whole: Bool) in CustomPaletteOutputMarker.cut(text, marker: "M", whole: whole) }
        #expect(cut("hello\nM\nrow 1\nrow 2\n\nM\nbye\n", false) == "row 1\nrow 2\n")
        #expect(cut("M\nno newline\nM\n", false) == "no newline", "the newline before the last marker is the line's")
        #expect(cut("M\n\nM\n", false).isEmpty)
        #expect(cut("M\nrow 1\nrow 2", false) == "row 1\nrow 2", "ended before the last marker")
        #expect(cut("rc: error\n", false).isEmpty, "the command did not run")
        #expect(cut("rc: error\n", true) == "rc: error\n", "the shell's own error stays")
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
