import Foundation

/// The space of the volume of one folder (design 021 §1): what is free for
/// important use, and the total. One read gives a value. The read goes off
/// the main actor, because a volume can be slow to answer.
@MainActor
final class DiskReader: SystemReader {
    struct Space: Equatable {
        let available: Int64
        let total: Int64
        let volumeName: String?
    }

    /// The cadence of the space: it changes slowly.
    static let cadence: Duration = .seconds(30)

    let folder: URL
    private let source: @Sendable (URL) -> Space?

    init(folder: URL, source: @escaping @Sendable (URL) -> Space? = { DiskReader.space(of: $0) }) {
        self.folder = folder
        self.source = source
    }

    func reset() {}

    func read(at _: ContinuousClock.Instant) async -> Space? {
        let (folder, source) = (folder, source)
        return await Task.detached { source(folder) }.value
    }

    nonisolated static func space(of folder: URL) -> Space? {
        let keys: Set<URLResourceKey> = [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeTotalCapacityKey,
            .volumeLocalizedNameKey,
        ]
        guard let values = try? folder.resourceValues(forKeys: keys),
              let available = values.volumeAvailableCapacityForImportantUsage,
              let total = values.volumeTotalCapacity
        else { return nil }
        return Space(available: available, total: Int64(total), volumeName: values.volumeLocalizedName)
    }

    /// The root of the volume of `folder`, which names its sampler: two
    /// folders on one volume share one. Nil when the folder does not read.
    nonisolated static func volume(of folder: URL) -> URL? {
        (try? folder.resourceValues(forKeys: [.volumeURLKey]))?.volume?.standardizedFileURL
    }
}
