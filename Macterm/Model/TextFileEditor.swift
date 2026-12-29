import Foundation

/// How a pane opens a text file in the user's terminal editor: one fixed line
/// typed into a fresh shell, with everything that varies passed in its
/// environment.
///
/// The editor is `$VISUAL`, else `$EDITOR`, else `vi` — the order git, `less`
/// and `crontab` use — with no setting of Macterm's own: the variable is where
/// a user already says which editor every tool should launch.
///
/// **Typed, not spawned**, because both inputs live in the user's shell and
/// nowhere else: `$VISUAL`/`$EDITOR` is set by its rc file (`config.nu`,
/// `.zshrc`), which Macterm can't read from outside — a process's environment
/// as the kernel reports it is the one it was exec'd with, before the rc file
/// ran — and an editor like `hx` is found on the PATH that same rc file builds.
///
/// **Fixed, not formatted**, because the line must parse identically in every
/// login shell — nu, fish, zsh, bash. Its only shell syntax is a single-quoted
/// string handed to `sh`, which none of them interprets, and it contains no
/// `'` or `\` (the two characters fish's single quotes do interpret). The file
/// and the line travel as environment variables, so a path holding quotes,
/// spaces or `$` needs no escaping in any shell's grammar. `exec` makes the
/// editor the pane's process: quitting it closes the
/// split or tab it opened in, and the leading space keeps the line out of the
/// history of shells that honor that (fish, zsh's `HIST_IGNORE_SPACE`, bash's
/// `ignorespace`).
///
/// An editor that isn't found says so and waits for Return rather than
/// closing the pane on its own error.
enum TextFileEditor {
    static let fileVariable = "MACTERM_EDITOR_FILE"
    static let lineVariable = "MACTERM_EDITOR_LINE"

    /// Tells the pane that the editor starts now, so that a later title is
    /// the editor's and not the shell's title of this line
    /// (`Pane.ownScript`): an empty title (OSC 2), then the end of a progress
    /// report (OSC 9;4;0), which starts and ends no run, then a title
    /// with the first word of the user's editor (`namePrefix`). The name is
    /// there because the session can read the editor in front half a second
    /// late. awk makes the ESC and the BEL, because the line can have no
    /// backslash. With no awk, the editor starts as usual and the pane takes
    /// the editor's name from the session's report.
    static let startSignal = #"n=${e%% *}; "#
        + #"awk -v "f=%c]2;%c%c]9;4;0%c%c]2;macterm-editor:%s%c" -v "n=${n##*/}" "BEGIN{printf f,27,7,27,7,27,n,7}" 2>/dev/null; "#

    /// The start of the signal's last title. A title with it is never a
    /// program's: it is a name until the first report of the editor.
    static let namePrefix = "macterm-editor:"

    /// Whether a command line that the session reported is the `sh` of the
    /// typed line, which waits to become the editor.
    static func isScript(commandLine: String) -> Bool {
        commandLine.contains("sh -c e=${VISUAL:-${EDITOR:-vi}}; ")
    }

    static let typedCommand = #" exec sh -c 'e=${VISUAL:-${EDITOR:-vi}}; "#
        + #"command -v ${e%% *} >/dev/null || { echo "macterm: editor not found: $e"; read -r _; exit 1; }; "#
        + startSignal
        + #"exec $e ${MACTERM_EDITOR_LINE:+"+$MACTERM_EDITOR_LINE"} "$MACTERM_EDITOR_FILE"'"#

    /// The same line for a file on a host. A remote session gets no
    /// environment from the app, so the path is an argument. It goes in the
    /// quotes that every login shell reads as they are, but for a `!` in csh. nil for a path that
    /// neither kind of quote can hold.
    static func typedCommand(hostPath path: String) -> String? {
        guard !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains), !path.contains("\\") else { return nil }
        let quoted: String
        if !path.contains("'") {
            quoted = "'\(path)'"
        } else if !path.contains(where: { "\"$`!".contains($0) }) {
            quoted = "\"\(path)\""
        } else {
            return nil
        }
        return #" exec sh -c 'e=${VISUAL:-${EDITOR:-vi}}; "#
            + #"command -v ${e%% *} >/dev/null || { echo "macterm: editor not found: $e"; read -r _; exit 1; }; "#
            + startSignal
            + #"exec $e "$1"' sh "# + quoted
    }

    /// The environment that points `typedCommand` at `path`. The line goes to
    /// the editor as `+LINE`, the one position syntax vi, vim, nvim, helix,
    /// kakoune, emacs, nano and micro all accept.
    static func environment(path: String, line: Int?) -> [String: String] {
        var env = [fileVariable: path]
        if let line, line > 0 { env[lineVariable] = String(line) }
        return env
    }
}
