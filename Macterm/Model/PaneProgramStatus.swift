import Foundation

/// The program status that represents a pane (`Pane.programStatus`).
///
/// A program can send many OSC 7501 records: a build and its steps, an
/// agent and its tools. The pane shows one. The rank is `blocked`, then
/// `working`, then `error`, then `done`. Of two records with the same
/// state, the record that is later in the session's list wins. An `idle`
/// record and an unknown state give no status.
///
/// An OSC 9;4 progress report is a `working` status with its percent. A
/// `working` or `blocked` record wins over it: a record has a message.
struct PaneProgramStatus: Equatable {
    var state: MactermProtocol.ProgramState
    /// With `blocked`: what the program needs. nil when the program gave no
    /// kind, or a kind that this build does not know.
    var kind: MactermProtocol.ProgramNeed?
    /// One line that tells what the program does or waits for.
    var message: String?
    /// With `working` or `blocked`: from 0 to 100.
    var progress: UInt8?
    /// The result that the user did not see, from every record: `error` when
    /// an `unseen` record is an `error`, else `done` when one is `done`. nil
    /// when no record is `unseen`.
    var unseenResult: MactermProtocol.ProgramState?

    /// The status that represents the pane. nil when no record has a rank
    /// and there is no progress report.
    init?(records: [MactermProtocol.ProgramRecord], progress: MactermProtocol.Progress? = nil) {
        var best: MactermProtocol.ProgramRecord?
        var bestRank = 0
        var unseenResult: MactermProtocol.ProgramState?
        for record in records {
            if record.unseen, record.state == .error {
                unseenResult = .error
            } else if record.unseen, record.state == .done, unseenResult == nil {
                unseenResult = .done
            }
            guard let rank = Self.rank(record.state), rank >= bestRank else { continue }
            best = record
            bestRank = rank
        }
        if bestRank < Self.workingRank, let progress, progress.state != .remove, progress.state != .unknown {
            self.init(
                state: .working,
                progress: progress.state == .indeterminate ? nil : progress.percent,
                unseenResult: unseenResult
            )
            return
        }
        guard let best else { return nil }
        self.init(
            state: best.state,
            kind: best.kind == .unknown ? nil : best.kind,
            message: best.msg,
            progress: best.progress,
            unseenResult: unseenResult
        )
    }

    init(
        state: MactermProtocol.ProgramState,
        kind: MactermProtocol.ProgramNeed? = nil,
        message: String? = nil,
        progress: UInt8? = nil,
        unseenResult: MactermProtocol.ProgramState? = nil
    ) {
        self.state = state
        self.kind = kind
        self.message = message
        self.progress = progress
        self.unseenResult = unseenResult
    }

    private static let workingRank = 3

    /// A higher rank wins. nil: the state gives no status.
    private static func rank(_ state: MactermProtocol.ProgramState) -> Int? {
        switch state {
        case .blocked: 4
        case .working: 3
        case .error: 2
        case .done: 1
        case .idle,
             .unknown: nil
        }
    }
}
