import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "V1Client")

/// The v1 sessions that this launch keeps running (research 0983). A pane
/// whose session is in the set attaches to the v1 daemon
/// (`PaneLink.Transport.v1`), and Macterm makes no v2 session for it. The
/// state is the app's only: the model and the server do not know of it.
/// A kept pane shows the Outdated pill, so views follow the set.
/// Migration code: it goes with `V1Sessions`.
@MainActor @Observable
final class KeptV1Sessions {
    static let shared = KeptV1Sessions()

    private(set) var names: Set<String> = []

    /// Call it before a pane of `names` gets its first surface: a link picks
    /// its transport when it is made.
    func keep(_ names: Set<String>) {
        self.names.formUnion(names)
    }

    /// The v1 session ended, or it was not there.
    func remove(_ name: String) {
        names.remove(name)
    }
}

/// The session client of v1.33.2 (zmx 0.8.1), which the app carries at
/// `Contents/Resources/v1/macterm-v1`. Only this client can talk to a v1
/// daemon. Migration code: it goes with `V1Sessions`.
struct V1Client {
    /// What `list` says about one session.
    enum Presence: Equatable {
        /// The daemon answers. `shellPID` is the pane's shell, or the
        /// `login` that started it.
        case live(shellPID: pid_t)
        case gone
        /// `list` failed, so the session can be there or not.
        case unknown
    }

    static let listTimeout: Duration = .seconds(5)

    var executable: String
    /// The folder of the v1 sockets (`ZMX_DIR`).
    var directory: String

    /// nil when the app does not carry the client.
    static var bundled: V1Client? {
        guard let url = Bundle.main.url(forResource: "macterm-v1", withExtension: nil, subdirectory: "v1") else { return nil }
        return V1Client(executable: url.path, directory: ZmxSocketBudget.v1SocketDir())
    }

    /// The environment of each run. A `ZMX_SESSION` of the pane that started
    /// the app would make `attach` act on that session.
    var environment: [String: String] {
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("ZMX_") }
        environment["ZMX_DIR"] = directory
        return environment
    }

    /// `attach` makes a session when the name has none, so ask `presence`
    /// first. The command runs only in a session that `attach` makes. With
    /// `false`, a session that ended after the `list` does not become a new
    /// v1 shell.
    func attachArguments(_ name: String) -> [String] {
        [executable, "attach", name, "/usr/bin/false"]
    }

    func presence(of name: String) async -> Presence {
        let outcome = await ProcessRunner.run(executable, ["list"], environment: environment, timeout: Self.listTimeout)
        guard let outcome, outcome.status == 0 else {
            logger.error("v1 list failed: \(outcome?.stderr ?? "it did not start", privacy: .public)")
            return .unknown
        }
        return Self.presence(of: name, inList: outcome.stdout)
    }

    /// A line of `list` is tab-separated `key=value` fields: `name=`, `pid=`
    /// and more. A session whose daemon did not answer has no `pid=`.
    static func presence(of name: String, inList output: String) -> Presence {
        for line in output.split(separator: "\n") {
            let fields = line.split(separator: "\t")
            // The first field has an indent, or an arrow for the session
            // that `ZMX_SESSION` names.
            guard let first = fields.first, let key = first.range(of: "name="), first[key.upperBound...] == name else { continue }
            guard let field = fields.first(where: { $0.hasPrefix("pid=") }), let pid = pid_t(field.dropFirst(4)), pid > 1 else {
                return .unknown
            }
            return .live(shellPID: pid)
        }
        return .gone
    }
}

/// Which foreground reports of a v1 pane's shell go to the pane. The link
/// reads the shell's foreground on a timer (`PaneLink`), because a v1 daemon
/// sends no report. A prompt hook (`starship prompt`) is in front for some
/// milliseconds, so a program counts after two reads in a row. The first
/// read and a shell count at once.
struct V1ForegroundFilter {
    private var sent: SessionForeground?
    private var candidate: SessionForeground?

    /// The report for the pane, or nil when there is nothing new.
    mutating func accept(_ report: SessionForeground?) -> SessionForeground? {
        guard let report, report != sent else {
            candidate = nil
            return nil
        }
        guard sent == nil || report.isShell == true || report == candidate else {
            candidate = report
            return nil
        }
        candidate = nil
        sent = report
        return report
    }
}

/// The input route of one surface of a v1 pane. Until the link knows that
/// the v1 session lives, the input goes to the v2 channel, which holds it
/// until it starts. A v1 session does not get that input: it can be the
/// `initial_input` of a start command, and a program already runs there.
final class V1ViewRoute: PaneInputRoute, @unchecked Sendable {
    private enum Target {
        case session
        /// The attach client, or nil while none runs: the input is dropped.
        case client(PlainShell?)
    }

    /// The bytes that v1's client takes as a claim of the lead. It does not
    /// send them to the program.
    static let claimSequence = Data("\u{1B}_zmx;claim\u{1B}\\".utf8)

    private let session: PaneSession
    private let target = OSAllocatedUnfairLock(initialState: Target.session)

    init(session: PaneSession) {
        self.session = session
    }

    private var route: (any PaneInputRoute)? {
        switch target.withLock({ $0 }) {
        case .session: session
        case let .client(shell): shell
        }
    }

    /// The attach client of the surface. The route never goes back to the
    /// v2 channel.
    func setClient(_ shell: PlainShell?) {
        target.withLock { $0 = .client(shell) }
    }

    /// Detaches: the v1 session keeps running.
    func stop() {
        guard case let .client(shell) = target.withLock({ $0 }) else { return }
        setClient(nil)
        shell?.terminate()
    }

    func sendInput(_ data: Data) {
        route?.sendInput(data)
    }

    /// The session has the size of the client that leads, and the claim
    /// makes the daemon ask the client for its size.
    func claim(grid: PaneGrid?) {
        let route = route
        route?.claim(grid: grid)
        if route is PlainShell { route?.sendInput(Self.claimSequence) }
    }

    func sendSize(_ grid: PaneGrid?) {
        route?.sendSize(grid)
    }

    func seen() {
        route?.seen()
    }

    func setVisible(_ visible: Bool) {
        route?.setVisible(visible)
    }
}
