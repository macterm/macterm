import Foundation

/// The CPU, memory and network of a host, for the CPU, Memory and Network
/// cards of a remote project (issue 1370). The host's server gives raw
/// counters (`system.stats`), and this computes the load and the rates from
/// two replies, with the rules of this Mac's readers. One sampler for each
/// host reads all three (`SystemSamplers.host`).
///
/// It uses only a link that is up: it never opens a connection and never
/// asks for a login.
@MainActor
final class HostStatsReader: SystemReader {
    struct Values: Equatable {
        /// Nil for the first reply, which has no difference yet.
        var cpu: CPUReader.Load?
        var memory: MemoryReader.Use?
        var network: NetworkReader.Rate?
    }

    enum Reading: Equatable {
        case values(Values)
        /// No link to the host's server, or it gave no answer.
        case unreachable
        /// The host has no server (`HostLink.noServer`).
        case noServer
        /// The host's server has no `system.stats`.
        case tooOld
    }

    /// What one request to a host found.
    enum Answer {
        case stats(MactermProtocol.SystemStats.Result)
        case unreachable
        case noServer
        case tooOld
    }

    /// Nil while a connect to the host runs, which is no reading.
    typealias Source = @MainActor () async -> Answer?

    /// The longest wait for a reply. With the 2 s cadence it stays under a
    /// pause of the history, so a slow link does not start the chart again
    /// at each read.
    static let timeout: Duration = .milliseconds(2500)

    private let source: Source
    private var last: MactermProtocol.SystemStats.Result?

    init(source: @escaping Source) {
        self.source = source
    }

    convenience init(destination: String) {
        self.init { await HostStatsReader.answer(destination) }
    }

    func reset() {
        last = nil
    }

    static func isSample(_ value: Reading) -> Bool {
        value.values != nil
    }

    func read(at _: ContinuousClock.Instant) async -> Reading? {
        switch await source() {
        case nil: return nil
        case .unreachable: return .unreachable
        case .noServer: return .noServer
        case .tooOld: return .tooOld
        case let .stats(new):
            defer { last = new }
            return .values(Self.values(from: last, to: new))
        }
    }

    static func answer(_ destination: String, hosts: RemoteHosts = .shared) async -> Answer? {
        switch HostLink(destination, level: MactermProtocol.SystemStats.since, hosts: hosts) {
        case .connecting: return nil
        case .unreachable: return .unreachable
        case .noServer: return .noServer
        case .tooOld: return .tooOld
        case let .link(link):
            do {
                return try await .stats(link.connection.call(MactermProtocol.SystemStats.self, .init(), timeout: timeout))
            } catch {
                return .unreachable
            }
        }
    }

    /// The values of `new`. A load and a rate need `old` too, and a time
    /// between the two that the host's clock measured: not longer than
    /// `NetworkReader.wrapWindow`, so that no value spans a time that nobody
    /// measured.
    static func values(
        from old: MactermProtocol.SystemStats.Result?,
        to new: MactermProtocol.SystemStats.Result
    ) -> Values {
        var values = Values(memory: new.memory.map { MemoryReader.Use(total: $0.total, used: $0.used) })
        guard let old else { return values }
        let elapsed = Duration.milliseconds(new.timeMs - old.timeMs)
        guard elapsed > .zero, elapsed <= NetworkReader.wrapWindow else { return values }
        if let before = old.cpu, let after = new.cpu, before.cores == after.cores,
           after.busy >= before.busy, after.total > before.total
        {
            let usage = Double(after.busy - before.busy) / Double(after.total - before.total)
            values.cpu = CPUReader.Load(usage: min(usage, 1), cores: Int(after.cores))
        }
        if !new.interfaces.isEmpty {
            values.network = NetworkReader.rate(from: counters(old), to: counters(new), over: elapsed)
        }
        return values
    }

    private static func counters(_ stats: MactermProtocol.SystemStats.Result) -> NetworkReader.Read {
        Dictionary(
            stats.interfaces.map { interface in
                (interface.index, NetworkReader.Counters(
                    received: interface.received,
                    sent: interface.sent,
                    packetsIn: interface.packetsIn,
                    packetsOut: interface.packetsOut
                ))
            },
            uniquingKeysWith: { first, _ in first }
        )
    }
}

/// The link that a card of a host reads on. It is one that is up: a card
/// never opens a connection.
@MainActor
enum HostLink {
    case link(RemoteServers.Link)
    /// A connect runs, which is no reading.
    case connecting
    /// The host has no connection, which says nothing about its server.
    case unreachable
    /// The panes of the host are plain ssh shells, or will be: the user
    /// declined the server, also in an earlier run, or it cannot run there.
    case noServer
    /// The host's server is under the protocol level of the method.
    case tooOld

    init(_ destination: String, level: UInt32, hosts: RemoteHosts = .shared) {
        let host = hosts.hosts[destination]
        guard let link = host?.link else {
            if host?.state.isTrying == true {
                self = .connecting
            } else {
                self = host?.isPlain == true || hosts.declined.contains(destination) ? .noServer : .unreachable
            }
            return
        }
        self = link.connection.serverHello.level >= level ? .link(link) : .tooOld
    }
}

extension HostLink {
    /// The link of a host as a value that changes, for a card that must
    /// follow it (`SystemSampler`, `DiskCardContent.state`).
    enum Status: Hashable {
        /// A link to the host's server is up.
        case connected
        case connecting
        case unreachable
        case noServer
    }

    var status: Status {
        switch self {
        case .link,
             .tooOld: .connected
        case .connecting: .connecting
        case .unreachable: .unreachable
        case .noServer: .noServer
        }
    }

    static func status(of destination: String, hosts: RemoteHosts = .shared) -> Status {
        HostLink(destination, level: 0, hosts: hosts).status
    }
}

extension MemoryReader.Use {
    /// The use of a host, which has no parts.
    init(total: UInt64, used: UInt64) {
        self.init(total: total, app: used, wired: 0, compressed: 0, free: total > used ? total - used : 0)
    }
}

/// Why a card of a remote project has no value from the host (CPU, Memory,
/// Network, Disk and Ports): a short line, and the whole reason as its help
/// text (`CardReasonView`). The line has no host name, because a long name
/// was cut (UI review 1172).
enum HostUnavailable: Equatable {
    case noServer(host: String)
    case tooOld(host: String)
    case noConnection(host: String)

    var line: String {
        switch self {
        case .noServer: String(localized: "No server", comment: "System card of a remote project (keep it short)")
        case .tooOld: String(localized: "Old server", comment: "System card of a remote project (keep it short)")
        case .noConnection: String(localized: "No connection", comment: "System card of a remote project (keep it short)")
        }
    }

    var text: String {
        switch self {
        case let .noServer(host): String(
                localized: "Macterm has no server on \(host).",
                comment: "System card of a remote project: the help text, with the host's name"
            )
        case let .noConnection(host): String(
                localized: "Macterm has no connection to \(host).",
                comment: "System card of a remote project: the help text, with the host's name"
            )
        case let .tooOld(host): String(
                localized: "Macterm's server on \(host) is too old for this card. Macterm updates it at the next connection.",
                comment: "System card of a remote project: the help text, with the host's name"
            )
        }
    }
}

/// What a system card shows of the readings of a host.
struct HostStatsShown {
    /// The samples are values only.
    var history: SampleHistory<HostStatsReader.Reading>
    /// The time that the card draws the history at.
    var at: ContinuousClock.Instant
    var unavailable: HostUnavailable?

    /// A host that does not answer keeps its last values and its chart for
    /// the span of the history (2 minutes) after its last value, as the Disk
    /// card does: they stand still. After a loss, the chart starts again from
    /// the right, because a chart never has a gap.
    init(_ readings: SampleHistory<HostStatsReader.Reading>, at now: ContinuousClock.Instant, host: String) {
        history = readings
        at = now
        switch readings.failure {
        case nil,
             .values:
            return
        case .noServer:
            history = SampleHistory(cadence: readings.cadence)
            unavailable = .noServer(host: host)
        case .tooOld:
            history = SampleHistory(cadence: readings.cadence)
            unavailable = .tooOld(host: host)
        case .unreachable:
            guard let newest = readings.latest(at: now) else {
                history = SampleHistory(cadence: readings.cadence)
                unavailable = .noConnection(host: host)
                return
            }
            history = readings.standing()
            if history.isPause(from: newest.time, to: now) { at = newest.time }
        }
    }
}

extension HostStatsReader.Reading {
    var values: HostStatsReader.Values? {
        if case let .values(values) = self { values } else { nil }
    }
}
