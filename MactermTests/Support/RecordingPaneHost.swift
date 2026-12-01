import Foundation
@testable import Macterm
import Testing

/// A host for a `PaneSession` that records what it is given.
final class RecordingPaneHost: PaneSessionHost, @unchecked Sendable {
    struct State {
        var screen = ""
        var exit: (code: UInt8?, signal: UInt8?)?
        var linkLost = 0
        /// The session stopped: its endpoint had no connection to give.
        var gone = 0
        var undelivered = Data()
        var resets = 0
        var foreground: MactermProtocol.Foreground?
        /// The shell's pid of the last `state` message.
        var shellPid: Int64?
        /// Each `lead` message, in order. A nil is an end of the channel.
        var leads: [Bool?] = []
        /// Each set of attention flags, in order.
        var attention: [MactermProtocol.Attention] = []
        /// Each set of program status records, in order.
        var programStatus: [[MactermProtocol.ProgramRecord]] = []
        var progress: [MactermProtocol.Progress?] = []
        /// The bytes of each snapshot that was drawn, in order.
        var snapshots: [String] = []
    }

    private let lock = NSLock()
    private var state = State()
    private var grid: PaneGrid
    private var inSnapshot = false
    /// The grid of every read after the first: a pane that moves from the
    /// incubator into its tile after the attach.
    private var laterGrid: PaneGrid?

    init(grid: PaneGrid = PaneGrid(cols: 80, rows: 24), afterFirstRead laterGrid: PaneGrid? = nil) {
        self.grid = grid
        self.laterGrid = laterGrid
    }

    func setGrid(_ new: PaneGrid) {
        lock.lock()
        grid = new
        lock.unlock()
    }

    func snapshot() -> State {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    /// Polls until `condition` holds, or fails after 20 s.
    @MainActor
    func waitFor(_ condition: (State) -> Bool) async throws {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if condition(snapshot()) { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("timed out: \(snapshot().screen.debugDescription)")
    }

    func paneFeed(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        if data == PaneSession.resetScreen {
            state.resets += 1
            state.screen = ""
        } else {
            let text = String(decoding: data, as: UTF8.self)
            state.screen += text
            if inSnapshot { state.snapshots[state.snapshots.count - 1] += text }
        }
    }

    func paneGrid() -> PaneGrid {
        lock.lock()
        defer { lock.unlock() }
        let now = grid
        if let laterGrid {
            grid = laterGrid
            self.laterGrid = nil
        }
        return now
    }

    func paneSnapshot(started: Bool) {
        lock.lock()
        inSnapshot = started
        if started { state.snapshots.append("") }
        lock.unlock()
    }

    func paneTtyMode(_: MactermProtocol.TtyMode) {}
    func paneAttention(_ flags: MactermProtocol.Attention) {
        lock.lock()
        state.attention.append(flags)
        lock.unlock()
    }

    func paneProgramStatus(_ records: [MactermProtocol.ProgramRecord]) {
        lock.lock()
        state.programStatus.append(records)
        lock.unlock()
    }

    func paneProgress(_ progress: MactermProtocol.Progress?) {
        lock.lock()
        state.progress.append(progress)
        lock.unlock()
    }

    func paneLead(_ leader: Bool?) {
        lock.lock()
        state.leads.append(leader)
        lock.unlock()
    }

    func paneForeground(_ foreground: MactermProtocol.Foreground) {
        lock.lock()
        state.foreground = foreground
        lock.unlock()
    }

    func paneState(_ state: MactermProtocol.State) {
        lock.lock()
        self.state.shellPid = state.shellPid
        lock.unlock()
    }

    func paneExited(code: UInt8?, signal: UInt8?) {
        lock.lock()
        state.exit = (code, signal)
        lock.unlock()
    }

    func paneLinkLost() {
        lock.lock()
        state.linkLost += 1
        lock.unlock()
    }

    func paneInputUndelivered(_ data: Data) {
        lock.lock()
        state.undelivered.append(data)
        lock.unlock()
    }

    func paneGone() {
        lock.lock()
        state.gone += 1
        lock.unlock()
    }
}
