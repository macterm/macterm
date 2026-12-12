import SwiftUI

/// The status badge of a pane. The tab icon and the pane pill both draw it.
///
/// The rule (`badge(program:commandRuns:attention:)`). The first match wins:
/// 1. The program is `blocked`. Its kind selects the symbol.
/// 2. The program asks for the spinner: it is `working` (an OSC 7501 record,
///    or an OSC 9;4 report, `PaneProgramStatus`). Or the shell says that a
///    command runs and no full-screen program is in front
///    (`commandRuns(_:)`). The badge is the spinner.
/// 3. A result is unseen: a record (`PaneProgramStatus.unseenResult`) or a
///    run that ended (the session's `unseen` flag). The badge is `failed`
///    when an unseen record is an `error` or the unseen run failed. Else it
///    is `done`.
/// 4. A program printed on the primary screen and nobody looked at the pane
///    since (the session's `output` flag, `Watch.countsOutput` in
///    `server/src/events.zig`): `output`, one mark, as the "new output" mark
///    of iTerm2 and kitty. It is not the spinner: a full-screen program on
///    the alternate screen and a cursor redraw do not set it.
///
/// The session keeps a `done` or `error` record until the program clears
/// it. It also keeps the `unseen` flag of each record. `seen` and a new run
/// clear that flag, so a stale record never marks a later run. The flag is
/// in the session, so a badge stays after a quit of the app.
enum ProgramBadge: Equatable {
    /// The native spinner (`ProgressView().controlSize(.mini)`).
    case working
    case done
    case failed
    /// The program waits for the user. nil: it gave no kind.
    case blocked(MactermProtocol.ProgramNeed?)
    /// A program printed while nobody looked at the pane.
    case output

    static func badge(
        program: PaneProgramStatus?,
        commandRuns: Bool,
        attention: MactermProtocol.Attention
    ) -> ProgramBadge? {
        if program?.state == .blocked {
            return .blocked(program?.kind)
        }
        if commandRuns || program?.state == .working {
            return .working
        }
        let record = program?.unseenResult
        guard record != nil || attention.unseen else { return attention.output ? .output : nil }
        return record == .error || (attention.unseen && attention.failed) ? .failed : .done
    }

    /// Whether the session's run draws the spinner: the shell's output mark
    /// (OSC 133;C) started it, and no full-screen program or agent is in
    /// front (`status.raw`: the alternate screen, or a pty in raw mode). A
    /// full-screen program (top, btop, hx, vim, less) or an agent draws all
    /// the time, so its output says nothing about work: it gets the spinner
    /// only when it asks. The runs that the session infers (`foreground`,
    /// `agent`) draw none. A run that a report started draws the spinner
    /// through the report (`PaneProgramStatus`).
    static func commandRuns(_ status: MactermProtocol.Status) -> Bool {
        status.state == .running && status.source == .mark && !status.raw
    }

    /// The order of the tab's badge (`TerminalTab.programBadge`): the
    /// lowest wins.
    var urgency: Int {
        switch self {
        case .blocked: 0
        case .working: 1
        case .failed: 2
        case .done: 3
        case .output: 4
        }
    }

    /// The tooltip of the badge.
    var help: String {
        switch self {
        case .working: String(localized: "Running")
        case .done: String(
                localized: "tab.status.done",
                defaultValue: "Done",
                comment: "Tooltip of a tab whose command finished. A state, not a button"
            )
        case .failed: String(localized: "Failed", comment: "Tooltip of a tab whose command failed")
        case .output: String(
                localized: "New output",
                comment: "Tooltip of a tab whose program printed while the user did not look at it"
            )
        case .blocked(.permission): String(
                localized: "Waits for permission",
                comment: "Tooltip of a tab whose program waits for the user to allow an action"
            )
        case .blocked(.question): String(
                localized: "Waits for an answer",
                comment: "Tooltip of a tab whose program asks the user a question"
            )
        case .blocked(.auth): String(
                localized: "Waits for sign-in",
                comment: "Tooltip of a tab whose program waits for the user to sign in"
            )
        case .blocked(.unknown),
             .blocked(nil): String(
                localized: "Waits for input",
                comment: "Tooltip of a tab whose program waits for the user and gives no reason"
            )
        }
    }

    /// The badge of the pane pill. It is the pane's share of the tab's
    /// badge (`TerminalTab.programBadge`), so a result or a new-output mark
    /// in a pane that is not focused shows in its pill and on the tab until
    /// the pane gets the focus. One exception: a command with no program
    /// report (from the session's status only) gives no pill. The tab keeps
    /// that spinner.
    static func pillBadge(
        program: PaneProgramStatus?,
        commandRuns: Bool,
        attention: MactermProtocol.Attention
    ) -> ProgramBadge? {
        let badge = badge(program: program, commandRuns: commandRuns, attention: attention)
        if badge == .working, program?.state != .working { return nil }
        return badge
    }

    /// The SF Symbol. nil for `working`, which is the spinner.
    var symbolName: String? {
        switch self {
        case .working: nil
        case .done: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .output: "ellipsis.circle.fill"
        case .blocked(.permission): "hand.raised.circle.fill"
        case .blocked(.question): "questionmark.circle.fill"
        case .blocked(.auth): "lock.circle.fill"
        case .blocked(.unknown),
             .blocked(nil): "exclamationmark.circle.fill"
        }
    }

    /// The color of the symbol. nil for `working`: the spinner takes the
    /// color of its row. A fixed system color, the same in every terminal
    /// theme (Ethan, ui-review 0433: a palette index is not green or red in
    /// every theme). New output has the system accent color.
    var color: Color? {
        switch self {
        case .working: nil
        case .done: .green
        case .failed: .red
        case .blocked: .orange
        case .output: .accentColor
        }
    }
}
