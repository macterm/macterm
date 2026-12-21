import Darwin
import Foundation

/// The memory of this Mac (design 021 §1): what is used, as Activity
/// Monitor counts it (app, wired and compressed), what is free, and the
/// pressure level of the kernel. One read gives a value.
@MainActor
final class MemoryReader: SystemReader {
    enum Pressure: Equatable {
        case normal
        case warning
        case critical

        /// The value of `kern.memorystatus_vm_pressure_level`. Another
        /// value is unknown, and gives no level.
        init?(kernelLevel: Int32) {
            switch kernelLevel {
            case 1: self = .normal
            case 2: self = .warning
            case 4: self = .critical
            default: return nil
            }
        }
    }

    struct Use: Equatable {
        let total: UInt64
        let app: UInt64
        let wired: UInt64
        let compressed: UInt64
        let free: UInt64
        let pressure: Pressure?

        var used: UInt64 { app + wired + compressed }
    }

    /// The page counts of `host_statistics64` that `Use` needs.
    struct Pages: Equatable {
        var pageSize: UInt64
        var `internal`: UInt64
        var purgeable: UInt64
        var wired: UInt64
        var compressed: UInt64
        /// Free pages that are not speculative, as `vm_stat` counts them.
        var free: UInt64
    }

    /// One read of the system: `hw.memsize`, the pages and the raw
    /// pressure level.
    struct Snapshot: Equatable {
        var total: UInt64
        var pages: Pages
        var pressure: Int32?
    }

    private let source: () -> Snapshot?

    init(source: @escaping () -> Snapshot? = MemoryReader.systemMemory) {
        self.source = source
    }

    func reset() {}

    func read(at _: ContinuousClock.Instant) async -> Use? {
        source().map { Self.use(total: $0.total, pages: $0.pages, pressure: $0.pressure) }
    }

    static func use(total: UInt64, pages: Pages, pressure: Int32?) -> Use {
        let app = pages.internal > pages.purgeable ? pages.internal - pages.purgeable : 0
        return Use(
            total: total,
            app: app * pages.pageSize,
            wired: pages.wired * pages.pageSize,
            compressed: pages.compressed * pages.pageSize,
            free: pages.free * pages.pageSize,
            pressure: pressure.flatMap(Pressure.init(kernelLevel:))
        )
    }

    nonisolated static func systemMemory() -> Snapshot? {
        var total: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        guard sysctlbyname("hw.memsize", &total, &size, nil, 0) == 0 else { return nil }

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(SystemHost.port, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        var pageSize: vm_size_t = 0
        guard host_page_size(SystemHost.port, &pageSize) == KERN_SUCCESS else { return nil }

        var level: Int32 = 0
        size = MemoryLayout<Int32>.size
        let pressure = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 ? level : nil

        let pages = Pages(
            pageSize: UInt64(pageSize),
            internal: UInt64(stats.internal_page_count),
            purgeable: UInt64(stats.purgeable_count),
            wired: UInt64(stats.wire_count),
            compressed: UInt64(stats.compressor_page_count),
            free: UInt64(stats.free_count > stats.speculative_count ? stats.free_count - stats.speculative_count : 0)
        )
        return Snapshot(total: total, pages: pages, pressure: pressure)
    }
}
