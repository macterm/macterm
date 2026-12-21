import Darwin
import Foundation

/// The network rate of this Mac: the bytes in and out of each interface that
/// is up and is not loopback, as a difference over the time since the last
/// read (design 021 §1). The first read after a reset gives no value.
///
/// The counters are the 64-bit ones of `sysctl` `NET_RT_IFLIST2`
/// (`if_data64`). The `if_data` of `getifaddrs` has 32-bit counters, which
/// wrap after 4 GB. A counter that goes down (an interface that started
/// again) gives no rate for that step, never a guess.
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
    }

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

    /// The rate between two reads, over the interfaces in both. Nil when a
    /// counter went down or no time passed. An interface that came or went
    /// between the reads is not counted in that step.
    static func rate(from old: Read, to new: Read, over elapsed: Duration) -> Rate? {
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        guard seconds > 0 else { return nil }
        var received: UInt64 = 0
        var sent: UInt64 = 0
        for (index, after) in new {
            guard let before = old[index] else { continue }
            guard after.received >= before.received, after.sent >= before.sent else { return nil }
            received += after.received - before.received
            sent += after.sent - before.sent
        }
        return Rate(received: Double(received) / seconds, sent: Double(sent) / seconds)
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
                        counters[UInt32(message.ifm_index)] = Counters(
                            received: message.ifm_data.ifi_ibytes,
                            sent: message.ifm_data.ifi_obytes
                        )
                    }
                }
                offset += size
            }
        }
        return counters
    }
}
