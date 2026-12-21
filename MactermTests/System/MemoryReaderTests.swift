@testable import Macterm
import Testing

@MainActor
struct MemoryReaderTests {
    @Test
    func used_is_app_wired_and_compressed() {
        let pages = MemoryReader.Pages(pageSize: 16, internal: 10, purgeable: 2, wired: 3, compressed: 4, free: 5)
        let use = MemoryReader.use(total: 1000, pages: pages, pressure: 2)
        #expect(use.app == 128)
        #expect(use.wired == 48)
        #expect(use.compressed == 64)
        #expect(use.free == 80)
        #expect(use.used == 240)
        #expect(use.pressure == .warning)
    }

    @Test
    func an_unknown_pressure_level_gives_no_level() {
        #expect(MemoryReader.Pressure(kernelLevel: 1) == .normal)
        #expect(MemoryReader.Pressure(kernelLevel: 4) == .critical)
        #expect(MemoryReader.Pressure(kernelLevel: 3) == nil)
    }

    @Test
    func the_system_gives_its_memory() async throws {
        let use = try #require(await MemoryReader().read(at: .now))
        #expect(use.total > 0)
        #expect(use.used > 0)
        #expect(use.used <= use.total)
    }
}
