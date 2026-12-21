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

    @Test
    func a_counter_that_goes_down_gives_no_rate_for_that_step() {
        let old: NetworkReader.Read = [4: Counters(received: 5000, sent: 500)]
        let new: NetworkReader.Read = [4: Counters(received: 100, sent: 600)]
        #expect(NetworkReader.rate(from: old, to: new, over: .seconds(2)) == nil)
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
