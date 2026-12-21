import Darwin
import Foundation

/// The processes that use the most CPU (design 021 §1, the Large CPU card):
/// the CPU time of each process since the last read, from
/// `proc_pid_rusage`, as a percent of one core, as Activity Monitor shows
/// it (a process on two busy cores is 200%). The first read after a reset
/// gives no value, as for `CPUReader`.
///
/// It reads every process of the user, so only the Large CPU card uses it,
/// and only while it shows (`SystemSamplers.topProcesses`). A process of
/// another user (root, `_windowserver`) does not answer, and is not listed.
/// The read of every process runs off the main actor: it is hundreds of
/// system calls.
@MainActor
final class TopProcessReader: SystemReader {
    struct Process: Equatable {
        let pid: pid_t
        let name: String
        /// The percent of one core.
        let percent: Double
    }

    /// The CPU time of one process since it started, in nanoseconds.
    struct Usage: Equatable {
        var name: String
        var cpuNanoseconds: UInt64
    }

    typealias Read = [pid_t: Usage]

    /// How many processes the card lists.
    nonisolated static let count = 3

    private let source: @Sendable () -> Read
    private var last: (time: ContinuousClock.Instant, usage: Read)?

    init(source: @escaping @Sendable () -> Read = TopProcessReader.processUsage) {
        self.source = source
    }

    func reset() {
        last = nil
    }

    func read(at now: ContinuousClock.Instant) async -> [Process]? {
        let source = source
        let usage = await Task.detached(priority: .utility) { source() }.value
        let previous = last
        last = (now, usage)
        guard let previous else { return nil }
        return Self.top(from: previous.usage, to: usage, over: now - previous.time)
    }

    /// The `count` processes that used the most CPU between two reads, most
    /// first. A process in one read only, or whose time went down or whose
    /// name changed (a pid that a new process took), is not counted.
    static func top(from old: Read, to new: Read, over elapsed: Duration, count: Int = count) -> [Process]? {
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        guard seconds > 0 else { return nil }
        var processes: [Process] = []
        for (pid, after) in new {
            guard let before = old[pid], before.name == after.name, after.cpuNanoseconds >= before.cpuNanoseconds else { continue }
            let used = Double(after.cpuNanoseconds - before.cpuNanoseconds) / 1e9
            processes.append(Process(pid: pid, name: after.name, percent: used / seconds * 100))
        }
        return Array(processes.sorted { ($0.percent, $1.pid) > ($1.percent, $0.pid) }.prefix(count))
    }

    /// The CPU time and the name of each process that answers.
    nonisolated static func processUsage() -> Read {
        let capacity = Int(proc_listallpids(nil, 0)) + 64
        guard capacity > 64 else { return [:] }
        var pids = [pid_t](repeating: 0, count: capacity)
        let found = Int(proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.stride)))
        guard found > 0 else { return [:] }
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        var usage: Read = [:]
        for pid in pids.prefix(found) where pid > 0 {
            var info = rusage_info_v2()
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
                }
            }
            guard result == 0 else { continue }
            let ticks = info.ri_user_time + info.ri_system_time
            var name = [CChar](repeating: 0, count: Int(MAXCOMLEN) * 2 + 1)
            guard proc_name(pid, &name, UInt32(name.count)) > 0 else { continue }
            usage[pid] = Usage(
                name: String(cString: name),
                cpuNanoseconds: ticks * UInt64(timebase.numer) / UInt64(max(timebase.denom, 1))
            )
        }
        return usage
    }
}
