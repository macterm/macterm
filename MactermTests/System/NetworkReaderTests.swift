import Darwin
@testable import Macterm
import Testing

@MainActor
struct NetworkReaderTests {
    typealias Counters = NetworkReader.Counters
    typealias Interface = NetworkReader.Interface
    typealias Listed = NetworkReader.Listed

    // MARK: - Which interfaces count (issue 1294)

    /// The hardware ports count: Wi-Fi, Ethernet, a USB or Thunderbolt
    /// adapter and an iPhone over USB, which SystemConfiguration lists as
    /// Ethernet. A bridge, a bond and a VLAN carry the traffic of their
    /// members, which count, so they do not.
    @Test
    func the_hardware_ports_count_and_what_is_made_of_them_does_not() {
        let listed = [
            Listed(name: "en0", type: "IEEE80211"),
            Listed(name: "en1", type: "Ethernet"),
            Listed(name: "en2", type: "Ethernet"),
            Listed(name: "en7", type: "Ethernet"),
            Listed(name: "en9", type: "Bluetooth"),
            Listed(name: "bridge0", type: "Bridge"),
            Listed(name: "bond0", type: "Bond"),
            Listed(name: "vlan0", type: "VLAN"),
        ]
        #expect(NetworkReader.counted(listed) == ["en0", "en1", "en2", "en7", "en9"])
    }

    /// The tunnel of a VPN and the bridge and `vmenet` of a VM are not in
    /// SystemConfiguration's list: their traffic counts on en0, or stays in
    /// the Mac. AWDL is not in the list either, but its traffic (AirDrop)
    /// goes to another device and no other interface counts it, so it
    /// counts.
    @Test
    func a_vpn_and_a_vm_do_not_count_again_and_airdrop_counts() async {
        func read(_ step: UInt64) -> [UInt32: Interface] {
            [
                6: Interface(name: "en0", counters: Counters(received: step * 1000, sent: step * 100, packetsIn: step, packetsOut: step)),
                20: Interface(name: "utun4", counters: Counters(received: step * 900, sent: step * 90, packetsIn: step, packetsOut: step)),
                25: Interface(
                    name: "bridge100",
                    counters: Counters(received: step * 50, sent: step * 3000, packetsIn: step, packetsOut: step)
                ),
                26: Interface(
                    name: "vmenet0",
                    counters: Counters(received: step * 50, sent: step * 3000, packetsIn: step, packetsOut: step)
                ),
                9: Interface(name: "awdl0", counters: Counters(received: step * 7, sent: step * 7, packetsIn: step, packetsOut: step)),
            ]
        }
        var step: UInt64 = 0
        let reader = NetworkReader(source: { step += 1
            return read(step)
        }, list: { [Listed(name: "en0", type: "IEEE80211")] })
        let start = ContinuousClock.now
        _ = await reader.read(at: start)
        #expect(await reader.read(at: start + .seconds(1)) == NetworkReader.Rate(received: 1007, sent: 107))
    }

    /// A bridge that joins two real ports does not change the count: its
    /// members count, and the bridge does not count again.
    @Test
    func the_members_of_a_bridge_still_count() async {
        func read(_ step: UInt64) -> [UInt32: Interface] {
            [
                4: Interface(name: "en1", counters: Counters(received: step * 400, sent: step * 300, packetsIn: step, packetsOut: step)),
                5: Interface(name: "en2", counters: Counters(received: step * 300, sent: step * 400, packetsIn: step, packetsOut: step)),
                8: Interface(
                    name: "bridge0",
                    counters: Counters(received: step * 700, sent: step * 700, packetsIn: step, packetsOut: step)
                ),
            ]
        }
        var step: UInt64 = 0
        let listed = [Listed(name: "en1", type: "Ethernet"), Listed(name: "en2", type: "Ethernet"), Listed(name: "bridge0", type: "Bridge")]
        let reader = NetworkReader(source: { step += 1
            return read(step)
        }, list: { listed })
        let start = ContinuousClock.now
        _ = await reader.read(at: start)
        #expect(await reader.read(at: start + .seconds(1)) == NetworkReader.Rate(received: 700, sent: 700))
    }

    /// The list is read at the first read, not at each read, and again when
    /// an interface comes up that was not up before: an adapter plugged in
    /// while the card shows starts to count.
    @Test
    func an_adapter_plugged_in_starts_to_count_and_the_list_is_not_read_at_each_read() async {
        var listReads = 0
        var adapter = false
        var step: UInt64 = 0
        let reader = NetworkReader(
            source: {
                step += 1
                var interfaces: [UInt32: Interface] = [6: Interface(
                    name: "en0",
                    counters: Counters(received: step * 1000, sent: step * 100)
                )]
                if adapter { interfaces[30] = Interface(name: "en8", counters: Counters(received: step * 5000, sent: step * 500)) }
                return interfaces
            },
            list: {
                listReads += 1
                return [Listed(name: "en0", type: "IEEE80211")] + (adapter ? [Listed(name: "en8", type: "Ethernet")] : [])
            }
        )
        let start = ContinuousClock.now
        _ = await reader.read(at: start)
        #expect(await reader.read(at: start + .seconds(1)) == NetworkReader.Rate(received: 1000, sent: 100))
        #expect(await reader.read(at: start + .seconds(2)) == NetworkReader.Rate(received: 1000, sent: 100))
        #expect(listReads == 1)
        adapter = true
        #expect(await reader.read(at: start + .seconds(3)) == NetworkReader.Rate(received: 1000, sent: 100))
        #expect(listReads == 2)
        #expect(await reader.read(at: start + .seconds(4)) == NetworkReader.Rate(received: 6000, sent: 600))
        #expect(listReads == 2)
    }

    /// An empty list (SystemConfiguration gave nothing) gives no value and
    /// is not kept: the next read asks again. A reset reads the list again.
    @Test
    func an_empty_list_gives_no_value_and_is_read_again() async {
        var listed: [Listed] = []
        var listReads = 0
        var step: UInt64 = 0
        let reader = NetworkReader(
            source: {
                step += 1
                return [6: Interface(name: "en0", counters: Counters(received: step * 1000, sent: step * 100))]
            },
            list: {
                listReads += 1
                return listed
            }
        )
        let start = ContinuousClock.now
        #expect(await reader.read(at: start) == nil)
        #expect(await reader.read(at: start + .seconds(1)) == nil)
        #expect(listReads == 2)
        listed = [Listed(name: "en0", type: "IEEE80211")]
        _ = await reader.read(at: start + .seconds(2))
        #expect(await reader.read(at: start + .seconds(3)) == NetworkReader.Rate(received: 1000, sent: 100))
        #expect(listReads == 3)
        reader.reset()
        _ = await reader.read(at: start + .seconds(4))
        #expect(listReads == 4)
    }

    // MARK: - The rate

    @Test
    func the_first_read_gives_no_rate() async {
        var reads: [[UInt32: Interface]] = [
            [4: Interface(name: "en0", counters: Counters(received: 1000, sent: 100))],
            [4: Interface(name: "en0", counters: Counters(received: 5000, sent: 500))],
        ]
        let reader = NetworkReader(source: { reads.removeFirst() }, list: { [Listed(name: "en0", type: "IEEE80211")] })
        let start = ContinuousClock.now
        #expect(await reader.read(at: start) == nil)
        #expect(await reader.read(at: start + .seconds(2)) == NetworkReader.Rate(received: 2000, sent: 200))
    }

    /// Counters that go up are always a rate, whatever the state of the
    /// interface says: under traffic, en0 of a VM gets a new
    /// `ifi_lastchange` each second (UI review 1284, where the card showed 0
    /// at every rate).
    @Test
    func counters_that_go_up_are_always_a_rate() {
        var counters = Counters(received: 1000, sent: 100, packetsIn: 10, packetsOut: 5)
        var reads: [NetworkReader.Read] = []
        for _ in 0 ..< 4 {
            reads.append([4: counters])
            counters.received += 160_000_000
            counters.sent += 80_000_000
            counters.packetsIn += 100_000
            counters.packetsOut += 50000
        }
        for (old, new) in zip(reads, reads.dropFirst()) {
            #expect(NetworkReader.rate(from: old, to: new, over: .seconds(2)) == NetworkReader.Rate(received: 80_000_000, sent: 40_000_000))
        }
    }

    /// The system gives an app 32-bit byte counters: a byte counter that
    /// goes down while the packets go up is one wrap (UI review 1281).
    @Test
    func a_byte_counter_that_wraps_is_counted_through_the_wrap() {
        let top = UInt64(UInt32.max) + 1
        let old: NetworkReader.Read = [4: Counters(received: top - 300_000_000, sent: top - 1000, packetsIn: 900, packetsOut: 40)]
        let new: NetworkReader.Read = [4: Counters(received: 360_000_000, sent: 1000, packetsIn: 450_900, packetsOut: 42)]
        #expect(NetworkReader.rate(from: old, to: new, over: .seconds(2)) == NetworkReader.Rate(received: 330_000_000, sent: 1000))
    }

    /// An interface that went away and came back starts its packets again
    /// too, which a wrap of the bytes never does. Only that interface is left
    /// out of the step.
    @Test
    func an_interface_that_started_again_is_not_a_wrap() {
        let old: NetworkReader.Read = [
            4: Counters(received: 5_000_000, sent: 500_000, packetsIn: 9000, packetsOut: 800),
            6: Counters(received: 0, sent: 0),
        ]
        let new: NetworkReader.Read = [
            4: Counters(received: 3000, sent: 600, packetsIn: 4, packetsOut: 2),
            6: Counters(received: 800, sent: 400, packetsIn: 2, packetsOut: 1),
        ]
        #expect(NetworkReader.rate(from: old, to: new, over: .seconds(2)) == NetworkReader.Rate(received: 400, sent: 200))
    }

    /// Bytes that go down with no packet are a doubt: no rate for that
    /// step, never a spike of 4 GiB.
    @Test
    func bytes_that_go_down_with_no_packet_give_no_rate() {
        let old: NetworkReader.Read = [4: Counters(received: 5000, sent: 0, packetsIn: 7, packetsOut: 0)]
        let new: NetworkReader.Read = [4: Counters(received: 4000, sent: 0, packetsIn: 7, packetsOut: 0)]
        #expect(NetworkReader.rate(from: old, to: new, over: .seconds(2)) == nil)
    }

    /// Two wraps between two reads look as one wrap, or as no wrap. They
    /// are possible only in a step longer than `wrapWindow`, which gives no
    /// rate, also when the counter went up.
    @Test
    func a_step_in_which_a_counter_could_wrap_twice_gives_no_rate() {
        let long = NetworkReader.wrapWindow + .seconds(1)
        let wrapped: (NetworkReader.Read, NetworkReader.Read) = (
            [4: Counters(received: UInt64(UInt32.max) - 10, sent: 0, packetsIn: 1)],
            [4: Counters(received: 10, sent: 0, packetsIn: 9)]
        )
        #expect(NetworkReader.rate(from: wrapped.0, to: wrapped.1, over: long) == nil)
        let upward: (NetworkReader.Read, NetworkReader.Read) = (
            [4: Counters(received: 100, sent: 0)],
            [4: Counters(received: 200, sent: 0)]
        )
        #expect(NetworkReader.rate(from: upward.0, to: upward.1, over: long) == nil)
        #expect(NetworkReader.rate(from: upward.0, to: upward.1, over: NetworkReader.wrapWindow) != nil)
    }

    @Test
    func an_interface_in_one_read_only_is_not_counted() {
        let old: NetworkReader.Read = [4: Counters(received: 0, sent: 0), 7: Counters(received: 9000, sent: 9000)]
        let new: NetworkReader.Read = [4: Counters(received: 400, sent: 200), 9: Counters(received: 1, sent: 1)]
        #expect(NetworkReader.rate(from: old, to: new, over: .seconds(2)) == NetworkReader.Rate(received: 200, sent: 100))
    }

    @Test
    func counters_past_32_bits_give_a_rate() {
        let base = UInt64(UInt32.max) - 10
        let old: NetworkReader.Read = [4: Counters(received: base, sent: 0)]
        let new: NetworkReader.Read = [4: Counters(received: base + 1010, sent: 0)]
        #expect(NetworkReader.rate(from: old, to: new, over: .seconds(1)) == NetworkReader.Rate(received: 1010, sent: 0))
    }

    @Test
    func the_system_gives_counters_with_no_loopback() throws {
        let counters = try #require(NetworkReader.interfaceCounters())
        #expect(counters[if_nametoindex("lo0")] == nil)
        // The name comes from the link address after each message: it is
        // the name that the system gives for the index.
        #expect(!counters.isEmpty)
        for (index, interface) in counters {
            var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
            #expect(if_indextoname(index, &name) != nil)
            #expect(interface.name == String(cString: name))
        }
    }
}
