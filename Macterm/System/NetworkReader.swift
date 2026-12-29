import Darwin
import Foundation
import SystemConfiguration

/// The network rate of this Mac: the bytes in and out of its hardware
/// interfaces, as a difference over the time since the last read (design
/// 021 §1). The first read after a reset gives no value.
///
/// **Each byte counts one time** (issue 1294). The reader counts an
/// interface that SystemConfiguration lists as hardware
/// (`SCNetworkInterfaceCopyAll`, the hardware ports of Network settings:
/// Wi-Fi, built-in, USB and Thunderbolt Ethernet, an iPhone over USB), less
/// the bridges, bonds and VLANs (`Listed.isMadeOfOthers`). The traffic of
/// those goes through their members, which count. So a bridge that joins
/// two real ports does not change the count: its members still count.
///
/// The reader also counts the peer-to-peer Wi-Fi of AirDrop and Sidecar
/// (`awdl`, `llw`, `isPeerToPeer`). SystemConfiguration does not list it,
/// but its traffic goes to another device, and no other interface counts
/// it.
///
/// The other interfaces that SystemConfiguration does not list carry
/// traffic that a hardware interface counts too, or traffic that stays in
/// the Mac: the tunnel of a VPN (`utun`, whose packets go out once more
/// through en0), the bridge and `vmenet` of a VM, and loopback. So the
/// traffic between the Mac and its own VM does not count, as loopback does
/// not. Activity Monitor adds every interface but loopback, so it shows
/// more on a Mac with a VM or a VPN.
///
/// The list comes from SystemConfiguration at the first read, after a
/// reset, and when an interface comes up that was not up at an earlier
/// read of the list (an adapter plugged in, a VPN that connects). It is
/// never read at each read. An empty list (SystemConfiguration gave
/// nothing) is not kept, and the read gives no value.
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

    /// An interface of a read: its BSD name and its counters.
    struct Interface: Equatable {
        var name: String
        var counters: Counters
    }

    /// A network interface as SystemConfiguration lists it.
    struct Listed: Equatable {
        let name: String
        /// `SCNetworkInterfaceGetInterfaceType`.
        let type: String

        /// A bridge, a bond or a VLAN carries the traffic of other listed
        /// interfaces, which count, so it does not count.
        /// The type of a bridge has no public constant: it is "Bridge", as
        /// `SCNetworkInterfaceGetInterfaceType` gives it for the
        /// Thunderbolt Bridge.
        var isMadeOfOthers: Bool {
            [Self.bridge, kSCNetworkInterfaceTypeBond as String, kSCNetworkInterfaceTypeVLAN as String].contains(type)
        }

        static let bridge = "Bridge"
    }

    /// The names of the interfaces that count, from SystemConfiguration's
    /// list.
    static func counted(_ listed: [Listed]) -> Set<String> {
        Set(listed.filter { !$0.isMadeOfOthers }.map(\.name))
    }

    /// The longest step in which a counter can wrap once and not twice:
    /// the longest step that is no pause of the history (5 s). A second
    /// wrap in it needs more than 1.7 GB/s, past the network of a Mac. After
    /// a longer step the chart starts again all the same.
    static let wrapWindow: Duration = SystemSamplers.cadence * SampleHistory<Rate>.gapFactor
    private static let wrap = UInt64(1) << 32

    /// The counters of each interface, by its index.
    typealias Read = [UInt32: Counters]

    private let source: () -> [UInt32: Interface]?
    private let list: () -> [Listed]
    private var last: (time: ContinuousClock.Instant, counters: Read)?
    /// The names of the listed interfaces that count, and the interfaces
    /// (index and name) that were up at the reads of the list since the last
    /// reset.
    private var hardware: Set<String> = []
    private var known: Set<String>?

    init(
        source: @escaping () -> [UInt32: Interface]? = NetworkReader.interfaceCounters,
        list: @escaping () -> [Listed] = NetworkReader.listedInterfaces
    ) {
        self.source = source
        self.list = list
    }

    func reset() {
        last = nil
        known = nil
    }

    func read(at now: ContinuousClock.Instant) async -> Rate? {
        let counters = source().flatMap(counted)
        let previous = last
        last = counters.map { (now, $0) }
        guard let counters, let previous else { return nil }
        return Self.rate(from: previous.counters, to: counters, over: now - previous.time)
    }

    /// The counters of the interfaces of `interfaces` that count. Reads the
    /// list again when an interface comes up that was not up at an earlier
    /// read of the list. Nil when the list is empty.
    private func counted(_ interfaces: [UInt32: Interface]) -> Read? {
        let up = Set(interfaces.map { "\($0.key) \($0.value.name)" })
        if known.map({ !up.isSubset(of: $0) }) ?? true {
            hardware = Self.counted(list())
            guard !hardware.isEmpty else {
                known = nil
                return nil
            }
            known = up.union(known ?? [])
        }
        return interfaces.filter { hardware.contains($0.value.name) || Self.isPeerToPeer($0.value.name) }.mapValues(\.counters)
    }

    /// The peer-to-peer Wi-Fi of AirDrop and Sidecar: `awdl` and `llw`.
    static func isPeerToPeer(_ name: String) -> Bool {
        name.hasPrefix("awdl") || name.hasPrefix("llw")
    }

    /// The interfaces that SystemConfiguration lists, with a BSD name.
    nonisolated static func listedInterfaces() -> [Listed] {
        let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        return all.compactMap { interface in
            guard let name = SCNetworkInterfaceGetBSDName(interface) as String?,
                  let type = SCNetworkInterfaceGetInterfaceType(interface) as String?
            else { return nil }
            return Listed(name: name, type: type)
        }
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

    /// The names and counters of the interfaces that are up and are not
    /// loopback. The name is in the link address after each message.
    nonisolated static func interfaceCounters() -> [UInt32: Interface]? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 else { return nil }

        var counters: [UInt32: Interface] = [:]
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                let size = Int(header.ifm_msglen)
                guard size > 0 else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= length {
                    let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    let flags = message.ifm_flags
                    let link = offset + MemoryLayout<if_msghdr2>.size
                    if flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, link + MemoryLayout<sockaddr_dl>.size <= offset + size {
                        let address = raw.loadUnaligned(fromByteOffset: link, as: sockaddr_dl.self)
                        let nameStart = link + 8
                        let nameLength = Int(address.sdl_nlen)
                        guard Int32(address.sdl_family) == AF_LINK, nameStart + nameLength <= offset + size else {
                            offset += size
                            continue
                        }
                        let name = String(decoding: raw[nameStart ..< nameStart + nameLength], as: UTF8.self)
                        counters[UInt32(message.ifm_index)] = Interface(name: name, counters: Counters(
                            received: message.ifm_data.ifi_ibytes,
                            sent: message.ifm_data.ifi_obytes,
                            packetsIn: message.ifm_data.ifi_ipackets,
                            packetsOut: message.ifm_data.ifi_opackets
                        ))
                    }
                }
                offset += size
            }
        }
        return counters
    }
}
