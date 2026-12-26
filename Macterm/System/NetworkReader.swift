import Darwin
import Foundation

/// The network rate of this Mac: the bytes in and out of each interface that
/// is up and is not loopback, as a difference over the time since the last
/// read (design 021 §1). The first read after a reset gives no value.
///
/// The counters are those of `sysctl` `NET_RT_IFLIST2` (`if_data64`). An
/// app gets them cut to 32 bits all the same (and rounded to 1 KiB): on a
/// Mac where `netstat -ib` gives 142,059,153,794 bytes for en0, the app
/// reads 325,232,640, the same count modulo 2^32. So a counter wraps after
/// 4 GiB, each 13 s at 330 MB/s, and the reader counts through the wrap
/// (UI review 1281: the line broke into short strokes at high rates).
///
/// A counter that goes down is a wrap when the interface did not change
/// state between the reads (`Counters.lastChange`) and the step is at most
/// `wrapWindow`. An interface that went down and came back has a new
/// `lastChange`: its counters started again, so it is not counted in that
/// step. A longer step gives no rate, never a guess: a second wrap could
/// hide in it.
@MainActor
final class NetworkReader: SystemReader {
    struct Rate: Equatable {
        /// Bytes each second.
        let received: Double
        let sent: Double
    }

    struct Counters: Equatable {
        var received: UInt64
        var sent: UInt64
        /// The time of the last change of the interface's state
        /// (`ifi_lastchange`, in microseconds). A new value means that the
        /// interface went down and came back, and its counters started again.
        var lastChange: Int64 = 0
    }

    /// The longest step in which a counter can wrap once and not twice:
    /// the longest step that the history draws as a line (5 s). A second
    /// wrap in it needs more than 1.7 GB/s, past the network of a Mac. A
    /// longer step is a gap in the chart all the same.
    static let wrapWindow: Duration = SystemSamplers.cadence * SampleHistory<Rate>.gapFactor
    private static let wrap = UInt64(1) << 32

    /// The counters of each interface, by its index.
    typealias Read = [UInt32: Counters]

    private let source: () -> Read?
    private var last: (time: ContinuousClock.Instant, counters: Read)?

    init(source: @escaping () -> Read? = NetworkReader.interfaceCounters) {
        self.source = source
    }

    func reset() {
        last = nil
    }

    func read(at now: ContinuousClock.Instant) async -> Rate? {
        let counters = source()
        let previous = last
        last = counters.map { (now, $0) }
        guard let counters, let previous else { return nil }
        return Self.rate(from: previous.counters, to: counters, over: now - previous.time)
    }

    /// The rate between two reads, over the interfaces in both. An
    /// interface that came, went or started again between the reads is not
    /// counted in that step. Nil when no time passed, or when the step is
    /// longer than `wrapWindow` and a 32-bit counter could have wrapped
    /// twice, or wrapped once and gone past its old value.
    static func rate(from old: Read, to new: Read, over elapsed: Duration) -> Rate? {
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        guard seconds > 0 else { return nil }
        var received: UInt64 = 0
        var sent: UInt64 = 0
        for (index, after) in new {
            guard let before = old[index], before.lastChange == after.lastChange else { continue }
            guard let down = bytes(from: before.received, to: after.received, over: elapsed),
                  let up = bytes(from: before.sent, to: after.sent, over: elapsed)
            else { return nil }
            received += down
            sent += up
        }
        return Rate(received: Double(received) / seconds, sent: Double(sent) / seconds)
    }

    /// The bytes between two values of one counter. A counter that stays
    /// under 2^32 can wrap, so it counts only in a step of `wrapWindow` or
    /// less, and a value that went down is one wrap. A wider counter does not
    /// wrap.
    private static func bytes(from before: UInt64, to after: UInt64, over elapsed: Duration) -> UInt64? {
        guard before < wrap, after < wrap else { return after >= before ? after - before : nil }
        guard elapsed <= wrapWindow else { return nil }
        return after >= before ? after - before : after + wrap - before
    }

    /// The 64-bit byte counters of the interfaces that are up and are not
    /// loopback.
    nonisolated static func interfaceCounters() -> Read? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 else { return nil }

        var counters: Read = [:]
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                let size = Int(header.ifm_msglen)
                guard size > 0 else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= length {
                    let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    let flags = message.ifm_flags
                    if flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 {
                        let change = message.ifm_data.ifi_lastchange
                        counters[UInt32(message.ifm_index)] = Counters(
                            received: message.ifm_data.ifi_ibytes,
                            sent: message.ifm_data.ifi_obytes,
                            lastChange: Int64(change.tv_sec) * 1_000_000 + Int64(change.tv_usec)
                        )
                    }
                }
                offset += size
            }
        }
        return counters
    }
}
