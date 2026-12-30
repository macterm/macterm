import Darwin
import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "PlainShell")

/// A plain ssh shell on a pty, for a remote pane on a host with no server
/// (`RemoteHost.Attachment.plain`). The surface is a manual surface, so the app
/// runs the ssh itself: its output feeds the surface, and the surface's
/// input goes to its pty. There is no session: the shell stops when the
/// connection stops, or when the app ends.
///
/// The pty is the controlling tty of ssh (`openTTYScript`). So the kernel
/// sends ssh SIGHUP when the app's end of the pty closes, also after a quit
/// or a crash of the app. The ssh connection of the host stays after a quit
/// (`SSHConnections`), so without the signal ssh and its shell on the host
/// stay too (issue 1421).
///
/// A v1 pane uses the same pty for its attach client (`V1Client`). The exit of
/// that client does not end the v1 session.
final class PlainShell: PaneInputRoute, @unchecked Sendable {
    private let primary: Int32
    private let pid: pid_t
    private let io = DispatchQueue(label: "PlainShell.write")
    private var reader: DispatchSourceRead?
    private var exitSource: DispatchSourceProcess?
    /// Read and written on `io` only.
    private var closed = false
    /// Takes the shell's pid on the host out of the first output
    /// (`PlainShellAnnouncement`). The reader writes it, the close check reads it.
    private let announcement = OSAllocatedUnfairLock(initialState: PlainShellAnnouncement())

    /// The pid of the login shell on the host, when `plain.sh` announced it.
    var hostShellPID: Int32? {
        announcement.withLock(\.pid)
    }

    /// Opens the pty again, then becomes the program (`$1` and its
    /// arguments). An open by `posix_spawn` does not make the pty the
    /// controlling tty of the new session, but an open by the process itself
    /// does. `$0` is the name of the pty.
    ///
    /// The program ignores SIGINT and SIGQUIT. ssh sets raw mode only when
    /// the host answers. Before that, Ctrl-C would end ssh and with it the
    /// pane. After it, Ctrl-C is a byte that goes to the host.
    private static let openTTYScript = #"trap "" INT QUIT; exec 0<>"$0" 1>&0 2>&0 && exec "$@""#

    /// Starts `/usr/bin/ssh` (or the first argument, when it is a path)
    /// with `arguments` on a new pty of size `grid`. nil when it cannot.
    init?(
        arguments: [String],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        grid: PaneGrid,
        host: any PaneSessionHost,
        onExit: @escaping @Sendable (Int32) -> Void
    ) {
        var size = winsize(
            ws_row: grid.rows,
            ws_col: grid.cols,
            ws_xpixel: UInt16(clamping: grid.widthPx),
            ws_ypixel: UInt16(clamping: grid.heightPx)
        )
        var primaryFD: Int32 = -1
        var secondaryFD: Int32 = -1
        guard let first = arguments.first else { return nil }
        let path = first.hasPrefix("/") ? first : "/usr/bin/\(first)"
        guard access(path, X_OK) == 0 else {
            logger.error("plain shell: cannot run \(path, privacy: .public)")
            return nil
        }
        guard openpty(&primaryFD, &secondaryFD, nil, nil, &size) == 0 else { return nil }
        var secondaryName = [CChar](repeating: 0, count: 128)
        guard ttyname_r(secondaryFD, &secondaryName, secondaryName.count) == 0 else {
            close(primaryFD)
            close(secondaryFD)
            return nil
        }
        // Open until the child has the pty: a pty whose last secondary closes
        // forgets its size.
        defer { close(secondaryFD) }
        _ = fcntl(primaryFD, F_SETFD, FD_CLOEXEC)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for descriptor in 0 ... 2 {
            posix_spawn_file_actions_addopen(&actions, Int32(descriptor), secondaryName, O_RDWR, 0)
        }
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))

        var environment = environment
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        let argv = (["/bin/sh", "-c", Self.openTTYScript, String(cString: secondaryName), path] + arguments.dropFirst())
            .map { strdup($0) } + [nil]
        defer {
            envp.forEach { free($0) }
            argv.forEach { free($0) }
        }
        var childPID: pid_t = 0
        let status = posix_spawn(&childPID, "/bin/sh", &actions, &attributes, argv, envp)
        guard status == 0 else {
            logger.error("plain shell: posix_spawn failed: \(status, privacy: .public)")
            close(primaryFD)
            return nil
        }
        primary = primaryFD
        pid = childPID

        let reader = DispatchSource.makeReadSource(fileDescriptor: primaryFD, queue: .global(qos: .userInitiated))
        let announcement = announcement
        reader.setEventHandler { [weak host] in
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            let count = read(primaryFD, &buffer, buffer.count)
            guard count > 0 else { return }
            let chunk = Data(buffer[0 ..< count])
            let bytes = announcement.withLock { $0.consume(chunk) }
            if !bytes.isEmpty { host?.paneFeed(bytes) }
        }
        reader.setCancelHandler { close(primaryFD) }
        reader.resume()
        self.reader = reader
        let exit = DispatchSource.makeProcessSource(identifier: childPID, eventMask: .exit, queue: .global(qos: .userInitiated))
        exit.setEventHandler { [weak self] in
            var status: Int32 = 0
            waitpid(childPID, &status, 0)
            self?.stop()
            onExit(status)
        }
        exit.resume()
        exitSource = exit
    }

    func sendInput(_ data: Data) {
        let primary = primary
        io.async {
            guard !self.closed else { return }
            data.withUnsafeBytes { buffer in
                guard let base = buffer.baseAddress else { return }
                var offset = 0
                while offset < buffer.count {
                    let written = write(primary, base + offset, buffer.count - offset)
                    if written < 0 {
                        if errno == EINTR || errno == EAGAIN { continue }
                        return
                    }
                    offset += written
                }
            }
        }
    }

    /// A plain shell has no leader: the surface's size is the pty's.
    func claim(grid: PaneGrid?) {
        sendSize(grid)
    }

    func sendSize(_ grid: PaneGrid?) {
        guard let grid else { return }
        let primary = primary
        io.async {
            guard !self.closed else { return }
            var size = winsize(
                ws_row: grid.rows,
                ws_col: grid.cols,
                ws_xpixel: UInt16(clamping: grid.widthPx),
                ws_ypixel: UInt16(clamping: grid.heightPx)
            )
            // The kernel sends SIGWINCH to the program in front.
            _ = ioctl(primary, TIOCSWINSZ, &size)
        }
    }

    /// Stops reading and closes the pty. The fd closes in the reader's
    /// cancel handler, so a read in flight never meets a closed fd.
    func stop() {
        let reader = reader
        self.reader = nil
        exitSource?.cancel()
        exitSource = nil
        io.async { self.closed = true }
        reader?.cancel()
    }

    /// Ends the shell: SIGHUP to ssh, and the exit is collected.
    func terminate() {
        kill(pid, SIGHUP)
        let pid = pid
        DispatchQueue.global(qos: .utility).async {
            var status: Int32 = 0
            waitpid(pid, &status, 0)
        }
        stop()
    }
}
