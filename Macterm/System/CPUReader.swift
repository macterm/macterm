import Darwin
import Foundation

/// The CPU load of this Mac: the busy part of the ticks of all cores since
/// the last read (design 021 §1). The kernel counts ticks from the boot, so
/// a load needs two reads. The first read after a reset gives no value: a
/// guess there would be a value that nobody measured.
@MainActor
final class CPUReader: SystemReader {
    struct Load: Equatable {
        /// The busy part of all cores, 0 to 1.
        let usage: Double
        let cores: Int
        /// The load average of the last 1, 5 and 15 minutes (`getloadavg`).
        /// Empty when the call fails.
        var loadAverage: [Double] = []
    }

    /// The ticks of one core since the boot.
    struct Ticks: Equatable {
        var user: UInt64
        var system: UInt64
        var idle: UInt64
        var nice: UInt64

        var busy: UInt64 { user + system + nice }
        var total: UInt64 { busy + idle }
    }

    private let source: () -> [Ticks]?
    private let loadAverage: () -> [Double]
    private var last: [Ticks]?

    init(
        source: @escaping () -> [Ticks]? = CPUReader.processorTicks,
        loadAverage: @escaping () -> [Double] = CPUReader.systemLoadAverage
    ) {
        self.source = source
        self.loadAverage = loadAverage
    }

    func reset() {
        last = nil
    }

    func read(at _: ContinuousClock.Instant) async -> Load? {
        let ticks = source()
        defer { last = ticks }
        guard let ticks, let last, var load = Self.load(from: last, to: ticks) else { return nil }
        load.loadAverage = loadAverage()
        return load
    }

    nonisolated static func systemLoadAverage() -> [Double] {
        var values = [Double](repeating: 0, count: 3)
        return getloadavg(&values, 3) == 3 ? values : []
    }

    /// The load between two reads, or nil when the cores changed, a counter
    /// went down, or no tick passed.
    static func load(from old: [Ticks], to new: [Ticks]) -> Load? {
        guard old.count == new.count, !new.isEmpty else { return nil }
        var busy: UInt64 = 0
        var total: UInt64 = 0
        for (before, after) in zip(old, new) {
            guard after.user >= before.user, after.system >= before.system,
                  after.idle >= before.idle, after.nice >= before.nice
            else { return nil }
            busy += after.busy - before.busy
            total += after.total - before.total
        }
        guard total > 0 else { return nil }
        return Load(usage: Double(busy) / Double(total), cores: new.count)
    }

    /// The ticks of each core, from `host_processor_info`.
    nonisolated static func processorTicks() -> [Ticks]? {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(SystemHost.port, PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info
        else { return nil }
        defer {
            vm_deallocate(
                mach_task_self_,
                vm_address_t(UInt(bitPattern: info)),
                vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)
            )
        }
        let states = Int(CPU_STATE_MAX)
        return (0 ..< Int(count)).map { core in
            func ticks(_ state: Int32) -> UInt64 {
                UInt64(UInt32(bitPattern: info[core * states + Int(state)]))
            }
            return Ticks(
                user: ticks(CPU_STATE_USER),
                system: ticks(CPU_STATE_SYSTEM),
                idle: ticks(CPU_STATE_IDLE),
                nice: ticks(CPU_STATE_NICE)
            )
        }
    }
}
