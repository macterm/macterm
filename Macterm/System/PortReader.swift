import Darwin
import Foundation

/// A TCP port that a process of a project's panes listens on.
struct ListeningPort: Equatable, Identifiable {
    let number: UInt16
    /// The name of the process that listens.
    let process: String
    /// The port listens on loopback addresses only, so only its own machine
    /// reaches it. Read only for a port of a host: this Mac opens its own
    /// loopback.
    var loopbackOnly = false

    var id: UInt16 { number }
}

/// What the port scan reads from the system. A test gives its own.
protocol ProcessSource: Sendable {
    /// The parent of each running process, of every user.
    func parents() -> [pid_t: pid_t]
    /// The TCP ports that `pid` listens on, and how many sockets that read,
    /// at most `limit`. No ports for a process that does not let us read it.
    func listeningPorts(of pid: pid_t, limit: Int) -> (ports: [UInt16], sockets: Int)
    func name(of pid: pid_t) -> String?
}

/// Finds the ports of the Ports card (design 021 §1, issue 1077): the TCP
/// listeners of the shells of a project's panes and of every process under
/// them. No `lsof` and no permission prompt.
///
/// **Limits:**
/// - macOS does not show the sockets of another user's process, so a server
///   that `sudo` runs does not show. Never guess its port, and never run
///   `sudo` for it.
/// - A process that left the tree of its shell (a daemon, whose parent is
///   then launchd) does not show.
/// - One scan reads at most `maximumProcesses` processes and
///   `maximumSockets` sockets, so that a large tree costs no visible CPU. It
///   goes level by level from the shells, so the processes nearest to a
///   shell come first.
enum PortScan {
    static let maximumProcesses = 512
    static let maximumSockets = 4096

    /// The ports of the processes under `roots`, by number. `others` are the
    /// shells of the panes of other projects: when one is under a root, it
    /// and its children are not this project's. That occurs when a program
    /// that still runs in a pane started the server (`attach`): each session
    /// that the server makes is then under that pane. Each port is there one time,
    /// with the process nearest to a shell: the workers of a server have the
    /// same listener as their parent.
    static func ports(roots: [pid_t], others: Set<pid_t>, source: some ProcessSource) -> [ListeningPort] {
        guard !roots.isEmpty else { return [] }
        var names: [UInt16: String] = [:]
        var sockets = 0
        for pid in tree(roots: roots, others: others, parents: source.parents()) {
            guard sockets < maximumSockets else { break }
            let read = source.listeningPorts(of: pid, limit: maximumSockets - sockets)
            sockets += read.sockets
            for port in read.ports where names[port] == nil {
                names[port] = source.name(of: pid) ?? ""
            }
        }
        return names.map { ListeningPort(number: $0.key, process: $0.value) }.sorted { $0.number < $1.number }
    }

    /// The roots that run and the processes under them, level by level, at
    /// most `maximumProcesses`.
    static func tree(roots: [pid_t], others: Set<pid_t>, parents: [pid_t: pid_t]) -> [pid_t] {
        var children: [pid_t: [pid_t]] = [:]
        for (pid, parent) in parents where pid != parent {
            children[parent, default: []].append(pid)
        }
        var seen = others
        var found: [pid_t] = []
        var level = roots.filter { parents[$0] != nil }
        while !level.isEmpty {
            var next: [pid_t] = []
            for pid in level where seen.insert(pid).inserted {
                found.append(pid)
                if found.count == maximumProcesses { return found }
                next += (children[pid] ?? []).sorted()
            }
            level = next
        }
        return found
    }
}

/// Reads the ports of one project (`PortScan`), off the main actor. The
/// shells come new for each read, because panes open and close.
@MainActor
final class PortReader: SystemReader {
    struct Shells: Equatable {
        /// The shells of the project's panes.
        var own: [pid_t] = []
        /// The shells of the panes of every other project.
        var others: Set<pid_t> = []
    }

    static let cadence: Duration = .seconds(5)

    private let source: any ProcessSource
    private let shells: @MainActor () async -> Shells?

    init(source: any ProcessSource = SystemProcessSource(), shells: @escaping @MainActor () async -> Shells?) {
        self.source = source
        self.shells = shells
    }

    func reset() {}

    func read(at _: ContinuousClock.Instant) async -> [ListeningPort]? {
        guard let shells = await shells() else { return nil }
        let source = source
        return await Task.detached { PortScan.ports(roots: shells.own, others: shells.others, source: source) }.value
    }
}

/// The processes and sockets of this Mac.
struct SystemProcessSource: ProcessSource {
    /// One read of the process table, not one call for each process:
    /// `proc_listchildpids` goes through the whole table each time.
    func parents() -> [pid_t: pid_t] {
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0 else { return [:] }
        // The table can grow between the two calls.
        size += 64 * MemoryLayout<kinfo_proc>.stride
        var table = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
        size = table.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&name, 3, &table, &size, nil, 0) == 0 else { return [:] }
        var parents: [pid_t: pid_t] = [:]
        for info in table.prefix(size / MemoryLayout<kinfo_proc>.stride) {
            parents[info.kp_proc.p_pid] = info.kp_eproc.e_ppid
        }
        return parents
    }

    func listeningPorts(of pid: pid_t, limit: Int) -> (ports: [UInt16], sockets: Int) {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return ([], 0) }
        var files = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride)
        let read = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &files, Int32(files.count * stride))
        guard read > 0 else { return ([], 0) }
        var ports: [UInt16] = []
        var sockets = 0
        for file in files.prefix(Int(read) / stride) where file.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            guard sockets < limit else { break }
            sockets += 1
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, file.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size else { continue }
            if let port = Self.listeningPort(info.psi) { ports.append(port) }
        }
        return (ports, sockets)
    }

    /// The port of a TCP socket that listens, else nil. The kernel gives the
    /// port in network byte order.
    static func listeningPort(_ socket: socket_info) -> UInt16? {
        guard socket.soi_kind == Int32(SOCKINFO_TCP), socket.soi_proto.pri_tcp.tcpsi_state == Int32(TSI_S_LISTEN) else { return nil }
        let port = UInt16(truncatingIfNeeded: socket.soi_proto.pri_tcp.tcpsi_ini.insi_lport).byteSwapped
        return port == 0 ? nil : port
    }

    func name(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }
}
