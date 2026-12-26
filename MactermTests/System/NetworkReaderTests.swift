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

    /// The system gives an app 32-bit counters: a value that goes down
    /// with no change of the interface is one wrap (UI review 1281).
    @Test
    func a_counter_that_wraps_is_counted_through_the_wrap() {
        let top = UInt64(UInt32.max) + 1
        let old: NetworkReader.Read = [4: Counters(received: top - 300_000_000, sent: top - 1000, lastChange: 7)]
        let new: NetworkReader.Read = [4: Counters(received: 360_000_000, sent: 1000, lastChange: 7)]
        #expect(NetworkReader.rate(from: old, to: new, over: .seconds(2)) == NetworkReader.Rate(received: 330_000_000, sent: 1000))
    }

    /// An interface that went down and came back has a new last change:
    /// its counters started again, which is not a wrap. Only that interface
    /// is left out of the step.
    @Test
    func an_interface_that_started_again_is_not_a_wrap() {
        let old: NetworkReader.Read = [
            4: Counters(received: 5000, sent: 500, lastChange: 7),
            6: Counters(received: 0, sent: 0, lastChange: 3),
        ]
        let new: NetworkReader.Read = [
            4: Counters(received: 100, sent: 600, lastChange: 9),
            6: Counters(received: 800, sent: 400, lastChange: 3),
        ]
        #expect(NetworkReader.rate(from: old, to: new, over: .seconds(2)) == NetworkReader.Rate(received: 400, sent: 200))
    }

    /// Two wraps between two reads look as one wrap, or as no wrap. They
    /// are possible only in a step longer than `wrapWindow`, which gives no
    /// rate, also when the counter went up.
    @Test
    func a_step_in_which_a_counter_could_wrap_twice_gives_no_rate() {
        let long = NetworkReader.wrapWindow + .seconds(1)
        let wrapped: (NetworkReader.Read, NetworkReader.Read) = (
            [4: Counters(received: UInt64(UInt32.max) - 10, sent: 0)],
            [4: Counters(received: 10, sent: 0)]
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
