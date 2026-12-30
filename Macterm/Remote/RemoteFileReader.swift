import Foundation

/// A file on an ssh host, for a Markdown pane (design 019 §5). Its URL has
/// a scheme of its own, so no code can take it for a file of this Mac.
struct RemoteFile: Hashable {
    static let scheme = "macterm-host"

    /// The ssh destination (`[user@]host`).
    let destination: String
    /// The absolute path on the host.
    let path: String

    init(destination: String, path: String) {
        self.destination = destination
        self.path = path
    }

    /// Nil for any other URL.
    init?(_ url: URL) {
        guard url.scheme == Self.scheme, let host = url.host(percentEncoded: false) else { return nil }
        let destination = HostCommands.destination(user: url.user(percentEncoded: false), host: host)
        self.init(destination: destination, path: url.path(percentEncoded: false))
    }

    var url: URL {
        var parts = URLComponents()
        parts.scheme = Self.scheme
        parts.host = host
        if host != destination { parts.user = String(destination.dropLast(host.count + 1)) }
        parts.path = path
        // The parts are always valid: a destination is one that ssh takes,
        // and the path starts with `/`.
        return parts.url ?? URL(filePath: "/dev/null")
    }

    /// `host:path`, with no user name.
    var displayPath: String {
        "\(host):\(path)"
    }

    private var host: String {
        destination.split(separator: "@").last.map(String.init) ?? destination
    }

    /// `path` from `folder`, with no `.` and no `..`. It reads no disk:
    /// Foundation would look at the links of this Mac.
    static func path(_ path: String, in folder: String) -> String {
        var parts: [Substring] = []
        for part in (path.hasPrefix("/") ? path : folder + "/" + path).split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }
}

/// Reads files of one host with `file.read`, for one Markdown view.
///
/// - One request runs at a time. The panes of the host share its link, and
///   a large answer holds back their output.
/// - A request starts small and grows only while the host answers fast
///   (`nextLength`). At less than about 3 Mbit/s, a 1 MiB answer takes more
///   than the 3 s that a ping of the link waits (`LinkHeartbeat`).
/// - A document and an image are read whole and not kept here. A video is
///   read in blocks of 1 MiB, and at most 64 MiB of them stay in memory.
actor RemoteFileReader {
    enum Failure: Error, Equatable {
        /// No link to the host, or the link ended.
        case notConnected
        /// The server of the host does not know `file.read`.
        case needsServer
        /// Not there, not a file, or with no permission to read it.
        case unreadable
        case tooLarge
        /// The file changed between two reads.
        case changed
    }

    /// What tells one state of a file from the next.
    struct Info: Hashable {
        let size: Int
        let modified: Int64
    }

    static let blockSize = 1 << 20
    static let memoryLimit = 64 << 20
    static let firstLength = 128 << 10
    static let shortestLength = 32 << 10

    private struct Block: Hashable {
        let path: String
        let info: Info
        let index: Int
    }

    private let link: @MainActor @Sendable () -> (any ServerLink)?
    private let memoryLimit: Int
    private var length = firstLength
    private var last: Task<MactermProtocol.FileRead.Result, Error>?
    private var blocks: [Block: Data] = [:]
    /// The blocks in memory, the one used last at the end.
    private var used: [Block] = []
    private var loading: [Block: Task<Data, Error>] = [:]

    /// `link` gives the host's link that is up now. It never connects.
    init(memoryLimit: Int = memoryLimit, link: @escaping @MainActor @Sendable () -> (any ServerLink)?) {
        self.memoryLimit = memoryLimit
        self.link = link
    }

    /// The bytes in memory now.
    var memory: Int {
        blocks.values.reduce(0) { $0 + $1.count }
    }

    func info(_ path: String) async throws -> Info {
        try await Self.info(request(path, at: 0, length: 0))
    }

    /// The whole file. A file that changes during the read is read once
    /// more.
    func data(_ path: String, limit: Int) async throws -> Data {
        do {
            return try await whole(path, limit: limit)
        } catch Failure.changed {
            return try await whole(path, limit: limit)
        }
    }

    private func whole(_ path: String, limit: Int) async throws -> Data {
        let first = try await request(path, at: 0, length: length)
        let info = Self.info(first)
        guard info.size <= limit else { throw Failure.tooLarge }
        return try await fill(first.data.bytes, path, info, from: 0, count: info.size)
    }

    /// The bytes from `offset` to the end of its block. Empty at the end of
    /// the file.
    func bytes(_ path: String, _ info: Info, at offset: Int) async throws -> Data {
        guard offset >= 0, offset < info.size else { return Data() }
        let block = Block(path: path, info: info, index: offset / Self.blockSize)
        let data = try await data(of: block)
        return Data(data.dropFirst(offset - block.index * Self.blockSize))
    }

    private func data(of block: Block) async throws -> Data {
        if let data = blocks[block] {
            use(block)
            return data
        }
        // The player asks for one block more than once at the same time.
        // The read goes on when one of them stops waiting.
        let task = loading[block] ?? Task {
            defer { loading[block] = nil }
            let start = block.index * Self.blockSize
            let count = min(Self.blockSize, block.info.size - start)
            let data = try await fill(Data(), block.path, block.info, from: start, count: count)
            keep(data, block)
            return data
        }
        loading[block] = task
        return try await task.value
    }

    private func use(_ block: Block) {
        used.removeAll { $0 == block }
        used.append(block)
    }

    private func keep(_ data: Data, _ block: Block) {
        blocks[block] = data
        use(block)
        while memory > memoryLimit, let oldest = used.first {
            used.removeFirst()
            blocks[oldest] = nil
        }
    }

    /// Reads until `data` has `count` bytes of the file from `start`.
    private func fill(_ data: Data, _ path: String, _ info: Info, from start: Int, count: Int) async throws -> Data {
        var data = data
        while data.count < count {
            try Task.checkCancellation()
            let result = try await request(path, at: start + data.count, length: min(length, count - data.count))
            guard Self.info(result) == info, !result.data.bytes.isEmpty else { throw Failure.changed }
            data.append(result.data.bytes)
        }
        return data
    }

    private static func info(_ result: MactermProtocol.FileRead.Result) -> Info {
        Info(size: Int(clamping: result.size), modified: result.modifiedNs)
    }

    /// One `file.read`, after the one before it.
    private func request(_ path: String, at offset: Int, length: Int) async throws -> MactermProtocol.FileRead.Result {
        let before = last
        let task = Task {
            _ = await before?.result
            try Task.checkCancellation()
            return try await send(path, at: offset, length: length)
        }
        last = task
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func send(_ path: String, at offset: Int, length: Int) async throws -> MactermProtocol.FileRead.Result {
        guard let link = await link() else { throw Failure.notConnected }
        let args = MactermProtocol.FileRead.Args(
            path: ProtocolBin(Data(path.utf8)), offset: UInt64(offset), length: UInt32(length)
        )
        let start = ContinuousClock.now
        do {
            let result = try await link.call(MactermProtocol.FileRead.self, args, timeout: .seconds(30))
            // The end of a file says nothing about a longer answer.
            if length == self.length { self.length = Self.nextLength(after: length, took: .now - start) }
            return result
        } catch let ProtocolControlError.errorResponse(info) {
            throw info.errorCode == .unknownMethod ? Failure.needsServer : Failure.unreadable
        } catch is ServerClientError {
            throw Failure.notConnected
        }
    }

    /// The length of the next request, after one of `length` bytes took
    /// `time`.
    static func nextLength(after length: Int, took time: Duration) -> Int {
        if time < .milliseconds(250) { return min(length * 2, blockSize) }
        if time > .seconds(1) { return max(length / 2, shortestLength) }
        return length
    }
}

extension RemoteHost {
    /// Whether the files of the host can be read now.
    enum FileAccess {
        case ready(any ServerLink)
        case connecting
        case notConnected
        /// No server on the host, or one that does not know `file.read`.
        case needsServer
    }

    var fileAccess: FileAccess {
        switch state {
        case let .ready(link):
            guard link.connection.isOpen else { return .notConnected }
            return link.connection.serverHello.level < MactermProtocol.FileRead.since ? .needsServer : .ready(link.connection)
        case .plain: return .needsServer
        case .loggingIn,
             .checking,
             .awaitingConsent,
             .installing: return .connecting
        case .idle,
             .unreachable: return .notConnected
        }
    }

    /// The user asked for a file (Connect, Reload, a link, Back, Forward): it
    /// can ask for the login, and on a host that needs the server it asks for
    /// the install again. A notice says why an install failed.
    ///
    /// A name that the user declined before, with no connection now, logs in
    /// and then asks for the install, so one press is enough. When another
    /// request asked in the meantime, its answer counts for this one.
    /// `installs` false only connects.
    func connectForFiles(installs: Bool = true) async {
        if let userInstall {
            _ = try? await userInstall.value
            return
        }
        if case .needsServer = fileAccess {
            if installs { await installForFiles() }
            return
        }
        let mayAsk = installs && isDeclined
        let asked = userInstalls
        // A link that ended with no pane on it.
        if let link, !link.connection.isOpen { drop() }
        checkQuietLink(prompts: true)
        await connectAsking()
        if mayAsk, asked == userInstalls, case .needsServer = fileAccess { await installForFiles() }
    }

    private func installForFiles() async {
        do {
            try await installServer()
        } catch {
            reportInstallFailure(error)
        }
    }
}
