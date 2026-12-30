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
        /// No link to the host, or its server gave no answer.
        case unreachable
        /// The host has no server: its panes are plain ssh shells.
        case noServer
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
        // The last reading was a list, which a connect must not keep.
        var listed = false
        self.init {
            let host = HostLink(destination, level: MactermProtocol.SystemPorts.since)
            guard case let .link(link) = host else {
                // A new connect reads the ssh config again, so the address can change.
                address = nil
                let isPlain = RemoteHosts.shared.hosts[destination]?.isPlain == true
                let reading = Self.reading(without: host, isPlain: isPlain, listed: listed)
                if reading != nil { listed = false }
                return reading
            }
            guard let result = try? await link.connection.call(
                MactermProtocol.SystemPorts.self, .init(sessions: sessions()), timeout: HostStatsReader.timeout
            )
            else {
                listed = false
                return .unreachable
            }
            if address == nil { address = await RemoteHosts.shared.connections.hostName(destination) }
            listed = true
            return .ports(Self.ports(result), address: address ?? Self.host(of: destination))
        }
    }

    /// The reading of a host with no link to read on. A connect is no reading,
    /// so that the card keeps the line that it has. It does end a list: a port
    /// of a lost host must not look open.
    static func reading(without host: HostLink, isPlain: Bool, listed: Bool) -> Reading? {
        switch host {
        case .link: nil
        case .connecting: listed ? .unreachable : nil
        case .unreachable: isPlain ? .noServer : .unreachable
        case .tooOld: .tooOld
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

    /// A reason ends the list at once: a port that the card shows looks open.
    init(_ readings: SampleHistory<HostPortsReader.Reading>, at now: ContinuousClock.Instant, host: String) {
        switch readings.failure {
        case .tooOld: unavailable = .tooOld(host: host)
        case .noServer: unavailable = .noServer(host: host)
        case .unreachable: unavailable = .noConnection(host: host)
        case .ports,
             nil:
            guard case let .ports(found, address)? = readings.latest(at: now)?.value else { return }
            ports = found
            self.address = address
        }
    }
}
