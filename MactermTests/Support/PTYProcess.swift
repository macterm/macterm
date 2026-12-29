import Darwin
import Foundation

/// A program on a pty of its own, as a pane's surface runs one: a new
/// session whose controlling terminal is the pty. The test reads everything
/// that the program writes, and types into it.
///
/// `posix_spawn` opens the pty before it makes the new session, so that
/// open does not make the pty a controlling terminal. A session leader gets
/// one when it opens a terminal with no `O_NOCTTY`. So `/bin/sh`, the leader,
/// opens the pty again and then runs the program (`ps` shows `+`). zsh does
/// not get a controlling terminal from its own start, and a program that the
/// spawn runs directly has no `/dev/tty`.
///
/// While other tests make and close ptys, `posix_openpt` can fail with -6:
/// the kernel's code for "open again", which macOS gives to the program
/// (issue 1408). `PTYProcess` opens again. Do not start the program through
/// script(1) to get a controlling terminal: its `openpty` gets the same -6
/// and does not open again, so the program never starts, and the pty can
/// drop the error text of script(1).
final class PTYProcess: @unchecked Sendable {
    /// The step that failed, with its raw error code: macOS can give a code
    /// that `POSIXErrorCode` does not know, such as -6.
    struct StartError: Error, CustomStringConvertible {
        let step: String
        let code: Int32
        var description: String {
            "\(step) failed: \(code) (\(String(cString: strerror(code))))"
        }
    }

    let pid: pid_t
    private let primary: Int32
    private let lock = NSLock()
    private var buffer = Data()
    private var exitStatus: Int32?
    /// Holds `closed`, and is held for each write and for the close. It is
    /// not `lock`: a write can block until the program reads, and the
    /// program can wait until the read thread takes its output.
    private let descriptorLock = NSLock()
    /// True when the read thread has closed `primary`. After that, no more
    /// output can come, and the number of the fd can belong to another file.
    private var closed = false

    init(_ arguments: [String], environment: [String: String] = ProcessInfo.processInfo.environment) throws {
        let primary = try Self.openPrimary()
        var failed: String?
        if grantpt(primary) != 0 { failed = "grantpt" } else if unlockpt(primary) != 0 { failed = "unlockpt" }
        guard failed == nil, let name = ptsname(primary) else {
            let error = StartError(step: failed ?? "ptsname", code: errno)
            close(primary)
            throw error
        }
        var size = winsize(ws_row: 24, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(primary, TIOCSWINSZ, &size)
        let terminalPath = String(cString: name)
        // `$0` is the pty, and `$@` the program.
        let arguments = ["/bin/sh", "-c", #"exec "$@" <>"$0" >&0 2>&0"#, terminalPath] + arguments

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, terminalPath, O_RDWR, 0)
        posix_spawn_file_actions_adddup2(&actions, 0, 1)
        posix_spawn_file_actions_adddup2(&actions, 0, 2)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))

        let argv = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { envp.forEach { free($0) } }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, arguments[0], &actions, &attributes, argv, envp)
        guard result == 0 else {
            close(primary)
            throw StartError(step: "posix_spawn", code: result)
        }
        self.pid = pid
        self.primary = primary
        Thread.detachNewThread { [self] in readLoop() }
        Thread.detachNewThread { [self] in waitLoop() }
    }

    /// The kernel's code for "open again" (`EREDRIVEOPEN`).
    private static let openAgain: Int32 = -6

    /// Opens a new pty. Tries again for at most 1 s while the open fails
    /// with `openAgain`.
    private static func openPrimary() throws -> Int32 {
        for _ in 0 ..< 100 {
            let primary = posix_openpt(O_RDWR | O_NOCTTY)
            if primary >= 0 { return primary }
            guard errno == openAgain else { break }
            usleep(10000)
        }
        throw StartError(step: "posix_openpt", code: errno)
    }

    var output: String {
        lock.withLock { String(decoding: buffer, as: UTF8.self) }
    }

    var status: Int32? {
        lock.withLock { exitStatus }
    }

    func type(_ text: String) {
        let bytes = Array(text.utf8)
        descriptorLock.withLock {
            guard !closed else { return }
            _ = bytes.withUnsafeBytes { Darwin.write(primary, $0.baseAddress, $0.count) }
        }
    }

    /// Waits until the output holds `text`. False after `timeout`, or at
    /// once when the pty has closed with no such text.
    func wait(for text: String, timeout: TimeInterval = 20) async -> Bool {
        _ = await poll(timeout: timeout) { self.descriptorLock.withLock { self.closed } || self.output.contains(text) }
        return output.contains(text)
    }

    /// Waits until the program exits, and returns its status.
    func waitForExit(timeout: TimeInterval = 20) async -> Int32? {
        _ = await poll(timeout: timeout) { self.status != nil }
        return status
    }

    /// Ends the program. The read thread closes the pty when the read ends.
    /// It does not close it here: the read thread can be between two reads,
    /// and its next read would read the file that gets the number next.
    func terminate() {
        kill(pid, SIGHUP)
        kill(pid, SIGKILL)
    }

    private func poll(timeout: TimeInterval, _ condition: @escaping () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    /// The read ends when the program exits: macOS hangs up the pty for
    /// the rest of the program's session too.
    private func readLoop() {
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = read(primary, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            lock.withLock { buffer.append(contentsOf: chunk[0 ..< count]) }
        }
        descriptorLock.withLock {
            closed = true
            close(primary)
        }
    }

    private func waitLoop() {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0, errno == EINTR {}
        let code = (status & 0x7F) == 0 ? (status >> 8) & 0xFF : 128 + (status & 0x7F)
        lock.withLock { exitStatus = code }
    }
}
