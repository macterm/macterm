@testable import Macterm
import Testing

@MainActor
struct HostPortsTests {
    typealias Reading = HostPortsReader.Reading

    private let start = ContinuousClock.now
    private let ports = [ListeningPort(number: 3000, process: "node")]

    private func history(_ readings: [Reading]) -> (SampleHistory<Reading>, ContinuousClock.Instant) {
        var history = SampleHistory<Reading>(cadence: .seconds(5))
        var time = start
        for reading in readings {
            time += .seconds(5)
            history.noteRead(at: time)
            if HostPortsReader.isSample(reading) {
                history.append(reading, at: time)
            } else {
                history.noteFailure(reading)
            }
        }
        return (history, time)
    }

    private func shown(_ readings: [Reading], after seconds: Int = 0) -> HostPortsShown {
        let (history, time) = history(readings)
        return HostPortsShown(history, at: time + .seconds(seconds), host: "box")
    }

    @Test
    func the_reply_of_a_host_is_the_rows() {
        let result = MactermProtocol.SystemPorts.Result(ports: [.init(port: 80, process: "web", loopback: true)])
        #expect(HostPortsReader.ports(result) == [ListeningPort(number: 80, process: "web", loopbackOnly: true)])
    }

    @Test
    func a_port_that_stops_goes_away() {
        let readings: [Reading] = [.ports(ports, address: "10.0.0.5"), .ports([], address: "10.0.0.5")]
        #expect(shown(readings).ports?.isEmpty == true)
        #expect(shown(readings).unavailable == nil)
    }

    @Test
    func a_lost_host_shows_no_port_at_once() {
        let shown = shown([.ports(ports, address: "10.0.0.5"), .unreachable])
        #expect(shown.ports == nil)
        #expect(shown.unavailable == .noConnection(host: "box"))
    }

    @Test
    func the_ports_come_back_with_the_host() {
        let shown = shown([.unreachable, .ports(ports, address: "10.0.0.5")])
        #expect(shown.ports == ports)
        #expect(shown.unavailable == nil)
    }

    @Test
    func a_host_with_no_server_or_an_older_one_says_so() {
        #expect(shown([.noServer]).unavailable == .noServer(host: "box"))
        #expect(shown([.tooOld]).unavailable == .tooOld(host: "box"))
    }

    @Test
    func a_host_out_of_reach_has_no_connection_and_a_plain_host_no_server() {
        #expect(HostPortsReader.reading(without: .unreachable, isPlain: false, listed: false) == .unreachable)
        #expect(HostPortsReader.reading(without: .unreachable, isPlain: true, listed: false) == .noServer)
        #expect(HostPortsReader.reading(without: .tooOld, isPlain: false, listed: false) == .tooOld)
    }

    /// A first connect is no reading. A connect after a list ends the list.
    @Test
    func a_connect_ends_a_list_and_is_else_no_reading() {
        #expect(HostPortsReader.reading(without: .connecting, isPlain: false, listed: false) == nil)
        #expect(HostPortsReader.reading(without: .connecting, isPlain: false, listed: true) == .unreachable)
    }

    @Test
    func a_host_with_no_reading_yet_has_no_reason() {
        #expect(shown([]).unavailable == nil && shown([]).ports == nil)
    }

    @Test
    func a_destination_names_its_host_and_ssh_gives_the_address() {
        #expect(HostPortsReader.host(of: "me@box") == "box")
        #expect(SSHControlPath.hostName(fromConfig: "user me\nhostname 10.0.0.5\nproxyjump jump") == "10.0.0.5")
        #expect(SSHControlPath.hostName(fromConfig: "user me") == nil)
    }

    /// The sessions that the card sends to the host: the panes of this
    /// project on that host only.
    @Test
    func a_host_gets_the_sessions_of_the_panes_of_the_project_only() throws {
        let state = TestModel.appState()
        let remote = TestModel.project(state, name: "remote", path: "me@box:/srv")
        let local = TestModel.project(state, name: "local")
        let session = try #require(state.panes(inProject: remote.id).first?.sessionName)
        #expect(state.paneSessions(ofProject: remote.id, on: "me@box") == [session])
        #expect(state.paneSessions(ofProject: remote.id, on: "me@other").isEmpty)
        #expect(state.paneSessions(ofProject: local.id, on: "me@box").isEmpty)
    }
}
