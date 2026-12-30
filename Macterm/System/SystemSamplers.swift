import Foundation
import Observation

/// The samplers of the built-in cards (design 021 §3): one for each reading,
/// for the whole app. CPU, memory and network are this Mac's, and each host
/// of a remote project has one sampler for the three (`host`). Disk has one
/// sampler for each volume of this Mac, so two cards whose folders are on one
/// volume share it, and one for each folder on a host. Ports has one for each
/// project. A sampler runs only while a card uses it (`SystemSampler`). The
/// CPU, Memory and Network samplers also run for a card that is placed on the
/// project screen and that nobody sees (`follow`), those of a host only while
/// its connection is up.
@MainActor
final class SystemSamplers {
    static let shared = SystemSamplers()

    /// The cadence of CPU, memory and network.
    static let cadence: Duration = .seconds(2)

    let cpu = SystemSampler(reader: CPUReader(), cadence: cadence)
    let memory = SystemSampler(reader: MemoryReader(), cadence: cadence)
    let network = SystemSampler(reader: NetworkReader(), cadence: cadence)
    private var ports: [UUID: SystemSampler<PortReader>] = [:]
    private var hostPorts: [HostPortsSource: SystemSampler<HostPortsReader>] = [:]
    private var disks: [DiskSource: SystemSampler<DiskReader>] = [:]
    private var hosts: [String: SystemSampler<HostStatsReader>] = [:]
    /// The hosts whose link to their server is up.
    private let connectedHosts: @MainActor () -> Set<String>

    init(connectedHosts: @escaping @MainActor () -> Set<String> = SystemSamplers.hostsWithLink) {
        self.connectedHosts = connectedHosts
    }

    private static func hostsWithLink() -> Set<String> {
        Set(RemoteHosts.shared.hosts.values.filter { $0.link != nil }.map(\.destination))
    }

    /// The uses that `keepSampling` holds, by card, and by host.
    private var kept: [String: UUID] = [:]
    /// Held while a use of `kept` is there. Without it, App Nap slows the
    /// timers of an app that is not in front, and each slow step starts the
    /// charts again.
    private var activity: NSObjectProtocol?

    /// Whether a sampler runs for a card that nobody may see. For tests.
    var isKeptAwake: Bool { activity != nil }

    /// The arrangement that `follow` watches. Each window calls it.
    private var followed: CardLayout?

    /// Keeps the samplers of the placed cards going while Macterm runs, also
    /// when the app is not active or another tab shows, so that a chart is
    /// whole when the user comes back (Ethan, issue 1366). It follows each
    /// change of the arrangement. With no such card, nothing samples.
    func follow(_ layout: CardLayout) {
        guard followed !== layout else { return }
        followed = layout
        observe(layout)
    }

    private func observe(_ layout: CardLayout) {
        let (cards, hosts) = withObservationTracking {
            (layout.stored?.screen.map(\.card) ?? [], connectedHosts())
        } onChange: { [weak self, weak layout] in
            // The change is not applied yet: read it in the next turn.
            Task { @MainActor in
                guard let self, let layout else { return }
                self.observe(layout)
            }
        }
        keepSampling(Set(cards), hosts: hosts)
    }

    /// Holds a use of the sampler of each card in `cards` that has a chart,
    /// and ends the use of each other one. The Disk card has no chart. With
    /// one of the three cards in `cards`, it also holds a use of the sampler
    /// of each host in `hosts`.
    func keepSampling(_ cards: Set<String>, hosts: Set<String> = []) {
        keep(cpu, for: CardOffer.cpu.id, in: cards)
        keep(memory, for: CardOffer.memory.id, in: cards)
        keep(network, for: CardOffer.network.id, in: cards)
        let placed = !cards.isDisjoint(with: [CardOffer.cpu.id, CardOffer.memory.id, CardOffer.network.id])
        let wanted = placed ? Set(hosts.map { Self.hostKey + $0 }) : []
        for destination in hosts {
            keep(host(destination), for: Self.hostKey + destination, in: wanted)
        }
        for key in kept.keys where key.hasPrefix(Self.hostKey) && !wanted.contains(key) {
            keep(host(String(key.dropFirst(Self.hostKey.count))), for: key, in: wanted)
        }
        if kept.isEmpty {
            activity.map { ProcessInfo.processInfo.endActivity($0) }
            activity = nil
        } else if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "charts of the system cards"
            )
        }
    }

    private static let hostKey = "host:"

    /// The sampler of the CPU, memory and network of a host.
    func host(_ destination: String) -> SystemSampler<HostStatsReader> {
        if let sampler = hosts[destination] { return sampler }
        let sampler = SystemSampler(reader: HostStatsReader(destination: destination), cadence: Self.cadence)
        hosts[destination] = sampler
        return sampler
    }

    private func keep(_ sampler: SystemSampler<some SystemReader>, for card: String, in cards: Set<String>) {
        if cards.contains(card), kept[card] == nil {
            kept[card] = sampler.acquire(nil)
        } else if !cards.contains(card), let id = kept.removeValue(forKey: card) {
            sampler.release(id)
        }
    }

    private struct HostPortsSource: Hashable {
        let project: UUID
        let destination: String
    }

    private enum DiskSource: Hashable {
        case volume(URL)
        case host(destination: String, directory: String)
    }

    /// The sampler of the listening ports of a local project's panes.
    func ports(of projectID: UUID, in appState: AppState) -> SystemSampler<PortReader> {
        if let sampler = ports[projectID] { return sampler }
        let reader = PortReader { [weak appState] in
            await appState?.paneShells(ofProject: projectID)
        }
        let sampler = SystemSampler(reader: reader, cadence: PortReader.cadence)
        ports[projectID] = sampler
        return sampler
    }

    /// The sampler of the ports of a project on its host.
    func hostPorts(of projectID: UUID, on destination: String, in appState: AppState) -> SystemSampler<HostPortsReader> {
        let key = HostPortsSource(project: projectID, destination: destination)
        if let sampler = hostPorts[key] { return sampler }
        let reader = HostPortsReader(destination: destination) { [weak appState] in
            appState?.paneSessions(ofProject: projectID, on: destination) ?? []
        }
        let sampler = SystemSampler(
            reader: reader,
            cadence: PortReader.cadence,
            readsOnChangeOf: { HostLink.status(of: destination) }
        )
        hostPorts[key] = sampler
        return sampler
    }

    /// The sampler of the volume of `folder`. A folder that does not read has
    /// one of its own, which gives a value when the folder is there again.
    /// The look for the volume goes off the main actor, because a volume can
    /// be slow to answer.
    func disk(for folder: URL) async -> SystemSampler<DiskReader> {
        let volume = await Task.detached { DiskReader.volume(of: folder) ?? folder }.value
        return disk(.volume(volume)) { DiskReader(folder: volume) }
    }

    /// The sampler of the volume of a folder on a host.
    func disk(destination: String, directory: String) -> SystemSampler<DiskReader> {
        disk(
            .host(destination: destination, directory: directory),
            readsOnChangeOf: { HostLink.status(of: destination) },
            reader: { DiskReader(destination: destination, directory: directory) }
        )
    }

    private func disk(
        _ source: DiskSource,
        readsOnChangeOf trigger: (@MainActor () -> AnyHashable)? = nil,
        reader: () -> DiskReader
    ) -> SystemSampler<DiskReader> {
        if let sampler = disks[source] { return sampler }
        let sampler = SystemSampler(reader: reader(), cadence: DiskReader.cadence, readsOnChangeOf: trigger)
        disks[source] = sampler
        return sampler
    }
}
