import Foundation
@testable import Macterm
import Testing

@MainActor
struct DiskReaderTests {
    // MARK: - This Mac

    @Test
    func it_reads_the_space_of_the_volume_of_a_folder() async {
        let folder = FileManager.default.temporaryDirectory
        let reading = await DiskReader(folder: folder).read(at: .now)
        guard case let .space(space) = reading else {
            Issue.record("no space: \(String(describing: reading))")
            return
        }
        #expect(space.total > 0)
        #expect(space.available >= 0)
        #expect(space.available <= space.total)
        #expect(space.volumeName?.isEmpty == false)
    }

    @Test
    func a_folder_that_is_not_there_gives_no_space() async {
        let folder = URL(fileURLWithPath: "/nonexistent-\(UInt32.random(in: 0 ... .max))")
        #expect(await DiskReader(folder: folder).read(at: .now) == .unreadable)
        #expect(DiskReader.volume(of: folder) == nil)
    }

    /// ExFAT gives 0 for important use on a volume with free space.
    @Test
    func a_volume_with_no_space_for_important_use_gives_its_plain_free_space() {
        #expect(DiskReader.available(important: 300, plain: 200) == 300)
        #expect(DiskReader.available(important: 0, plain: 200) == 200)
        #expect(DiskReader.available(important: nil, plain: 200) == 200)
        #expect(DiskReader.available(important: 0, plain: 0) == 0)
        #expect(DiskReader.available(important: nil, plain: nil) == nil)
    }

    @Test
    func two_folders_on_one_volume_share_a_sampler() async {
        let samplers = SystemSamplers()
        let home = FileManager.default.homeDirectoryForCurrentUser
        let first = await samplers.disk(for: home)
        let second = await samplers.disk(for: home.appending(path: "Library"))
        #expect(first === second)
    }

    @Test
    func each_folder_on_each_host_has_its_own_sampler() {
        let samplers = SystemSamplers()
        let first = samplers.disk(destination: "me@box", directory: "~/app")
        #expect(first === samplers.disk(destination: "me@box", directory: "~/app"))
        #expect(first !== samplers.disk(destination: "me@box", directory: "/data"))
        #expect(first !== samplers.disk(destination: "other", directory: "~/app"))
        #expect(first.cadence == .seconds(30))
    }

    /// UI review 1487: the slow cards of a host read at once at each change
    /// of its link. This Mac has no link.
    @Test
    func the_disk_and_the_ports_of_a_host_follow_its_link() async {
        let samplers = SystemSamplers()
        #expect(samplers.disk(destination: "me@box", directory: "~/app").hasTrigger)
        #expect(samplers.hostPorts(of: UUID(), on: "me@box", in: TestModel.appState()).hasTrigger)
        let local = await samplers.disk(for: FileManager.default.temporaryDirectory)
        #expect(!local.hasTrigger)
    }

    // MARK: - A host

    private static func result(_ output: String, code: UInt8?) -> MactermProtocol.CommandRun.Result {
        MactermProtocol.CommandRun.Result(output: ProtocolBin(Data(output.utf8)), code: code)
    }

    private static let gnu = """
    Filesystem     1024-blocks      Used Available Capacity Mounted on
    /dev/sda1        102400000  61440000  35840000      64% /
    """

    @Test
    func a_host_reads_through_its_server_with_the_folder_as_an_argument() async {
        var calls: [([String], String, Duration)] = []
        let reader = DiskReader(destination: "me@box", directory: "~/a; b") { argv, destination, timeout in
            calls.append((argv, destination, timeout))
            return Self.result(Self.gnu, code: 0)
        } link: { _ in .connected }
        #expect(await reader.read(at: .now) == .space(.init(
            available: 35_840_000 * 1024, total: 102_400_000 * 1024, volumeName: "/"
        )))
        #expect(calls.count == 1)
        #expect(calls.first?.0 == ["/bin/sh", "-c", HostCommands.diskProbeScript, "sh", "~/a; b"])
        #expect(calls.first?.1 == "me@box")
    }

    @Test
    func a_host_with_no_answer_is_not_a_folder_that_does_not_read() async {
        #expect(await DiskReader(destination: "box", directory: "/") { _, _, _ in nil } link: { _ in .unreachable }
            .read(at: .now) == .unreachable)
        #expect(await DiskReader(destination: "box", directory: "/") { _, _, _ in nil } link: { _ in .noServer }
            .read(at: .now) == .noServer)
        // 2: the folder is not there. No code: a signal ended the command.
        #expect(DiskReader.hostReading(code: 2, output: "") == .unreadable)
        #expect(DiskReader.hostReading(code: nil, output: Self.gnu) == .unreadable)
        #expect(DiskReader.hostReading(code: 0, output: "df: no file systems processed") == .unreadable)
    }

    @Test
    func a_connect_keeps_the_reason_of_the_read_before() async {
        var link = HostLink.Status.connecting
        var result: MactermProtocol.CommandRun.Result?
        let reader = DiskReader(destination: "box", directory: "/") { _, _, _ in result } link: { _ in link }
        #expect(await reader.read(at: .now) == nil)
        link = .unreachable
        #expect(await reader.read(at: .now) == .unreachable)
        link = .connecting
        #expect(await reader.read(at: .now) == .unreachable)
        result = Self.result(Self.gnu, code: 0)
        link = .connected
        _ = await reader.read(at: .now)
        result = nil
        link = .connecting
        #expect(await reader.read(at: .now) == nil)
    }

    // MARK: - df

    private static func space(_ available: Int64, _ total: Int64, _ mount: String) -> DiskReader.Space {
        DiskReader.Space(available: available * 1024, total: total * 1024, volumeName: mount)
    }

    @Test
    func the_parser_reads_busybox_and_macos() {
        let busybox = """
        Filesystem           1024-blocks    Used Available Capacity Mounted on
        overlay               61202244  18339076  39721844  32% /
        """
        #expect(DiskReader.parse(df: busybox) == Self.space(39_721_844, 61_202_244, "/"))
        let macOS = """
        Filesystem   1024-blocks      Used Available Capacity  Mounted on
        /dev/disk3s5   971319460 764256220 154422808    84%    /System/Volumes/Data
        """
        #expect(DiskReader.parse(df: macOS) == Self.space(154_422_808, 971_319_460, "/System/Volumes/Data"))
    }

    @Test
    func the_parser_reads_a_long_device_on_a_line_of_its_own() {
        let wrapped = """
        Filesystem           1024-blocks    Used Available Capacity Mounted on
        /dev/mapper/ubuntu--vg-ubuntu--lv-with-a-long-name
                              61202244  18339076  39721844  32% /srv
        """
        #expect(DiskReader.parse(df: wrapped) == Self.space(39_721_844, 61_202_244, "/srv"))
    }

    @Test
    func the_parser_reads_names_with_spaces_and_numbers() {
        let output = """
        Filesystem 1024-blocks Used Available Capacity Mounted on
        //me@nas/My 100 200 Files 5000 1000 4000 20% /Volumes/My 100 200 Files
        """
        #expect(DiskReader.parse(df: output) == Self.space(4000, 5000, "/Volumes/My 100 200 Files"))
    }

    @Test
    func a_full_volume_has_no_negative_space_and_a_volume_with_no_size_does_not_read() {
        let header = "Filesystem 1024-blocks Used Available Capacity Mounted on\n"
        #expect(DiskReader.parse(df: header + "/dev/ada0 1000 1080 -80 108% /") == Self.space(0, 1000, "/"))
        #expect(DiskReader.parse(df: header + "map auto_home 0 0 0 100% /home") == nil)
        #expect(DiskReader.parse(df: header + "none 0 0 0 - /proc") == nil)
        #expect(DiskReader.parse(df: header + "/dev/sda1 - - - - /") == nil)
        #expect(DiskReader.parse(df: header) == nil)
        #expect(DiskReader.parse(df: "") == nil)
        #expect(DiskReader.parse(df: header + "x \(Int64.max) 1 1 1% /") == nil)
    }

    // MARK: - The cadence

    /// One read at once and one each 30 s, and none while the gate is closed.
    @Test
    func it_reads_each_30_seconds_and_only_while_the_card_is_visible() async throws {
        let clock = SystemSamplerTests.FakeClock()
        var answers: [DiskReader.Reading] = [.space(.init(available: 1, total: 2, volumeName: nil)), .unreachable]
        let reader = DiskReader { answers.isEmpty ? .unreadable : answers.removeFirst() }
        let sampler = SystemSampler(reader: reader, cadence: DiskReader.cadence, clock: clock, observesSystem: false)
        func waitFor(_ condition: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(5)
            while !condition(), Date() < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(condition(), "timed out")
        }
        let open = LockedBox(true)
        let id = sampler.acquire { open.value }
        try await waitFor { sampler.reads == 1 && clock.sleeping == 1 }
        clock.advance(by: .seconds(29))
        try await Task.sleep(for: .milliseconds(20))
        #expect(sampler.reads == 1)
        clock.advance(by: .seconds(1))
        try await waitFor { sampler.reads == 2 && clock.sleeping == 1 }
        #expect(sampler.recentReadings == [.space(.init(available: 1, total: 2, volumeName: nil)), .unreachable])

        open.mutate { $0 = false }
        clock.advance(by: .seconds(30))
        try await waitFor { sampler.isWaiting }
        #expect(sampler.reads == 2)
        clock.advance(by: .seconds(61))
        // The first reading is now older than two minutes.
        #expect(sampler.recentReadings == [.unreachable])
        sampler.release(id)
    }
}
