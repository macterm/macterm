import Foundation

/// The samplers of the built-in cards (design 021 §3): one for each reading,
/// for the whole app. CPU, memory and network are this Mac's. Disk has one
/// sampler for each volume, so two cards whose folders are on one volume
/// share it. A sampler runs only while a card uses it (`SystemSampler`).
@MainActor
final class SystemSamplers {
    static let shared = SystemSamplers()

    /// The cadence of CPU, memory and network.
    static let cadence: Duration = .seconds(2)

    let cpu = SystemSampler(reader: CPUReader(), cadence: cadence)
    let memory = SystemSampler(reader: MemoryReader(), cadence: cadence)
    let network = SystemSampler(reader: NetworkReader(), cadence: cadence)
    /// The busiest processes: only the Large CPU card uses it.
    let topProcesses = SystemSampler(reader: TopProcessReader(), cadence: cadence)
    private var disks: [URL: SystemSampler<DiskReader>] = [:]

    /// The sampler of the volume of `folder`, or nil when the folder does
    /// not read.
    func disk(for folder: URL) -> SystemSampler<DiskReader>? {
        guard let volume = DiskReader.volume(of: folder) else { return nil }
        if let sampler = disks[volume] { return sampler }
        let sampler = SystemSampler(reader: DiskReader(folder: volume), cadence: DiskReader.cadence)
        disks[volume] = sampler
        return sampler
    }
}
