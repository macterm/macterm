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
        /// The host's server has no `system.stats`.
        case tooOld
    }

    /// What one request to a host found.
    enum Answer {
        case stats(MactermProtocol.SystemStats.Result)
        case unreachable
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
    case unreachable
    /// The host's server is under the protocol level of the method.
    case tooOld

    init(_ destination: String, level: UInt32, hosts: RemoteHosts = .shared) {
        guard let host = hosts.hosts[destination] else {
            self = .unreachable
            return
        }
        guard let link = host.link else {
            self = host.state.isTrying ? .connecting : .unreachable
            return
        }
        self = link.connection.serverHello.level >= level ? .link(link) : .tooOld
    }
}

extension MemoryReader.Use {
    /// The use of a host, which has no parts.
    init(total: UInt64, used: UInt64) {
        self.init(total: total, app: used, wired: 0, compressed: 0, free: total > used ? total - used : 0)
    }
}

/// Why a system card of a remote project has no value: a short line, and the
/// whole reason as its help text, as in the Disk card.
enum HostUnavailable: Equatable {
    case noServer(host: String)
    case tooOld(host: String)
    /// The Ports card only: the other cards of a host keep their last values.
    case noConnection(host: String)

    var line: String {
        switch self {
        case let .noServer(host): DiskCardContent.Unavailable.noServer(host: host).line
        case .tooOld: String(localized: "Old server", comment: "System card of a remote project (keep it short)")
        case .noConnection: String(localized: "No connection", comment: "Ports card of a remote project (keep it short)")
        }
    }

    var text: String {
        switch self {
        case let .noServer(host): DiskCardContent.Unavailable.noServer(host: host).text
        case let .noConnection(host): String(
                localized: "Macterm has no connection to \(host).",
                comment: "Ports card of a remote project: the help text, with the host's name"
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
        case .tooOld:
            history = SampleHistory(cadence: readings.cadence)
            unavailable = .tooOld(host: host)
        case .unreachable:
            guard let newest = readings.latest(at: now) else {
                history = SampleHistory(cadence: readings.cadence)
                unavailable = .noServer(host: host)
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
