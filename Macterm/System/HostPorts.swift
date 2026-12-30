import Foundation

/// The ports of a project on its host, for the Ports card of a remote project
/// (issue 1371). The host's server reads them (`system.ports`) from the
/// processes of the sessions of the project's panes. It uses only a link
/// that is up (`HostLink`).
@MainActor
final class HostPortsReader: SystemReader {
    enum Reading: Equatable {
        /// `address` is the host's name for a browser (`ssh -G`), which can
        /// be another than the alias that ssh knows.
        case ports([ListeningPort], address: String)
        /// No link to the host's server, or it gave no answer.
        case unreachable
        /// The host's server has no `system.ports`.
        case tooOld
    }

    /// Nil while a connect to the host runs, which is no reading.
    typealias Source = @MainActor () async -> Reading?

    private let source: Source

    init(source: @escaping Source) {
        self.source = source
    }

    convenience init(destination: String, sessions: @escaping @MainActor () -> [String]) {
        var address: String?
        self.init {
            let host = HostLink(destination, level: MactermProtocol.SystemPorts.since)
            // A new connect reads the ssh config again, so the address can change.
            if case .link = host {} else { address = nil }
            switch host {
            case .connecting: return nil
            case .unreachable: return .unreachable
            case .tooOld: return .tooOld
            case let .link(link):
                guard let result = try? await link.connection.call(
                    MactermProtocol.SystemPorts.self, .init(sessions: sessions()), timeout: HostStatsReader.timeout
                )
                else { return .unreachable }
                if address == nil { address = await RemoteHosts.shared.connections.hostName(destination) }
                return .ports(Self.ports(result), address: address ?? Self.host(of: destination))
            }
        }
    }

    func reset() {}

    func read(at _: ContinuousClock.Instant) async -> Reading? {
        await source()
    }

    static func isSample(_ value: Reading) -> Bool {
        if case .ports = value { true } else { false }
    }

    static func ports(_ result: MactermProtocol.SystemPorts.Result) -> [ListeningPort] {
        result.ports.map { ListeningPort(number: $0.port, process: $0.process, loopbackOnly: $0.loopback) }
    }

    /// The host of a destination, `[user@]host`.
    static func host(of destination: String) -> String {
        destination.split(separator: "@").last.map(String.init) ?? destination
    }
}

/// What the Ports card shows of the readings of a host.
struct HostPortsShown: Equatable {
    /// Nil before the first read, and with a reason.
    var ports: [ListeningPort]?
    var address = ""
    var unavailable: HostUnavailable?

    /// A host that does not answer keeps its last ports for the span of the
    /// history (2 minutes), as the Disk card does.
    init(_ readings: SampleHistory<HostPortsReader.Reading>, at now: ContinuousClock.Instant, host: String) {
        if readings.failure == .tooOld {
            unavailable = .tooOld(host: host)
        } else if case let .ports(found, address)? = readings.latest(at: now)?.value {
            ports = found
            self.address = address
        } else if readings.failure == .unreachable {
            unavailable = .noServer(host: host)
        }
    }
}
