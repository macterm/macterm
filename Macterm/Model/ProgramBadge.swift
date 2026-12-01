import SwiftUI

/// The status badge of a pane. The tab icon and the pane pill both draw it.
///
/// The rule (`badge(program:running:attention:)`). The first match wins:
/// 1. The program is `blocked`. Its kind selects the symbol.
/// 2. A run goes on (the session's status), or the program is `working`.
///    The badge is the spinner.
/// 3. The session's `unseen` flag is set: a run ended and the user did not
///    see it. The badge is `failed` when the run failed, else `done`.
///
/// A `done` or `error` record gives no badge. The session keeps these
/// records until the program clears them, and it does not record when the
/// user saw them. A stale `error` record would then mark a later good
/// command as failed.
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
        guard attention.unseen else { return nil }
        return attention.failed ? .failed : .done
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
