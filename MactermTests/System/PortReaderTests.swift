import Darwin
import Foundation
@testable import Macterm
import Testing

@MainActor
struct PortReaderTests {
    /// Processes that a test makes up: each has a parent, a name, and the
    /// ports that it listens on.
    private struct FakeProcesses: ProcessSource {
        var table: [pid_t: pid_t]
        var listeners: [pid_t: [UInt16]] = [:]
        var names: [pid_t: String] = [:]
        /// The sockets of a process that listen on no port.
        var otherSockets = 0

        func parents() -> [pid_t: pid_t] {
            table
        }

        func listeningPorts(of pid: pid_t, limit: Int) -> (ports: [UInt16], sockets: Int) {
            let ports = listeners[pid] ?? []
            return (ports, min(ports.count + otherSockets, limit))
        }

        func name(of pid: pid_t) -> String? {
            names[pid]
        }
    }

    // MARK: - The tree

    @Test
    func it_finds_the_ports_of_each_shell_and_the_processes_under_it() {
        // 10 and 20 are the shells of two panes; 99 is no pane's.
        let source = FakeProcesses(
            table: [1: 0, 10: 1, 11: 10, 12: 11, 20: 1, 21: 20, 99: 1],
            listeners: [12: [5173], 21: [8080, 3000], 99: [631]],
            names: [12: "node", 21: "python3"]
        )
        #expect(PortScan.ports(roots: [10, 20], others: [], source: source) == [
            ListeningPort(number: 3000, process: "python3"),
            ListeningPort(number: 5173, process: "node"),
            ListeningPort(number: 8080, process: "python3"),
        ])
    }

    @Test
    func a_pane_of_another_project_under_this_one_keeps_its_ports() {
        // 30 is the shell of a pane of another project, whose server started
        // from this project's pane.
        let source = FakeProcesses(
            table: [10: 1, 11: 10, 30: 11, 31: 30],
            listeners: [11: [4000], 30: [5000], 31: [6000]]
        )
        #expect(PortScan.ports(roots: [10], others: [30], source: source).map(\.number) == [4000])
        #expect(PortScan.ports(roots: [30], others: [10], source: source).map(\.number) == [5000, 6000])
    }

    @Test
    func a_port_that_workers_share_shows_once_with_the_nearest_process() {
        let source = FakeProcesses(
            table: [10: 1, 15: 10, 11: 15, 12: 15],
            listeners: [15: [3000], 11: [3000], 12: [3000]],
            names: [15: "server", 11: "worker", 12: "worker"]
        )
        #expect(PortScan.ports(roots: [10], others: [], source: source) == [ListeningPort(number: 3000, process: "server")])
    }

    @Test
    func a_shell_that_ended_and_a_loop_in_the_table_end_the_walk() {
        #expect(PortScan.tree(roots: [10], others: [], parents: [11: 10]).isEmpty)
        #expect(PortScan.tree(roots: [10], others: [], parents: [10: 11, 11: 10]) == [10, 11])
        #expect(PortScan.ports(roots: [], others: [], source: FakeProcesses(table: [0: 0])).isEmpty)
    }

    // MARK: - The limits

    @Test
    func a_scan_reads_a_limited_count_of_processes_nearest_first() {
        var table: [pid_t: pid_t] = [10: 1, 20: 1]
        for child in 0 ..< 1000 {
            table[pid_t(1000 + child)] = 10
        }
        table[21] = 20
        table[22] = 21
        let tree = PortScan.tree(roots: [10, 20], others: [], parents: table)
        #expect(tree.count == PortScan.maximumProcesses)
        #expect(Array(tree.prefix(2)) == [10, 20])
        // 22 is a level lower than the many children of 10.
        #expect(!tree.contains(22))
    }

    @Test
    func a_scan_reads_a_limited_count_of_sockets() {
        let source = FakeProcesses(
            table: [10: 1, 11: 10, 12: 11],
            listeners: [10: [3000], 11: [3001], 12: [3002]],
            otherSockets: PortScan.maximumSockets / 2
        )
        #expect(PortScan.ports(roots: [10], others: [], source: source).map(\.number) == [3000, 3001])
    }

    // MARK: - The sockets

    @Test
    func only_a_tcp_socket_that_listens_has_a_port() {
        var socket = socket_info()
        socket.soi_kind = Int32(SOCKINFO_TCP)
        socket.soi_proto.pri_tcp.tcpsi_state = Int32(TSI_S_LISTEN)
        socket.soi_proto.pri_tcp.tcpsi_ini.insi_lport = Int32(UInt16(5173).bigEndian)
        #expect(SystemProcessSource.listeningPort(socket) == 5173)

        var connected = socket
        connected.soi_proto.pri_tcp.tcpsi_state = Int32(TSI_S_ESTABLISHED)
        #expect(SystemProcessSource.listeningPort(connected) == nil)
        var udp = socket
        udp.soi_kind = Int32(SOCKINFO_IN)
        #expect(SystemProcessSource.listeningPort(udp) == nil)
        var unbound = socket
        unbound.soi_proto.pri_tcp.tcpsi_ini.insi_lport = 0
        #expect(SystemProcessSource.listeningPort(unbound) == nil)
    }

    /// The system's own answers, for a listener of this process: it shows
    /// while it listens, and goes when it closes.
    @Test
    func a_listener_of_this_process_shows_until_it_closes() throws {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        try #require(descriptor >= 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let port: UInt16? = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                guard bind(descriptor, generic, length) == 0, listen(descriptor, 1) == 0,
                      getsockname(descriptor, generic, &length) == 0
                else { return nil }
                return UInt16(bigEndian: pointer.pointee.sin_port)
            }
        }
        let source = SystemProcessSource()
        let pid = getpid()
        #expect(source.parents()[pid] == getppid())
        let open = PortScan.ports(roots: [pid], others: [], source: source)
        close(descriptor)
        let number = try #require(port)
        #expect(open.contains { $0.number == number && !$0.process.isEmpty })
        #expect(!PortScan.ports(roots: [pid], others: [], source: source).contains { $0.number == number })
    }

    // MARK: - The reader

    @Test
    func the_reader_reads_the_panes_of_each_read() async {
        let source = FakeProcesses(table: [10: 1, 20: 1], listeners: [10: [3000], 20: [4000]])
        var roots: [pid_t] = [10]
        let reader = PortReader(source: source) { PortReader.Shells(own: roots, others: []) }
        #expect(await reader.read(at: .now)?.map(\.number) == [3000])
        roots = [20]
        #expect(await reader.read(at: .now)?.map(\.number) == [4000])
        #expect(PortReader.cadence == .seconds(5))
    }

    /// The shells of a project's panes and those of the other projects.
    @Test
    func a_project_gives_the_shells_of_its_own_panes_only() async throws {
        let state = TestModel.appState()
        let first = TestModel.project(state, name: "first")
        let second = TestModel.project(state, name: "second")
        func start(_ project: Project, shell: Int64) throws {
            let pane = try #require(state.panes(inProject: project.id).first)
            pane.receiveSessionState(MactermProtocol.State(pid: 1, shellPid: shell, pty: ProtocolBin(Data()), cols: 80, rows: 24))
        }
        #expect(await state.paneShells(ofProject: first.id)?.own.isEmpty == true)
        try start(first, shell: 4001)
        try start(second, shell: 4002)
        let shells = try #require(await state.paneShells(ofProject: first.id))
        #expect(shells.own == [4001])
        #expect(shells.others == [4002])
        #expect(await state.paneShells(ofProject: second.id)?.own == [4002])
    }

    /// A pane that no window drew since the launch reports no
    /// shell. The list of sessions gives it.
    @Test
    func a_pane_that_no_window_drew_gets_its_shell_from_the_session_list() async throws {
        let state = TestModel.appState()
        let first = TestModel.project(state, name: "first")
        let second = TestModel.project(state, name: "second")
        let own = try #require(state.panes(inProject: first.id).first?.sessionName)
        let other = try #require(state.panes(inProject: second.id).first?.sessionName)
        state.sessionClient = .noop
        state.sessionClient.runsSessions = { true }
        state.sessionClient.listSessions = {
            [SessionInfo(name: own, shellPID: 4001), SessionInfo(name: other, shellPID: 4002)]
        }
        let shells = try #require(await state.paneShells(ofProject: first.id))
        #expect(shells.own == [4001])
        #expect(shells.others == [4002])

        // The shell of a session that ended is no shell.
        state.sessionClient.listSessions = { [SessionInfo(name: own, shellPID: 4001, isRunning: false)] }
        #expect(await state.paneShells(ofProject: first.id)?.own.isEmpty == true)

        // With no answer the ports are unknown: "No open ports" would be a guess.
        state.sessionClient.listSessions = { nil }
        #expect(await state.paneShells(ofProject: first.id) == nil)
    }
}
