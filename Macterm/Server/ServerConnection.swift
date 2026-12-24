import Darwin
import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "ServerConnection")

/// One connection to a server (design/003 §1, §4): the handshake, requests
/// and their responses, the server's events, and the pane channels that the
/// server relays (`openChannel`).
///
/// A thread of its own reads the socket. A request waits for its response,
/// matched by id. When the connection ends, every waiting request fails with
/// `ServerClientError.disconnected` and `events` finishes. The reader holds
/// the connection until the connection ends: call `close()` when done.
final class ServerConnection: @unchecked Sendable {
    /// The server's `hello`.
    let serverHello: MactermProtocol.Hello
    /// The server's pid, from the socket's peer. Nil when the kernel did not
    /// say.
    let serverPID: pid_t?
    /// One element for each event batch, in order. A batch is one consistent
    /// state: apply all of it at once (design/003 §5).
    let events: AsyncStream<ServerEventBatch>

    private let fd: Int32
    private let eventSink: AsyncStream<ServerEventBatch>.Continuation
    private let lock = NSLock()
    /// Held for each write and for the close, so that no write goes to an
    /// fd number that the close gave back to the system.
    private let fdLock = NSLock()
    private var fdIsOpen = true
    private var nextID: UInt64 = 1
    private var pending: [UInt64: CheckedContinuation<MactermProtocol.Response, Error>] = [:]
    /// The requests of `callBlocking` that wait for a response.
    private var blockingPending: [UInt64: BlockingReply] = [:]
    /// Takes each event batch on the reader thread, in place of `events`
    /// (`setBatchHandler`).
    private var batchHandler: (@Sendable (ServerEventBatch?) -> Void)?
    /// Takes each request that the server sends (an app action), on the
    /// reader thread (`setRequestHandler`). With none, a request ends the
    /// connection as a protocol error.
    private var requestHandler: (@Sendable (MactermProtocol.Request) -> Void)?
    private var isClosed = false
    /// The open pane channels, by number (`openChannel`).
    private var channelSinks: [UInt32: PaneChannel.Sink] = [:]
    /// Frames of a channel that arrived before `openChannel` registered its
    /// sink, in order. A channel that holds too many fails when it registers.
    private var earlyFrames: [UInt32: [ProtocolFrame]] = [:]
    private var overflowedChannels: Set<UInt32> = []
    /// Channels that `releaseChannel` ended: their late frames are dropped.
    private var releasedChannels: Set<UInt32> = []
    private static let earlyFrameLimit = 256

    /// How long the handshake waits for the server's `hello`.
    static let handshakeTimeout: TimeInterval = 5

    /// Connects to the socket at `path` and does the handshake as the GUI.
    /// Throws `ServerClientError.noAnswer` when nothing listens there, or
    /// when the server closes before its `hello` (it exits when idle). It
    /// blocks: call it off the main thread.
    static func connect(path: String) throws -> ServerConnection {
        let fd = try openSocket(path: path)
        return try handshake(fd: fd, peerPID: peerPID(fd), timeout: handshakeTimeout)
    }

    /// Does the handshake as the GUI on `fd`, a connected stream socket: the
    /// local server's socket, or one end of a socket pair whose other end is
    /// the stdio of a host's `macterm _internal proxy` (`RemoteServers`). The
    /// connection owns `fd` from here, and closes it on a failure too.
    /// `peerPID` is the server's pid, when the kernel names it. `buffered`
    /// holds bytes of the stream that the caller read already. It blocks:
    /// call it off the main thread.
    static func handshake(fd: Int32, peerPID: pid_t?, timeout: TimeInterval, buffered: Data = Data()) throws -> ServerConnection {
        do {
            var reader = FrameReader(fd: fd, buffer: buffered)
            let theirs = try greet(fd: fd, reader: &reader, timeout: timeout)
            let connection = ServerConnection(fd: fd, hello: theirs, pid: peerPID)
            connection.startReading(reader)
            return connection
        } catch {
            Darwin.close(fd)
            throw error
        }
    }

    /// Sends this build's `hello` as the GUI on `fd` and reads the peer's:
    /// a server's, or a session's (`SessionSocket`). Throws when the two
    /// levels do not meet, and `noAnswer` when the peer closes first. Then
    /// a write that the peer does not take fails after 10 s. The caller
    /// keeps `fd`.
    static func greet(fd: Int32, reader: inout FrameReader, timeout: TimeInterval) throws -> MactermProtocol.Hello {
        setReceiveTimeout(fd, seconds: timeout)
        let mine = MactermProtocol.Hello(
            level: MactermProtocol.level,
            minLevel: MactermProtocol.minLevel,
            build: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
            role: .gui,
            epoch: 0,
            caps: []
        )
        try write(fd, ProtocolControl.hello(mine))
        // The peer sends its `hello` at the accept. When it refuses this
        // build, a `refuse` follows after our `hello`: the same check is
        // done here, from its `min_level`.
        let theirs: MactermProtocol.Hello
        do {
            guard case let .hello(hello) = try ProtocolControl.decode(reader.next().body) else {
                throw ServerClientError.protocolError
            }
            theirs = hello
        } catch ServerClientError.disconnected {
            throw ServerClientError.noAnswer
        }
        guard mine.level >= theirs.minLevel else {
            throw ServerClientError.refused(needsLevel: theirs.minLevel)
        }
        guard min(mine.level, theirs.level) >= MactermProtocol.minLevel else {
            try? write(fd, ProtocolControl.refuse(.init(reason: "level_too_low", needsLevel: MactermProtocol.minLevel)))
            throw ServerClientError.serverTooOld(level: theirs.level)
        }
        setReceiveTimeout(fd, seconds: 0)
        // A peer that stops reading must not hold a writer for ever: the
        // write fails, and the connection counts as lost.
        var sendTimeout = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &sendTimeout, socklen_t(MemoryLayout<timeval>.size))
        return theirs
    }

    private init(fd: Int32, hello: MactermProtocol.Hello, pid: pid_t?) {
        self.fd = fd
        serverHello = hello
        serverPID = pid
        (events, eventSink) = AsyncStream.makeStream(of: ServerEventBatch.self)
    }

    /// Sends one request and waits for its response. A response with `err`
    /// throws `ProtocolControlError.errorResponse`. With a `timeout`, a
    /// response that does not come in time throws
    /// `ServerClientError.noAnswer`. A cancelled or timed-out request
    /// forgets its id: a late response is dropped.
    func call<M: ProtocolMethod>(_ method: M.Type, _ args: M.Args, timeout: Duration?) async throws -> M.Result {
        guard let timeout else { return try await request(method, args) }
        return try await withThrowingTaskGroup(of: M.Result.self) { group in
            group.addTask { try await self.request(M.self, args) }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw ServerClientError.noAnswer
            }
            // The loser is cancelled: the request forgets its id, and the
            // sleep ends.
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            return result
        }
    }

    /// Sends one request and blocks the calling thread until its response
    /// comes, or until `timeout` (`ServerClientError.noAnswer`). The reader
    /// thread hands each event batch that comes before the response to the
    /// batch handler first, so a caller that drains its handler's batches
    /// after this returns has the change of its request (design/010 §4: the
    /// server sends a request's batch before its reply).
    func callBlocking<M: ProtocolMethod>(_ method: M.Type, _ args: M.Args, timeout: DispatchTimeInterval) throws -> M.Result {
        let waiter = BlockingReply()
        let id: UInt64 = try lock.withLock {
            guard !isClosed else { throw ServerClientError.disconnected }
            defer { nextID += 1 }
            blockingPending[nextID] = waiter
            return nextID
        }
        do {
            try send(.request(MactermProtocol.Request(id: id, method: method, args: args)))
        } catch {
            _ = lock.withLock { blockingPending.removeValue(forKey: id) }
            throw error
        }
        guard waiter.semaphore.wait(timeout: .now() + timeout) == .success else {
            _ = lock.withLock { blockingPending.removeValue(forKey: id) }
            throw ServerClientError.noAnswer
        }
        return try waiter.result.get().result(of: method)
    }

    /// Gives each event batch to `handler` on the reader thread, in order,
    /// from now on, and nil when the connection ends. `events` then gets
    /// no batch.
    func setBatchHandler(_ handler: @escaping @Sendable (ServerEventBatch?) -> Void) {
        lock.withLock { batchHandler = handler }
    }

    /// Takes the requests that the server sends to this connection after
    /// `app.serve` (the app actions). Answer each one with `respond`.
    func setRequestHandler(_ handler: @escaping @Sendable (MactermProtocol.Request) -> Void) {
        lock.withLock { requestHandler = handler }
    }

    /// Sends the response to a request of the server.
    func respond(_ response: MactermProtocol.Response) throws {
        try send(.response(response))
    }

    /// The requests that wait for a response. Tests read it.
    var pendingCount: Int {
        lock.withLock { pending.count }
    }

    private func request<M: ProtocolMethod>(_ method: M.Type, _ args: M.Args) async throws -> M.Result {
        let id = lock.withLock {
            defer { nextID += 1 }
            return nextID
        }
        let response = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<MactermProtocol.Response, Error>) in
                lock.lock()
                guard !isClosed else {
                    lock.unlock()
                    continuation.resume(throwing: ServerClientError.disconnected)
                    return
                }
                // The cancel handler takes the same lock. A cancel before
                // this point is seen here. A cancel after it removes the entry.
                guard !Task.isCancelled else {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                pending[id] = continuation
                lock.unlock()
                do {
                    try send(.request(MactermProtocol.Request(id: id, method: method, args: args)))
                } catch {
                    forget(id)?.resume(throwing: error)
                }
            }
        } onCancel: {
            forget(id)?.resume(throwing: CancellationError())
        }
        return try response.result(of: method)
    }

    private func forget(_ id: UInt64) -> CheckedContinuation<MactermProtocol.Response, Error>? {
        lock.withLock { pending.removeValue(forKey: id) }
    }

    /// False once the connection ended.
    var isOpen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !isClosed
    }

    /// Opens a pane channel to `session` (design/003 §1): the server joins
    /// it to the session, and every frame of the channel comes through the
    /// returned object. The pane sends `attach` first, to get output.
    func openChannel(session: String) async throws -> PaneChannel {
        let result = try await call(MactermProtocol.ChannelOpen.self, .init(session: session), timeout: nil)
        let channel = PaneChannel(
            transport: self, number: result.channel, epoch: result.epoch, caps: result.caps ?? [],
            buffering: .skipAhead(bytes: PaneChannel.relayLimit)
        )
        guard register(channel.sink, as: result.channel) else {
            channel.sink.finish()
            throw ServerClientError.disconnected
        }
        return channel
    }

    /// Registers the sink and hands it the frames that came before. False
    /// when the connection ended.
    private func register(_ sink: PaneChannel.Sink, as number: UInt32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if isClosed || overflowedChannels.remove(number) != nil {
            earlyFrames.removeValue(forKey: number)
            return false
        }
        releasedChannels.remove(number)
        channelSinks[number] = sink
        // Delivered under the lock, so that no newer frame passes them.
        // `deliver` never blocks.
        for frame in earlyFrames.removeValue(forKey: number) ?? [] {
            sink.deliver(frame)
        }
        return true
    }

    /// Forgets a channel. Frames that still come for it are dropped.
    func releaseChannel(_ number: UInt32) {
        lock.lock()
        let sink = channelSinks.removeValue(forKey: number)
        earlyFrames.removeValue(forKey: number)
        releasedChannels.insert(number)
        lock.unlock()
        sink?.finish()
    }

    /// Sends a frame on a pane channel. Throws `disconnected` when the
    /// connection ended.
    func send(frame: ProtocolFrame) throws {
        let data = try frame.encoded()
        fdLock.lock()
        defer { fdLock.unlock() }
        guard fdIsOpen else { throw ServerClientError.disconnected }
        try Self.writeAll(fd, data)
    }

    /// Ends the connection. Requests that wait fail with `disconnected`.
    func close() {
        // The reader thread closes the fd when its read ends.
        fdLock.lock()
        if fdIsOpen { Darwin.shutdown(fd, SHUT_RDWR) }
        fdLock.unlock()
        finish()
    }

    private func send(_ message: ProtocolControl) throws {
        fdLock.lock()
        defer { fdLock.unlock() }
        guard fdIsOpen else { throw ServerClientError.disconnected }
        try Self.write(fd, message)
    }

    private func startReading(_ reader: FrameReader) {
        let thread = Thread { [self] in
            var reader = reader
            while true {
                do {
                    let frame = try reader.next()
                    if frame.channel == ProtocolFrame.controlChannel {
                        try handle(ProtocolControl.decode(frame.body))
                    } else {
                        route(frame)
                    }
                } catch {
                    if case ServerClientError.disconnected = error {} else {
                        logger.error("server connection: \(String(describing: error), privacy: .public)")
                    }
                    break
                }
            }
            finish()
            fdLock.lock()
            fdIsOpen = false
            Darwin.close(fd)
            fdLock.unlock()
        }
        thread.name = "ServerConnection"
        thread.start()
    }

    private func handle(_ message: ProtocolControl) throws {
        switch message {
        case let .response(response):
            if let continuation = forget(response.re) {
                continuation.resume(returning: response)
            } else if let waiter = lock.withLock({ blockingPending.removeValue(forKey: response.re) }) {
                waiter.finish(.success(response))
            }
        case let .events(batch):
            let events = batch.ev.compactMap(ServerEvent.init)
            guard !events.isEmpty else { break }
            let value = ServerEventBatch(seq: batch.seq, events: events, cause: batch.cause)
            if let handler = lock.withLock({ batchHandler }) {
                handler(value)
            } else {
                eventSink.yield(value)
            }
        case let .request(request):
            guard let handler = lock.withLock({ requestHandler }) else { throw ServerClientError.protocolError }
            handler(request)
        case .hello,
             .refuse:
            throw ServerClientError.protocolError
        case .unknown:
            break
        }
    }

    private func route(_ frame: ProtocolFrame) {
        lock.lock()
        if let sink = channelSinks[frame.channel] {
            lock.unlock()
            sink.deliver(frame)
        } else {
            // Not registered yet: hold the frame for `openChannel`. Never drop
            // one in silence: a channel with too many fails instead.
            if !releasedChannels.contains(frame.channel) {
                var held = earlyFrames[frame.channel] ?? []
                if held.count < Self.earlyFrameLimit {
                    held.append(frame)
                    earlyFrames[frame.channel] = held
                } else {
                    overflowedChannels.insert(frame.channel)
                    earlyFrames.removeValue(forKey: frame.channel)
                }
            }
            lock.unlock()
        }
    }

    private func finish() {
        lock.lock()
        let handler = isClosed ? nil : batchHandler
        isClosed = true
        let waiting = pending
        pending = [:]
        let blocked = blockingPending
        blockingPending = [:]
        let sinks = channelSinks
        channelSinks = [:]
        earlyFrames = [:]
        overflowedChannels = []
        lock.unlock()
        for sink in sinks.values {
            sink.finish()
        }
        for continuation in waiting.values {
            continuation.resume(throwing: ServerClientError.disconnected)
        }
        for waiter in blocked.values {
            waiter.finish(.failure(ServerClientError.disconnected))
        }
        eventSink.finish()
        handler?(nil)
    }
}

/// The events of one batch that this build reads, with the batch's place
/// in the server's order. A batch with none of them is not given.
struct ServerEventBatch: Equatable {
    /// The batch's number in the server's `epoch` (`StateSubscribe.Result.seq`).
    var seq: UInt64
    var events: [ServerEvent]
    /// The id of the request that caused the batch, only on the connection
    /// that sent it.
    var cause: UInt64?
}

/// The response that a `callBlocking` waits for.
private final class BlockingReply: @unchecked Sendable {
    let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var value: Result<MactermProtocol.Response, Error>?

    var result: Result<MactermProtocol.Response, Error> {
        lock.withLock { value ?? .failure(ServerClientError.disconnected) }
    }

    func finish(_ result: Result<MactermProtocol.Response, Error>) {
        lock.withLock { value = result }
        semaphore.signal()
    }
}

/// An event of the server that this build reads. Events that a later build
/// added are skipped.
enum ServerEvent: Equatable {
    /// A session's shell exited. The session keeps the status until a client
    /// sends `session.kill`.
    case sessionExit(MactermProtocol.SessionExit)
    /// A change of the model (design/010 §3), for `ModelMirror`.
    case model(MactermProtocol.EventKind)

    init?(_ event: MactermProtocol.Event) {
        switch try? event.decoded() {
        case let .sessionExit(value)?: self = .sessionExit(value)
        case let kind?:
            switch kind {
            case .projectChanged,
                 .projectRemoved,
                 .projectOrder,
                 .tabChanged,
                 .tabRemoved,
                 .tabOrder,
                 .selectionChanged,
                 .paneRemoved:
                self = .model(kind)
            default: return nil
            }
        case nil: return nil
        }
    }

    var isModel: Bool {
        if case .model = self { return true }
        return false
    }
}

enum ServerClientError: Error, Equatable {
    /// Nothing listens on the socket.
    case noAnswer
    /// `macterm _internal server` did not start. The text is its error output.
    case startFailed(String)
    /// The server refuses this build: its level is under the server's
    /// lowest. Update Macterm.
    case refused(needsLevel: UInt32)
    /// The server speaks a level under this build's lowest.
    case serverTooOld(level: UInt32)
    /// The server sent a message that has no place here.
    case protocolError
    /// The connection ended.
    case disconnected
}

// MARK: - Socket

extension ServerConnection {
    private static func openSocket(path: String) throws -> Int32 {
        do {
            return try connectSocket(path: path)
        } catch {
            throw ServerClientError.noAnswer
        }
    }

    /// A stream socket connected to `path`. Throws the `errno` of the
    /// failure: `ENOENT` or `ECONNREFUSED` when nothing listens there.
    static func connectSocket(path: String) throws(SocketConnectError) -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count < capacity else { throw SocketConnectError(code: ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: path.utf8)
            buffer[path.utf8.count] = 0
        }
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketConnectError(code: errno) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let code = errno
            Darwin.close(fd)
            throw SocketConnectError(code: code)
        }
        return fd
    }

    private static func setReceiveTimeout(_ fd: Int32, seconds: TimeInterval) {
        var value = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - seconds.rounded(.down)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &value, socklen_t(MemoryLayout<timeval>.size))
    }

    /// The pid of the process on the other end (`LOCAL_PEERPID`).
    private static func peerPID(_ fd: Int32) -> pid_t? {
        var pid: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0, pid > 0 else { return nil }
        return pid
    }

    static func write(_ fd: Int32, _ message: ProtocolControl) throws {
        guard let body = message.encoded() else { return }
        let data = try ProtocolFrame(channel: ProtocolFrame.controlChannel, kind: .msg, body: body).encoded()
        try writeAll(fd, data)
    }

    static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(fd, base + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw ServerClientError.disconnected
                }
                offset += written
            }
        }
    }
}

/// The `errno` of a socket that did not connect.
struct SocketConnectError: Error, Equatable {
    var code: Int32
}

/// Reads whole frames from a socket.
struct FrameReader {
    let fd: Int32
    var buffer = Data()

    mutating func next() throws -> ProtocolFrame {
        while true {
            if let (frame, length) = try ProtocolFrame.parse(buffer) {
                buffer.removeFirst(length)
                return frame
            }
            // `removeFirst` only moves the start of the slice: the storage
            // keeps every byte that was read, and each append makes it grow.
            // A copy of the rest gives the storage back.
            if buffer.startIndex > 0 { buffer = Data(buffer) }
            var chunk = [UInt8](repeating: 0, count: 16 * 1024)
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw ServerClientError.disconnected }
            buffer.append(contentsOf: chunk[0 ..< count])
        }
    }
}
