import SwiftUI

/// The status badge of a pane. The tab icon and the pane pill both draw it.
///
/// The rule (`badge(program:running:attention:)`). The first match wins:
/// 1. The program is `blocked`. Its kind selects the symbol.
/// 2. A run goes on (the session's status), or the program is `working`.
///    The badge is the spinner.
/// 3. A result is unseen: a `done` or `error` record that the user did not
///    see (`PaneProgramStatus.unseenResult`), or a run that ended with the
///    session's `unseen` flag. The badge is `failed` when an unseen record is
///    an `error` or the unseen run failed, else `done`.
///
/// The session keeps a `done` or `error` record until the program clears
/// it, and it records the `unseen` flag of each record. `seen` clears the
/// flags of the records and of the runs together. A record that the user
/// saw therefore gives no badge, and it never marks a later run. The flag
/// is in the session, so a badge stays after a quit of the app.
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
