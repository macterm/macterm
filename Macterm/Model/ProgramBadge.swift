import SwiftUI

/// The status badge of a pane. The tab icon and the pane pill both draw it.
///
/// The rule (`badge(program:running:attention:)`). The first match wins:
/// 1. The program is `blocked`. Its kind selects the symbol.
/// 2. A run goes on (the session's status), or the program is `working`.
///    The badge is the spinner.
/// 3. A result is unseen: a record (`PaneProgramStatus.unseenResult`) or a
///    run that ended (the session's `unseen` flag). The badge is `failed`
///    when an unseen record is an `error` or the unseen run failed. Else it
///    is `done`.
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

    static func badge(
        program: PaneProgramStatus?,
        running: Bool,
        attention: MactermProtocol.Attention
    ) -> ProgramBadge? {
        if program?.state == .blocked {
            return .blocked(program?.kind)
        }
        if running || program?.state == .working {
            return .working
        }
        let record = program?.unseenResult
        guard record != nil || attention.unseen else { return nil }
        return record == .error || (attention.unseen && attention.failed) ? .failed : .done
    }

    /// The order of the tab's badge (`TerminalTab.programBadge`): the
    /// lowest wins.
    var urgency: Int {
        switch self {
        case .blocked: 0
        case .working: 1
        case .failed: 2
        case .done: 3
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

    /// The badge of the pane pill. It is the tab's badge, with one
    /// difference: a run with no program report (a plain command, from the
    /// session's status only) gives no pill. The tab keeps the spinner.
    static func pillBadge(
        program: PaneProgramStatus?,
        running: Bool,
        attention: MactermProtocol.Attention
    ) -> ProgramBadge? {
        let badge = badge(program: program, running: running, attention: attention)
        if badge == .working, program?.state != .working { return nil }
        return badge
    }

    /// The SF Symbol. nil for `working`, which is the spinner.
    var symbolName: String? {
        switch self {
        case .working: nil
        case .done: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .blocked(.permission): "hand.raised.circle.fill"
        case .blocked(.question): "questionmark.circle.fill"
        case .blocked(.auth): "lock.circle.fill"
        case .blocked(.unknown),
             .blocked(nil): "exclamationmark.circle.fill"
        }
    }

    /// The color of the symbol. nil for `working`: the spinner takes the
    /// color of its row.
    @MainActor
    var color: Color? {
        switch self {
        case .working: nil
        case .done: MactermTheme.doneDot
        case .failed: MactermTheme.failure
        case .blocked: MactermTheme.blocked
        }
    }
}
