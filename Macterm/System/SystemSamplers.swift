import Foundation

/// The samplers of the built-in cards (design 021 §3): one for each reading,
/// for the whole app. CPU, memory and network are this Mac's. Disk has one
/// sampler for each volume of this Mac, so two cards whose folders are on one
/// volume share it, and one for each folder on a host. Ports has one for each
/// project. A sampler runs only while a card uses it (`SystemSampler`).
@MainActor
final class SystemSamplers {
    static let shared = SystemSamplers()

    /// The cadence of CPU, memory and network.
    static let cadence: Duration = .seconds(2)

    let cpu = SystemSampler(reader: CPUReader(), cadence: cadence)
    let memory = SystemSampler(reader: MemoryReader(), cadence: cadence)
    let network = SystemSampler(reader: NetworkReader(), cadence: cadence)
    private var ports: [UUID: SystemSampler<PortReader>] = [:]
    private var disks: [DiskSource: SystemSampler<DiskReader>] = [:]

    private enum DiskSource: Hashable {
        case volume(URL)
        case host(destination: String, directory: String)
    }

    /// The sampler of the listening ports of a local project's panes.
    func ports(of projectID: UUID, in appState: AppState) -> SystemSampler<PortReader> {
        if let sampler = ports[projectID] { return sampler }
        let reader = PortReader { [weak appState] in
            appState?.paneShells(ofProject: projectID) ?? PortReader.Shells()
        }
        let sampler = SystemSampler(reader: reader, cadence: PortReader.cadence)
        ports[projectID] = sampler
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
        disk(.host(destination: destination, directory: directory)) {
            DiskReader(destination: destination, directory: directory)
        }
    }

    private func disk(_ source: DiskSource, reader: () -> DiskReader) -> SystemSampler<DiskReader> {
        if let sampler = disks[source] { return sampler }
        let sampler = SystemSampler(reader: reader(), cadence: DiskReader.cadence)
        disks[source] = sampler
        return sampler
    }
}
