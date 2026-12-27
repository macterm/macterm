@testable import Macterm
import Testing

@MainActor
struct CPUReaderTests {
    typealias Ticks = CPUReader.Ticks

    @Test
    func the_first_read_gives_no_load() async {
        var reads: [[Ticks]] = [
            [Ticks(user: 10, system: 10, idle: 80, nice: 0)],
            [Ticks(user: 40, system: 20, idle: 140, nice: 0)],
        ]
        let reader = CPUReader(source: { reads.removeFirst() }, loadAverage: { [1, 2, 3] })
        #expect(await reader.read(at: .now) == nil)
        #expect(await reader.read(at: .now) == CPUReader.Load(usage: 0.4, cores: 1, loadAverage: [1, 2, 3]))
    }

    @Test
    func a_reset_starts_a_new_difference() async {
        let reader = CPUReader(source: { [Ticks(user: 1, system: 1, idle: 1, nice: 0)] }, loadAverage: { [] })
        _ = await reader.read(at: .now)
        reader.reset()
        #expect(await reader.read(at: .now) == nil)
    }

    @Test
    func the_load_counts_all_cores() {
        let old = [Ticks(user: 0, system: 0, idle: 0, nice: 0), Ticks(user: 0, system: 0, idle: 0, nice: 0)]
        let new = [Ticks(user: 100, system: 0, idle: 0, nice: 0), Ticks(user: 0, system: 0, idle: 100, nice: 0)]
        #expect(CPUReader.load(from: old, to: new) == CPUReader.Load(usage: 0.5, cores: 2))
    }

    @Test
    func a_counter_that_goes_down_gives_no_load() {
        let old = [Ticks(user: 50, system: 0, idle: 50, nice: 0)]
        let new = [Ticks(user: 10, system: 0, idle: 100, nice: 0)]
        #expect(CPUReader.load(from: old, to: new) == nil)
        #expect(CPUReader.load(from: old, to: old) == nil)
        #expect(CPUReader.load(from: old, to: old + old) == nil)
    }

    @Test
    func the_system_gives_ticks_for_each_core() throws {
        let ticks = try #require(CPUReader.processorTicks())
        #expect(!ticks.isEmpty)
        #expect(ticks.allSatisfy { $0.total > 0 })
    }
}
