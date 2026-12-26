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
/// A byte counter that goes up is always a rate. A byte counter that goes
/// down is one wrap when the packet counters of the interface went up, and
/// the step is at most `wrapWindow`. When a packet counter went down too,
/// the interface started again (it went away and came back): it is not
/// counted in that step. The packet counters are exact and far from 2^32,
/// so they wrap only after billions of packets.
///
/// `ifi_lastchange` is no sign of a restart: under traffic, en0 of a VM and
/// the bridge of its host get a new value each second (UI review 1284,
/// where the card showed 0 at every rate).
///
/// A longer step gives no rate, never a guess: a second wrap could hide in
/// it. At a doubt, a missing step is better than a false spike.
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
        /// The packets in and out. They go down only when the interface
        /// started again, so they tell a restart from a wrap of the bytes.
        var packetsIn: UInt64 = 0
        var packetsOut: UInt64 = 0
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
    /// interface that came, went or started again between the reads (a
    /// packet counter went down) is not counted in that step. Nil when no
    /// time passed, or when the step is longer than `wrapWindow` and a
    /// 32-bit counter could have wrapped twice, or wrapped once and gone past
    /// its old value.
    static func rate(from old: Read, to new: Read, over elapsed: Duration) -> Rate? {
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        guard seconds > 0 else { return nil }
        var received: UInt64 = 0
        var sent: UInt64 = 0
        for (index, after) in new {
            guard let before = old[index],
                  after.packetsIn >= before.packetsIn, after.packetsOut >= before.packetsOut
            else { continue }
            guard let down = bytes(
                from: before.received, to: after.received, packetsMoved: after.packetsIn > before.packetsIn, over: elapsed
            ),
                let up = bytes(from: before.sent, to: after.sent, packetsMoved: after.packetsOut > before.packetsOut, over: elapsed)
            else { return nil }
            received += down
            sent += up
        }
        return Rate(received: Double(received) / seconds, sent: Double(sent) / seconds)
    }

    /// The bytes between two values of one counter, of an interface that did
    /// not start again. A counter that stays under 2^32 can wrap, so it
    /// counts only in a step of `wrapWindow` or less, and a value that went
    /// down is one wrap when packets of its direction moved. A value that went
    /// down with no packet is a doubt, and gives no rate: never a false spike.
    /// A wider counter does not wrap.
    private static func bytes(from before: UInt64, to after: UInt64, packetsMoved: Bool, over elapsed: Duration) -> UInt64? {
        guard before < wrap, after < wrap else { return after >= before ? after - before : nil }
        guard elapsed <= wrapWindow else { return nil }
        if after >= before { return after - before }
        return packetsMoved ? after + wrap - before : nil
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
                            sent: message.ifm_data.ifi_obytes,
                            packetsIn: message.ifm_data.ifi_ipackets,
                            packetsOut: message.ifm_data.ifi_opackets
                        )
                    }
                }
                offset += size
            }
        }
        return counters
    }
}
