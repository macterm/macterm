import Foundation
@testable import Macterm
import Testing

@MainActor
struct DiskReaderTests {
    @Test
    func it_reads_the_space_of_the_volume_of_a_folder() async throws {
        let folder = FileManager.default.temporaryDirectory
        let space = try #require(await DiskReader(folder: folder).read(at: .now))
        #expect(space.total > 0)
        #expect(space.available >= 0)
        #expect(space.available <= space.total)
    }

    @Test
    func a_folder_that_is_not_there_gives_no_space() async {
        let folder = URL(fileURLWithPath: "/nonexistent-\(UInt32.random(in: 0 ... .max))")
        #expect(await DiskReader(folder: folder).read(at: .now) == nil)
        #expect(DiskReader.volume(of: folder) == nil)
    }

    @Test
    func two_folders_on_one_volume_share_a_sampler() throws {
        let samplers = SystemSamplers()
        let home = FileManager.default.homeDirectoryForCurrentUser
        let first = try #require(samplers.disk(for: home))
        let second = try #require(samplers.disk(for: home.appending(path: "Library")))
        #expect(first === second)
    }
}
