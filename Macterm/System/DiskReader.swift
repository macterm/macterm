import Foundation

/// The space of the volume of one folder (design 021 §1): what is free, and
/// the total. The folder is on this Mac or on the host of a remote project.
/// A read that found no space says why, for the Disk card. The read goes off the main actor, because a volume can
/// be slow to answer.
@MainActor
final class DiskReader: SystemReader {
    struct Space: Equatable {
        let available: Int64
        let total: Int64
        /// The name of the volume. On a host, it is the mount point.
        let volumeName: String?
    }

    enum Reading: Equatable {
        case space(Space)
        /// The folder or its volume does not read.
        case unreadable
        /// No link to the host, or its server gave no answer.
        case unreachable
        /// The host has no server (`HostLink.noServer`).
        case noServer
    }

    typealias HostRun = @MainActor (_ argv: [String], _ destination: String, _ timeout: Duration) async
        -> MactermProtocol.CommandRun.Result?

    /// The cadence of the space: it changes slowly.
    static let cadence: Duration = .seconds(30)
    /// The time limit of a read on a host.
    static let hostTimeout: Duration = .seconds(8)

    /// Nil while a connect to the host runs and there is no reason to keep.
    private let source: @MainActor () async -> Reading?

    init(source: @escaping @MainActor () async -> Reading?) {
        self.source = source
    }

    /// Reads the volume of a folder of this Mac.
    convenience init(folder: URL) {
        self.init {
            await Task.detached { DiskReader.space(of: folder).map(Reading.space) ?? .unreadable }.value
        }
    }

    /// Reads the volume of a folder on a host, with `df` through the host's
    /// server (`RemoteHosts.run`). It uses only a link that is up, as the
    /// other cards of a host, and never asks for a login. While a connect
    /// runs, the reason of the read before stays: with no reading for 2
    /// minutes, the card would lose it.
    convenience init(
        destination: String,
        directory: String,
        run: @escaping HostRun = { await RemoteHosts.shared.run($0, destination: $1, timeout: $2) },
        link: @escaping @MainActor (_ destination: String) -> HostLink.Status = { HostLink.status(of: $0) }
    ) {
        var reason: Reading?
        self.init {
            var result: MactermProtocol.CommandRun.Result?
            if link(destination) == .connected {
                result = await run(HostCommands.diskProbeArgv(directory: directory), destination, DiskReader.hostTimeout)
            }
            guard let result else {
                switch link(destination) {
                case .connecting: break
                case .noServer: reason = .noServer
                case .connected,
                     .unreachable: reason = .unreachable
                }
                return reason
            }
            let reading = DiskReader.hostReading(code: result.code, output: String(decoding: result.output.bytes, as: UTF8.self))
            reason = if case .space = reading { nil } else { reading }
            return reading
        }
    }

    func reset() {}

    static func hasNumber(_ value: Reading) -> Bool {
        if case .space = value { true } else { false }
    }

    func read(at _: ContinuousClock.Instant) async -> Reading? {
        await source()
    }

    nonisolated static func space(of folder: URL) -> Space? {
        // A URL keeps the values of its last read, and only the main run
        // loop clears them. Off the main actor, a second read of the same
        // URL gave the old space.
        var folder = folder
        folder.removeAllCachedResourceValues()
        let keys: Set<URLResourceKey> = [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
            .volumeTotalCapacityKey,
            .volumeLocalizedNameKey,
        ]
        guard let values = try? folder.resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity, total > 0,
              let available = available(
                  important: values.volumeAvailableCapacityForImportantUsage,
                  plain: values.volumeAvailableCapacity
              )
        else { return nil }
        return Space(available: available, total: Int64(total), volumeName: values.volumeLocalizedName)
    }

    /// The free space for important use, which counts what macOS can purge.
    /// It is 0 on a volume that does not give it (ExFAT), so 0 takes the
    /// plain free space.
    nonisolated static func available(important: Int64?, plain: Int?) -> Int64? {
        if let important, important > 0 { return important }
        return plain.map(Int64.init) ?? important
    }

    /// The root of the volume of `folder`, which names its sampler: two
    /// folders on one volume share one. Nil when the folder does not read.
    /// A folder that is a link is on the volume of its target.
    nonisolated static func volume(of folder: URL) -> URL? {
        (try? folder.resolvingSymlinksInPath().resourceValues(forKeys: [.volumeURLKey]))?.volume?.standardizedFileURL
    }

    /// What the end of `HostCommands.diskProbeScript` means. No code is a
    /// command that a signal ended.
    nonisolated static func hostReading(code: UInt8?, output: String) -> Reading {
        guard code == 0, let space = parse(df: output) else { return .unreadable }
        return .space(space)
    }

    /// The space in the output of `df -Pk` for one folder: the header, then
    /// the device, the total, the used and the available blocks of 1024
    /// bytes, the percent, and the mount point. The device and the mount
    /// point can have spaces, so the match goes by the columns of numbers. A
    /// long device name can put the numbers on a line of their own.
    nonisolated static func parse(df output: String) -> Space? {
        let lines = output.split(whereSeparator: \.isNewline).dropFirst()
        let columns = #/\s(\d+)\s+-?\d+\s+(-?\d+)\s+(?:\d+%|-)\s+(/.*)$/#
        guard let match = lines.joined(separator: " ").firstMatch(of: columns),
              let total = bytes(match.1), total > 0,
              let available = bytes(match.2)
        else { return nil }
        // The blocks that only root can use can make it less than 0 (BSD).
        return Space(available: max(available, 0), total: total, volumeName: String(match.3))
    }

    nonisolated private static func bytes(_ blocks: Substring) -> Int64? {
        guard let count = Int64(blocks) else { return nil }
        let (bytes, overflow) = count.multipliedReportingOverflow(by: 1024)
        return overflow ? nil : bytes
    }
}
