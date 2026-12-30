@testable import Macterm
import Testing

@MainActor
struct HostStatsTests {
    typealias Stats = MactermProtocol.SystemStats.Result
    typealias Reading = HostStatsReader.Reading

    private static func stats(
        at time: Int64,
        busy: UInt64 = 0,
        total: UInt64 = 0,
        cores: UInt32 = 4,
        received: UInt64 = 0,
        sent: UInt64 = 0
    ) -> Stats {
        Stats(
            timeMs: time,
            cpu: .init(cores: cores, busy: busy, total: total),
            memory: .init(total: 1000, used: 400),
            interfaces: [.init(index: 2, received: received, sent: sent, packetsIn: received, packetsOut: sent)]
        )
    }

    @Test
    func the_load_and_the_rates_are_the_difference_of_two_replies() {
        let old = Self.stats(at: 1000, busy: 100, total: 1000, received: 10000, sent: 500)
        let values = HostStatsReader.values(
            from: old, to: Self.stats(at: 3000, busy: 350, total: 2000, received: 14000, sent: 700)
        )
        #expect(values.cpu == CPUReader.Load(usage: 0.25, cores: 4))
        #expect(values.memory?.used == 400 && values.memory?.total == 1000)
        #expect(values.network == NetworkReader.Rate(received: 2000, sent: 100))
    }

    @Test
    func a_first_reply_a_long_step_and_a_restart_give_the_memory_only() {
        let old = Self.stats(at: 1000, busy: 100, total: 1000)
        for values in [
            HostStatsReader.values(from: nil, to: old),
            // Longer than the wrap window: nobody measured that time.
            HostStatsReader.values(from: old, to: Self.stats(at: 9000, busy: 200, total: 2000)),
            // The server's clock started again.
            HostStatsReader.values(from: old, to: Self.stats(at: 500, busy: 200, total: 2000)),
        ] {
            #expect(values.cpu == nil && values.network == nil && values.memory != nil)
        }
        // A host that changed its cores (a VM) gives no load.
        let resized = HostStatsReader.values(from: old, to: Self.stats(at: 3000, busy: 200, total: 2000, cores: 8))
        #expect(resized.cpu == nil && resized.network != nil)
    }

    @Test
    func the_reader_says_why_a_host_gave_nothing() async {
        var answer: HostStatsReader.Answer? = .tooOld
        let reader = HostStatsReader { answer }
        #expect(await reader.read(at: .now) == .tooOld)
        answer = .unreachable
        #expect(await reader.read(at: .now) == .unreachable)
        // A connect that runs is no reading.
        answer = nil
        #expect(await reader.read(at: .now) == nil)
    }

    private let start = ContinuousClock.now

    /// The history of a sampler with a read at each step: a number is a
    /// reply with that memory use, after `seconds` from the read before.
    private func history(
        _ readings: [(seconds: Double, reading: Any)]
    ) -> (SampleHistory<Reading>, ContinuousClock.Instant) {
        var history = SampleHistory<Reading>(cadence: .seconds(2))
        var time = start
        for (seconds, reading) in readings {
            time += .seconds(seconds)
            history.noteRead(at: time)
            if let used = reading as? Int {
                history.append(
                    .values(.init(memory: MemoryReader.Use(total: 1000, used: UInt64(used)))), at: time
                )
            } else if let reading = reading as? Reading {
                history.noteFailure(reading)
            }
        }
        return (history, time)
    }

    private func steps(_ readings: [Any]) -> (SampleHistory<Reading>, ContinuousClock.Instant) {
        history(readings.map { (2, $0) })
    }

    private func used(_ shown: HostStatsShown) -> [UInt64] {
        shown.history.unbroken(at: shown.at).compactMap(\.value.values?.memory?.used)
    }

    @Test
    func a_host_with_no_reading_yet_has_no_reason() {
        let shown = HostStatsShown(SampleHistory(cadence: .seconds(2)), at: start, host: "box")
        #expect(shown.unavailable == nil && used(shown).isEmpty)
    }

    @Test
    func one_read_that_timed_out_is_no_pause() {
        // The timeout takes 2.5 s, so the values are 6.5 s apart.
        let (readings, now) = history([(2, 1), (2, 2), (2, Reading.unreachable), (4.5, 4)])
        let shown = HostStatsShown(readings, at: now, host: "box")
        #expect(used(shown) == [1, 2, 4])
        #expect(shown.at == now)
    }

    @Test
    func a_lost_host_keeps_its_whole_chart_still_for_2_minutes_and_then_says_no_connection() {
        let values: [Any] = Array(1 ... 60)
        let lost: [Any] = Array(repeating: Reading.unreachable, count: 59)
        let (readings, now) = steps(values + lost)
        let shown = HostStatsShown(readings, at: now, host: "box")
        #expect(used(shown) == Array(1 ... 60))
        #expect(shown.at == now - .seconds(118))
        #expect(shown.unavailable == nil)
        let later = HostStatsShown(readings, at: shown.at + .seconds(121), host: "box")
        #expect(later.unavailable == .noConnection(host: "box"))
        #expect(used(later).isEmpty)
    }

    @Test
    func after_a_loss_the_chart_starts_again() {
        let (readings, now) = steps([1, 2, Reading.unreachable, Reading.unreachable, 5, 6])
        #expect(used(HostStatsShown(readings, at: now, host: "box")) == [5, 6])
    }

    @Test
    func a_host_that_never_answered_says_no_connection() {
        let (readings, now) = steps([Reading.unreachable])
        #expect(HostStatsShown(readings, at: now, host: "box").unavailable == .noConnection(host: "box"))
    }

    @Test
    func a_host_with_no_server_says_so_at_once() {
        let (readings, now) = steps([1, Reading.noServer])
        let shown = HostStatsShown(readings, at: now, host: "box")
        #expect(shown.unavailable == .noServer(host: "box"))
        #expect(used(shown).isEmpty)
    }

    /// The cards of a host share one rule. A name that the user declined in
    /// an earlier run has no server, also with no connection at a launch.
    @Test
    func a_declined_host_has_no_server_and_a_host_out_of_reach_no_connection() async {
        let declines = RemoteHosts.DeclineStore.memory()
        declines.write(["plain"])
        let hosts = RemoteHosts(
            connections: .shared, servers: .shared, configuration: .init(key: "k", declines: declines)
        )
        for _ in 0 ..< 2 {
            guard case .noServer = await HostStatsReader.answer("plain", hosts: hosts),
                  case .unreachable = await HostStatsReader.answer("box", hosts: hosts)
            else {
                Issue.record("the wrong reason")
                return
            }
            // The second time, with the hosts in the table and no link.
            _ = (hosts.host("plain"), hosts.host("box"))
        }
    }

    @Test
    func an_older_server_says_so() {
        let (readings, now) = steps([1, Reading.tooOld])
        let shown = HostStatsShown(readings, at: now, host: "box")
        #expect(shown.unavailable == .tooOld(host: "box"))
        #expect(shown.unavailable?.text.contains("box") == true)
        #expect(used(shown).isEmpty)
    }

    @Test
    func a_host_that_macterm_has_no_link_to_is_unreachable() async {
        let hosts = RemoteHosts(
            connections: .shared, servers: .shared, configuration: .init(key: "k", declines: .memory())
        )
        for _ in 0 ..< 2 {
            guard case .unreachable = await HostStatsReader.answer("box", hosts: hosts) else {
                Issue.record("a link")
                return
            }
            // The second time, with the host in the table and no link.
            _ = hosts.host("box")
        }
        #expect(hosts.hosts["box"]?.link == nil)
    }

    @Test
    func a_remote_project_shows_its_host() {
        let answers = SystemCardPlace(path: "me@box:/srv", isPreview: false) { _ in false }
        guard case let .host(destination, name) = answers else {
            Issue.record("\(answers)")
            return
        }
        #expect(name == "box" && destination.contains("box"))
        // A preview shows this Mac when the host does not answer.
        #expect(SystemCardPlace(path: "me@box:/srv", isPreview: true) { _ in false } == .thisMac(isRemote: true))
        #expect(SystemCardPlace(path: "me@box:/srv", isPreview: true) { _ in true } == answers)
        #expect(SystemCardPlace(path: "/tmp", isPreview: false) { _ in false } == .thisMac(isRemote: false))
    }

    @Test
    func a_placed_card_samples_each_connected_host_only() {
        let samplers = SystemSamplers { [] }
        samplers.keepSampling([CardOffer.cpu.id], hosts: ["box"])
        #expect(samplers.host("box").isRunning)
        // The link went down.
        samplers.keepSampling([CardOffer.cpu.id], hosts: [])
        #expect(!samplers.host("box").isRunning && samplers.cpu.isRunning)
        samplers.keepSampling([CardOffer.memory.id], hosts: ["box"])
        samplers.keepSampling([CardOffer.disk.id], hosts: ["box"])
        #expect(!samplers.host("box").isRunning && !samplers.isKeptAwake)
    }
}
