import Foundation

/// How a palette's commands run — the way mise runs a task: POSIX `sh` with
/// errexit (`sh -o errexit -c`, mise's `unix_default_inline_shell_args`)
/// unless the command, leading whitespace aside, starts with `#!`, which runs
/// it as a script with that interpreter — `#!/usr/bin/env nu`, `python3`,
/// `node`. So a palette means the same thing whoever's login shell runs it,
/// and can be shared.
///
/// Every command is still started by the login shell, because its rc files
/// are the only place its PATH lives — `sh -l` reads `~/.profile`, which a
/// zsh or nu user's Homebrew PATH isn't in, and a `#!/usr/bin/env`
/// interpreter is found on that PATH too. (mise needs no such step: it runs
/// from the user's shell and inherits its environment; Macterm is launched by
/// launchd.) The login shell is handed one fixed line, `trampoline`, with the
/// command in an environment variable, so nothing in the command is ever
/// quoted into any shell's grammar. The line parses identically in nu, fish,
/// zsh and bash: its only syntax is a single-quoted string with no `'` or `\`
/// in it (`TextFileEditor`'s rule). Inside it `sh` reads the variable, unsets
/// it so the command's own children don't inherit it, and either execs
/// `sh -o errexit -c --` on the command (`--`, or a command starting with `-`
/// is read as `sh`'s options) or writes it to a private temp file — with a
/// final newline, without which macOS won't honor a one-line `#!` — runs it,
/// and removes it. `trap : INT` keeps the trampoline alive through a ⌃C to
/// the script so the file is still removed, while the script itself gets the
/// signal as usual; a SIGTERM to the whole group (a listing's timeout)
/// removes it on the way out.
enum CustomPaletteScript {
    static let commandVariable = "MACTERM_PALETTE_COMMAND"

    /// The Zig runner embeds the same line (`server/src/cli/fixtures/palette-trampoline.txt`).
    static let trampoline = #"/bin/sh -c 'c=$MACTERM_PALETTE_COMMAND; unset MACTERM_PALETTE_COMMAND; "#
        + ##"case $c in "#!"*) f=$(mktemp -t macterm-palette) || exit 1; gone() { rm -f -- "$f"; }; "##
        + #"trap "gone; exit 143" TERM HUP; printf %s "$c" >"$f"; echo >>"$f"; chmod 700 "$f"; "#
        + #"trap : INT; "$f"; s=$?; gone; exit $s;; *) exec /bin/sh -o errexit -c -- "$c";; esac'"#

    /// The line the login shell runs for `command`, and what it needs added
    /// to the environment.
    static func invocation(of command: String) -> (line: String, environment: [String: String]) {
        (trampoline, [commandVariable: script(command)])
    }

    /// The command as it runs: leading whitespace dropped, as mise does, so
    /// an indented `#!` still names the interpreter.
    static func script(_ command: String) -> String {
        String(command.drop { $0.isWhitespace })
    }
}

/// The runner of a wrapped `PaneStartCommand` (a palette's `run:` action).
/// `PaneStartCommand.launch` puts the command
/// in the new pane's environment (`CustomPaletteScript.commandVariable`) and
/// `wrapperArgv` in front of the command libghostty resolved, after zmx's own
/// wrapper, so the session runs:
///
///     zmx attach <session> macterm _internal palette-exec <shell> <flags…> -- <resolved argv>
///
/// The resolved argv is ghostty's whole launch — `login(1)`, the shell, and
/// the shell-integration setup it already applied in the environment — and
/// `macterm _internal palette-exec` runs the command through
/// `<shell> <flags…> <trampoline>`, takes the terminal back, and execs that
/// argv untouched: integration, cwd and the login shell are exactly what
/// they would have been.
///
/// The shell is the user's own, started **interactive** as well as login, so
/// the command sees every variable a typed one would — `zsh -l -c` reads
/// `.zprofile` but not `.zshrc`, where many users export PATH. An interactive
/// shell turns on job control and moves the terminal to its own process
/// group, and zsh and bash leave it there when they exit; the exec'd login
/// shell would then start in the background and stop. Taking the terminal
/// back (`tcsetpgrp`) is why the runner is a program, not a script.
enum CustomPaletteLaunch {
    /// Ends the runner's own arguments; the resolved argv follows.
    static let separator = "--"

    /// What starts `shell` running one command with the user's whole
    /// environment. Interactive login (`-i -l -c`) is understood by zsh,
    /// bash, fish, nu, xonsh, ksh and dash; the rest spell it their own way.
    static func flags(forShell shell: String) -> [String] {
        switch (shell as NSString).lastPathComponent {
        // csh reads `.cshrc`/`.tcshrc` for every shell, and takes `-l` only
        // as its sole argument.
        case "csh",
             "tcsh": ["-c"]
        // elvish takes no login or interactive flag.
        case "elvish": ["-c"]
        case "pwsh",
             "powershell": ["-Login", "-Interactive", "-Command"]
        default: ["-i", "-l", "-c"]
        }
    }

    /// What starts `shell` running a check, a `requires:` probe or a
    /// listing (`CustomPaletteRunner`). zsh and bash get the flags of an
    /// action (`flags(forShell:)`), so a program that only `.zshrc` or
    /// `.bashrc` puts on the PATH is found by a check as by an action (Ethan,
    /// issue 0937). The runner then keeps the text that their rc files print
    /// out of the result (`CustomPaletteOutputMarker`). Every other shell
    /// runs as a login shell that is not interactive, as before: an
    /// interactive rc of a shell that the marker line does not parse in would
    /// print into the rows. csh, tcsh and elvish reject `-l` beside `-c`, so
    /// they run it plain.
    static func commandFlags(forShell shell: String) -> [String] {
        if marksOutput(forShell: shell) { return flags(forShell: shell) }
        return flags(forShell: shell).filter { $0 != "-i" && $0 != "-Interactive" }
    }

    /// The shells whose checks and listings run interactive, with their
    /// output between markers: zsh and bash, which read the marker line
    /// (`CustomPaletteOutputMarker.line(around:)`) the same way.
    static func marksOutput(forShell shell: String) -> Bool {
        ["zsh", "bash"].contains((shell as NSString).lastPathComponent)
    }

    /// The arguments put in front of the resolved command: the bundled CLI's
    /// runner, the shell to run the command through, and its flags.
    static func wrapperArgv(cli: String, shell: String) -> [String] {
        [cli, "_internal", "palette-exec", shell] + flags(forShell: shell) + [separator]
    }

    /// The runner's arguments read back: the shell and its flags, then the
    /// argv to exec. nil when they aren't in that shape.
    static func parse(_ arguments: [String]) -> (shell: [String], exec: [String])? {
        guard let split = arguments.firstIndex(of: separator), split > 0 else { return nil }
        let exec = Array(arguments[(split + 1)...])
        guard !exec.isEmpty else { return nil }
        return (Array(arguments[..<split]), exec)
    }
}

/// Keeps what the rc files of an interactive shell print out of a check's or
/// a listing's result. The shell runs `line(around:)`: a marker line on
/// stdout and on stderr, the command, then the marker again on each, and
/// the command's own status as the shell's. Only the text between the
/// markers is the command's (`cut(_:marker:)`). The marker is new for each
/// run, and it is in no file, so no rc text and no command output can print
/// it by chance. The command does not get it: the line unsets it first.
/// Text that an rc prints before the command (a greeting, `no job control`)
/// and after it (`.zlogout`, `.bash_logout`) is outside the markers.
enum CustomPaletteOutputMarker {
    static let variable = "MACTERM_PALETTE_MARKER"

    /// `line` with the markers around it, for zsh and bash. Each word that
    /// is not the command is a builtin, so an alias of the rc does not
    /// change it.
    static func line(around line: String) -> String {
        #"__macterm_m=$MACTERM_PALETTE_MARKER; builtin unset MACTERM_PALETTE_MARKER; "#
            + #"builtin printf '%s\n' "$__macterm_m"; builtin printf '%s\n' "$__macterm_m" >&2; "#
            + line
            + #"; __macterm_s=$?; builtin printf '\n%s\n' "$__macterm_m"; "#
            + #"builtin printf '\n%s\n' "$__macterm_m" >&2; builtin exit $__macterm_s"#
    }

    /// The text between the markers. With no first marker, the command did
    /// not run: `whole` (the shell's own error, for stderr) or nothing (for
    /// stdout). With no last marker (the command was ended), all after the
    /// first marker.
    static func cut(_ text: String, marker: String, whole: Bool) -> String {
        let start = marker + "\n"
        guard let first = text.range(of: start) else { return whole ? text : "" }
        let rest = text[first.upperBound...]
        if let last = rest.range(of: "\n" + marker + "\n", options: .backwards) {
            return String(rest[..<last.lowerBound])
        }
        return String(rest)
    }
}
