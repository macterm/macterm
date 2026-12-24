import Foundation
@testable import Macterm
import Testing

/// The block reader on a link in memory (`FakeServerLink`).
@MainActor
struct RemoteFileReaderTests {
    /// Files of a host, and each `file.read` that came.
    private struct Host {
        var files: [String: (data: Data, modified: Int64)] = [:]
        var reads: [MactermProtocol.FileRead.Args] = []
        var error = "not_found"
        /// Runs before each answer.
        var onRead: (@Sendable (inout Host) -> Void)?
    }

    private let host = LockedBox(Host())

    private func link() -> FakeServerLink {
        FakeServerLink { [host] method, args in
            guard method == MactermProtocol.FileRead.name, let args = args as? MactermProtocol.FileRead.Args else {
                throw ServerClientError.protocolError
            }
            var state = host.value
            state.reads.append(args)
            state.onRead?(&state)
            host.mutate { [state] in $0 = state }
            guard let file = state.files[String(decoding: args.path.bytes, as: UTF8.self)] else {
                throw ProtocolControlError.errorResponse(.init(code: state.error, message: "no"))
            }
            let part = file.data.dropFirst(Int(args.offset)).prefix(Int(args.length))
            return MactermProtocol.FileRead.Result(
                data: ProtocolBin(Data(part)), size: UInt64(file.data.count), modifiedNs: file.modified
            )
        }
    }

    private func reader(memoryLimit: Int = RemoteFileReader.memoryLimit) -> RemoteFileReader {
        let link = link()
        return RemoteFileReader(memoryLimit: memoryLimit) { link }
    }

    private func add(_ path: String, _ data: Data, modified: Int64 = 1) {
        host.mutate { $0.files[path] = (data, modified) }
    }

    private func pattern(_ count: Int) -> Data {
        Data((0 ..< count).map { UInt8(truncatingIfNeeded: $0 / 1000) })
    }

    // MARK: The whole file

    @Test
    func a_whole_file_comes_in_requests_of_at_most_1_mib() async throws {
        let data = pattern(3 << 20)
        add("/a.md", data)
        #expect(try await reader().data("/a.md", limit: 5_000_000) == data)
        let reads = host.value.reads
        #expect(reads.count > 3)
        #expect(reads.allSatisfy { $0.length <= UInt32(RemoteFileReader.blockSize) })
        #expect(reads.first?.length == UInt32(RemoteFileReader.firstLength))
    }

    @Test
    func an_empty_file_is_empty() async throws {
        add("/a.md", Data())
        #expect(try await reader().data("/a.md", limit: 10).isEmpty)
    }

    @Test
    func a_file_over_the_limit_stops_after_one_request() async throws {
        add("/a.md", pattern(2 << 20))
        await #expect(throws: RemoteFileReader.Failure.tooLarge) { try await reader().data("/a.md", limit: 1 << 20) }
        #expect(host.value.reads.count == 1)
    }

    @Test
    func a_file_that_changes_during_the_read_is_read_again() async throws {
        add("/a.md", pattern(1 << 20))
        let new = Data(repeating: 7, count: 1 << 20)
        host.mutate { host in
            host.onRead = { state in
                if state.reads.count == 2 { state.files["/a.md"] = (new, 2) }
            }
        }
        #expect(try await reader().data("/a.md", limit: 5_000_000) == new)
    }

    @Test
    func a_cancelled_read_sends_no_more_requests() async throws {
        add("/a.md", pattern(4 << 20))
        add("/b.md", Data("# B".utf8))
        host.mutate { $0.onRead = { _ in Thread.sleep(forTimeInterval: 0.05) } }
        let reader = reader()
        let read = Task { try await reader.data("/a.md", limit: 5_000_000) }
        #expect(try await MarkdownMediaTests.poll { !host.value.reads.isEmpty })
        read.cancel()
        #expect(try await reader.data("/b.md", limit: 10) == Data("# B".utf8))
        await #expect(throws: CancellationError.self) { try await read.value }
        #expect(host.value.reads.count <= 4)
    }

    @Test
    func a_video_that_waits_for_the_host_stops_with_its_cell() async {
        let reader = RemoteFileReader { nil }
        let open = Task { await MarkdownRemoteVideo.open(RemoteFile(destination: "box", path: "/a.mp4"), files: reader) }
        open.cancel()
        #expect(await open.value == nil)
    }

    @Test
    func a_request_grows_on_a_fast_link_and_shrinks_on_a_slow_one() {
        typealias Reader = RemoteFileReader
        #expect(Reader.nextLength(after: 128 << 10, took: .milliseconds(10)) == 256 << 10)
        #expect(Reader.nextLength(after: Reader.blockSize, took: .milliseconds(10)) == Reader.blockSize)
        #expect(Reader.nextLength(after: 128 << 10, took: .milliseconds(500)) == 128 << 10)
        #expect(Reader.nextLength(after: 128 << 10, took: .seconds(2)) == 64 << 10)
        #expect(Reader.nextLength(after: Reader.shortestLength, took: .seconds(2)) == Reader.shortestLength)
    }

    // MARK: Failures

    @Test
    func each_failure_says_what_the_view_shows() async {
        let none = RemoteFileReader { nil }
        #expect(await MarkdownFile.read("/a.md", from: none) == .notConnected)
        let ended = link()
        ended.close()
        #expect(await MarkdownFile.read("/a.md", from: RemoteFileReader { ended }) == .notConnected)
        #expect(await MarkdownFile.read("/a.md", from: reader()) == .unreadable)
        host.mutate { $0.error = "unknown_method" }
        #expect(await MarkdownFile.read("/a.md", from: reader()) == .needsServer)
    }

    @Test
    func a_document_has_the_limits_of_a_local_one() async {
        add("/a.md", Data("# A".utf8))
        add("/zero.md", Data([65, 0, 66]))
        add("/large.md", Data(repeating: 65, count: MarkdownFile.sizeLimit + 1))
        #expect(await MarkdownFile.read("/a.md", from: reader()) == .text("# A"))
        #expect(await MarkdownFile.read("/zero.md", from: reader()) == .notText)
        #expect(await MarkdownFile.read("/large.md", from: reader()) == .tooLarge)
    }

    @Test
    func a_video_over_100_mib_does_not_open() async {
        let count = MarkdownMediaLoader.videoLimit + 1
        add("/a.mp4", Data(count: count))
        let file = RemoteFile(destination: "box", path: "/a.mp4")
        #expect(await MarkdownRemoteVideo.open(file, files: reader()) == nil)
        add("/a.mp4", Data(count: count - 1))
        #expect(await MarkdownRemoteVideo.open(file, files: reader()) != nil)
    }

    // MARK: Blocks

    @Test
    func a_block_is_read_once_and_the_oldest_goes_at_the_limit() async throws {
        let data = pattern(3 << 20)
        add("/a.mp4", data)
        let reader = reader(memoryLimit: 2 << 20)
        let info = try await reader.info("/a.mp4")
        #expect(info.size == data.count)
        let block = RemoteFileReader.blockSize

        #expect(try await reader.bytes("/a.mp4", info, at: 10) == data[10 ..< block])
        let count = host.value.reads.count
        #expect(try await reader.bytes("/a.mp4", info, at: 500) == data[500 ..< block])
        #expect(host.value.reads.count == count)

        #expect(try await reader.bytes("/a.mp4", info, at: block) == data[block ..< 2 * block])
        // The first block is the one used last, so the second one goes.
        _ = try await reader.bytes("/a.mp4", info, at: 0)
        #expect(try await reader.bytes("/a.mp4", info, at: 2 * block) == data[(2 * block)...])
        #expect(await reader.memory == 2 << 20)
        let kept = host.value.reads.count
        _ = try await reader.bytes("/a.mp4", info, at: 0)
        #expect(host.value.reads.count == kept)
        _ = try await reader.bytes("/a.mp4", info, at: block)
        #expect(host.value.reads.count > kept)

        #expect(try await reader.bytes("/a.mp4", info, at: data.count).isEmpty)
    }

    @Test
    func a_video_that_changed_gives_no_bytes_of_the_new_file() async throws {
        add("/a.mp4", pattern(1000))
        let reader = reader()
        let info = try await reader.info("/a.mp4")
        add("/a.mp4", pattern(1000), modified: 2)
        await #expect(throws: RemoteFileReader.Failure.changed) { try await reader.bytes("/a.mp4", info, at: 0) }
    }

    // MARK: Paths

    @Test(arguments: ["box", "me@box", "me@10.0.0.1", "my_host.example"])
    func a_url_keeps_the_host_and_the_path(destination: String) {
        let file = RemoteFile(destination: destination, path: "/srv/a b/한#1?.md")
        #expect(RemoteFile(file.url) == file)
        #expect(!file.url.isFileURL)
        #expect(file.url.pathExtension == "md")
        #expect(RemoteFile(URL(filePath: "/srv/a.md")) == nil)
    }

    @Test
    func a_path_shows_with_its_host_and_no_user() {
        #expect(RemoteFile(destination: "me@box", path: "/srv/a.md").displayPath == "box:/srv/a.md")
        #expect(RemoteFile(destination: "box", path: "/srv/a.md").displayPath == "box:/srv/a.md")
    }

    @Test
    func a_path_joins_its_folder_with_no_look_at_this_mac() {
        #expect(RemoteFile.path("../b/./c.md", in: "/private/tmp/a") == "/private/tmp/b/c.md")
        #expect(RemoteFile.path("/x//y.md", in: "/a") == "/x/y.md")
        #expect(RemoteFile.path("../../../c.md", in: "/a") == "/c.md")
    }

    @Test
    func a_link_and_an_image_of_a_host_file_stay_on_its_host() {
        let document = RemoteFile(destination: "me@box", path: "/srv/docs/a.md").url
        func file(_ path: String) -> RemoteFile {
            RemoteFile(destination: "me@box", path: path)
        }
        #expect(MarkdownLink("../b.md#c", from: document) == .document(file("/srv/b.md").url, anchor: "c"))
        #expect(MarkdownLink("file:///etc/x.txt", from: document) == .file(file("/etc/x.txt").url))
        #expect(MarkdownMedia.Source("a%20b.png", from: document) == .host(file("/srv/docs/a b.png")))
        #expect(MarkdownMedia.Source("http://x.test/a.png", from: document) == nil)
    }
}
