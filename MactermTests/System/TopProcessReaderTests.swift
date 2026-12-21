import Darwin
@testable import Macterm
import Testing

@MainActor
struct TopProcessReaderTests {
    typealias Usage = TopProcessReader.Usage

    @Test
    func the_first_read_gives_no_processes() async {
        var reads: [TopProcessReader.Read] = [
            [10: Usage(name: "node", cpuNanoseconds: 0)],
            [10: Usage(name: "node", cpuNanoseconds: 1_000_000_000)],
        ]
        let reader = TopProcessReader { reads.removeFirst() }
        #expect(await reader.read(at: start) == nil)
        let top = await reader.read(at: start + .seconds(2))
        #expect(top == [TopProcessReader.Process(pid: 10, name: "node", percent: 50)])
    }

    let start = ContinuousClock.now

    @Test
    func the_busiest_three_come_first_and_a_new_or_reused_pid_is_not_counted() throws {
        let old: TopProcessReader.Read = [
            1: Usage(name: "a", cpuNanoseconds: 0),
            2: Usage(name: "b", cpuNanoseconds: 0),
            3: Usage(name: "c", cpuNanoseconds: 0),
            4: Usage(name: "d", cpuNanoseconds: 0),
            5: Usage(name: "reused", cpuNanoseconds: 9_000_000_000),
        ]
        let new: TopProcessReader.Read = [
            1: Usage(name: "a", cpuNanoseconds: 100_000_000),
            2: Usage(name: "b", cpuNanoseconds: 2_000_000_000),
            3: Usage(name: "c", cpuNanoseconds: 500_000_000),
            4: Usage(name: "d", cpuNanoseconds: 300_000_000),
            5: Usage(name: "reused", cpuNanoseconds: 1_000_000),
            6: Usage(name: "new", cpuNanoseconds: 5_000_000_000),
        ]
        let top = try #require(TopProcessReader.top(from: old, to: new, over: .seconds(1)))
        #expect(top.map(\.name) == ["b", "c", "d"])
        #expect(top.first?.percent == 200)
    }

    @Test
    func the_system_lists_this_process() {
        let usage = TopProcessReader.processUsage()
        #expect(usage[getpid()] != nil)
    }
}
