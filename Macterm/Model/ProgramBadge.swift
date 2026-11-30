import SwiftUI

/// The program status of a pane's session (OSC 7501): one record that
/// stands for the pane (`Pane.programStatus`).
///
/// The session sends every record of the pane at each change
/// (`MactermProtocol.ProgramStatus`). A program can report many records
/// (a build and its steps, an agent and its tools), and a pane shows one:
/// the record whose state needs the user most (`rank`). Of two records
/// with the same state, the one later in the session's list wins. An
/// `idle` record, and a state that this build does not know, stand for
/// nothing.
struct PaneProgramStatus: Equatable {
    var state: MactermProtocol.ProgramState
    /// With `blocked`: what the program needs. nil when it gave no kind, or
    /// a kind that this build does not know.
    var kind: MactermProtocol.ProgramNeed?
    /// One line that says what the program does or waits for.
    var message: String?
    /// With `working` or `blocked`: from 0 to 100.
    var progress: UInt8?

    /// The record that stands for the pane, or nil when no record does.
    init?(records: [MactermProtocol.ProgramRecord]) {
        var best: MactermProtocol.ProgramRecord?
        for record in records {
            guard let rank = Self.rank(record.state) else { continue }
            if let current = best, let currentRank = Self.rank(current.state), currentRank > rank { continue }
            best = record
        }
        guard let best else { return nil }
        self.init(
            state: best.state,
            kind: best.kind == .unknown ? nil : best.kind,
            message: best.msg,
            progress: best.progress
        )
    }

    init(
        state: MactermProtocol.ProgramState,
        kind: MactermProtocol.ProgramNeed? = nil,
        message: String? = nil,
        progress: UInt8? = nil
    ) {
        self.state = state
        self.kind = kind
        self.message = message
        self.progress = progress
    }

    /// Higher needs the user more. nil: the state stands for nothing.
    private static func rank(_ state: MactermProtocol.ProgramState) -> Int? {
        switch state {
        case .blocked: 4
        case .error: 3
        case .working: 2
        case .done: 1
        case .idle,
             .unknown: nil
        }
    }
}

/// The status badge of a pane: the one mapping from what the session says
/// to a symbol and a color. The tab icon and the pane pill both draw it.
///
/// The rule (`badge(program:running:attention:)`), first match wins:
/// 1. A `blocked` program record: the program waits for the user, also
///    while its run goes on.
/// 2. A run goes on (the session's status, `Pane.executionState`), or a
///    `working` record: the spinner.
/// 3. A result that the user did not see (the session's `unseen` flag):
///    `failed` when the run failed (`Attention.failed`) or the record says
///    `error`; else `done`.
/// 4. Nothing.
///
/// A `done` or `error` record stays in the session until the program
/// replaces or clears it, and the session keeps no seen state for records.
/// So a result shows only while the session's `unseen` flag is set: looking
/// at the pane clears the badge of a program as it clears the badge of a
/// plain command (`Pane.markSeen`), also across a quit of the app.
enum ProgramBadge: Equatable {
    /// The native spinner (`ProgressView().controlSize(.mini)`): no symbol.
    case working
    case done
    /// The program said `error`, or the run failed.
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
        if attention.failed || program?.state == .error {
            return .failed
        }
        return .done
    }

    /// The SF Symbol of the badge. nil for `working`, which is the native
    /// spinner.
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

    /// The color of the symbol. The spinner takes the color of its row.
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
