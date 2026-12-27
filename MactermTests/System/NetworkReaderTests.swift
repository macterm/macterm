import Darwin
@testable import Macterm
import Testing

@MainActor
struct NetworkReaderTests {
    typealias Counters = NetworkReader.Counters

    @Test
    func the_first_read_gives_no_rate() async {
        var reads: [NetworkReader.Read] = [
            [4: Counters(received: 1000, sent: 100)],
            [4: Counters(received: 5000, sent: 500)],
        ]
        let reader = NetworkReader { reads.removeFirst() }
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
    }
}
