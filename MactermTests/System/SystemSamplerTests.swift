import AppKit
@testable import Macterm
import Testing

@MainActor
struct SystemSamplerTests {
    /// A clock that moves only when the test calls `advance`.
    final class FakeClock: SamplerClock {
        private(set) var now = ContinuousClock.now
        private var sleepers: [(deadline: ContinuousClock.Instant, continuation: CheckedContinuation<Void, any Error>)] = []

        var sleeping: Int { sleepers.count }

        func sleep(for duration: Duration) async throws {
            let deadline = now + duration
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    sleepers.append((deadline, continuation))
                }
            } onCancel: {
                Task { @MainActor in self.cancelAll() }
            }
        }

        func advance(by duration: Duration) {
            now += duration
            let due = sleepers.filter { $0.deadline <= now }
            sleepers.removeAll { $0.deadline <= now }
            due.forEach { $0.continuation.resume() }
        }

        private func cancelAll() {
            let all = sleepers
            sleepers = []
            all.forEach { $0.continuation.resume(throwing: CancellationError()) }
        }
    }

    /// Gives the numbers 1, 2, 3, … and counts its resets.
    final class FakeReader: SystemReader {
        var next = 0
        var resets = 0
        func reset() {
            resets += 1
        }

        func read(at _: ContinuousClock.Instant) async -> Int? {
            next += 1
            return next
        }
    }

    let clock = FakeClock()
    let reader = FakeReader()

    func makeSampler() -> SystemSampler<FakeReader> {
        SystemSampler(reader: reader, cadence: .seconds(2), clock: clock, observesSystem: false)
    }

    func waitFor(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition(), "timed out")
    }

    /// Moves the clock one cadence and waits for the next read.
    func step(_ sampler: SystemSampler<FakeReader>) async throws {
        let reads = sampler.reads
        clock.advance(by: .seconds(2))
        try await waitFor { sampler.reads == reads + 1 && clock.sleeping == 1 }
    }

    @Test
    func the_first_user_starts_it_and_the_last_user_stops_it() async throws {
        let sampler = makeSampler()
        #expect(!sampler.isRunning)
        let first = sampler.acquire { true }
        let second = sampler.acquire { true }
        try await waitFor { sampler.reads == 1 && clock.sleeping == 1 }
        #expect(sampler.isRunning)
        sampler.release(first)
        #expect(sampler.isRunning)
        sampler.release(second)
        #expect(!sampler.isRunning)
        try await waitFor { clock.sleeping == 0 }
        clock.advance(by: .seconds(10))
        try await Task.sleep(for: .milliseconds(20))
        #expect(sampler.reads == 1)
    }

    @Observable
    final class Trigger {
        var value = 0
    }

    /// UI review 1487: a slow sampler follows a change at once.
    @Test
    func a_change_of_the_trigger_reads_at_once_and_only_while_it_has_a_user() async throws {
        let trigger = Trigger()
        let sampler = SystemSampler(
            reader: reader, cadence: .seconds(30), clock: clock, observesSystem: false, readsOnChangeOf: { trigger.value }
        )
        let id = sampler.acquire { true }
        try await waitFor { sampler.reads == 1 && clock.sleeping == 1 }
        for reads in 2 ... 3 {
            trigger.value += 1
            try await waitFor { sampler.reads == reads && clock.sleeping == 1 }
        }
        // The same value is no change.
        trigger.value += 0
        try await Task.sleep(for: .milliseconds(50))
        #expect(sampler.reads == 3)
        clock.advance(by: .seconds(30))
        try await waitFor { sampler.reads == 4 && clock.sleeping == 1 }

        sampler.release(id)
        trigger.value += 1
        try await Task.sleep(for: .milliseconds(50))
        #expect(sampler.reads == 4 && !sampler.isRunning)
        let again = sampler.acquire { true }
        try await waitFor { sampler.reads == 5 && clock.sleeping == 1 }
        trigger.value += 1
        try await waitFor { sampler.reads == 6 && clock.sleeping == 1 }
        sampler.release(again)
    }

    @Test
    func a_change_during_a_read_reads_once_more() async throws {
        final class Slow: SystemReader {
            let release = AsyncSignal<Void>()
            var reads = 0
            func reset() {}
            func read(at _: ContinuousClock.Instant) async -> Int? {
                reads += 1
                if reads == 1 { _ = try? await release.wait() }
                return reads
            }
        }
        let trigger = Trigger()
        let slow = Slow()
        let sampler = SystemSampler(
            reader: slow, cadence: .seconds(30), clock: clock, observesSystem: false, readsOnChangeOf: { trigger.value }
        )
        let id = sampler.acquire { true }
        try await waitFor { slow.reads == 1 }
        trigger.value += 1
        try await Task.sleep(for: .milliseconds(50))
        slow.release.fire(())
        try await waitFor { slow.reads == 2 && clock.sleeping == 1 }
        #expect(sampler.latest == 2)
        sampler.release(id)
    }

    @Test
    func two_users_read_once_for_each_step() async throws {
        let sampler = makeSampler()
        let ids = [sampler.acquire { true }, sampler.acquire { true }]
        try await waitFor { sampler.reads == 1 && clock.sleeping == 1 }
        try await step(sampler)
        try await step(sampler)
        #expect(sampler.reads == 3)
        #expect(sampler.history.samples.map(\.value) == [1, 2, 3])
        ids.forEach(sampler.release)
    }

    @Test
    func a_use_ends_with_its_task() async throws {
        let sampler = makeSampler()
        let use = Task { await sampler.use { true } }
        try await waitFor { sampler.isRunning && sampler.reads == 1 }
        use.cancel()
        await use.value
        #expect(!sampler.isRunning)
    }

    @Test
    func a_closed_gate_waits_with_no_timer_and_an_open_gate_reads_again() async throws {
        let sampler = makeSampler()
        let open = LockedBox(true)
        let id = sampler.acquire { open.value }
        try await waitFor { sampler.reads == 1 && clock.sleeping == 1 }
        open.mutate { $0 = false }
        clock.advance(by: .seconds(2))
        try await waitFor { sampler.isWaiting }
        #expect(clock.sleeping == 0)
        #expect(sampler.reads == 1)

        clock.advance(by: .seconds(20))
        open.mutate { $0 = true }
        sampler.gateMayHaveOpened()
        try await waitFor { sampler.reads == 2 && clock.sleeping == 1 }
        // A read after a pause starts a new difference.
        #expect(reader.resets == 2)
        sampler.release(id)
    }

    @Test
    func a_long_pause_starts_the_chart_again() async throws {
        let sampler = makeSampler()
        let open = LockedBox(true)
        let id = sampler.acquire { open.value }
        try await waitFor { sampler.reads == 1 && clock.sleeping == 1 }
        try await step(sampler)
        open.mutate { $0 = false }
        clock.advance(by: .seconds(2))
        try await waitFor { sampler.isWaiting }
        clock.advance(by: .seconds(10))
        open.mutate { $0 = true }
        sampler.gateMayHaveOpened()
        try await waitFor { sampler.reads == 3 && clock.sleeping == 1 }
        try await step(sampler)
        #expect(sampler.history.unbroken(at: clock.now).map(\.value) == [3, 4])
        sampler.release(id)
    }

    /// A sleep of the Mac stops the timer with every gate open: the next
    /// read starts a new difference.
    @Test
    func a_late_read_after_a_sleep_resets_the_reader() async throws {
        let sampler = makeSampler()
        let id = sampler.acquire { true }
        try await waitFor { sampler.reads == 1 && clock.sleeping == 1 }
        try await step(sampler)
        #expect(reader.resets == 1)
        clock.advance(by: .seconds(60))
        try await waitFor { sampler.reads == 3 && clock.sleeping == 1 }
        #expect(reader.resets == 2)
        #expect(sampler.history.unbroken(at: clock.now).map(\.value) == [3])
        sampler.release(id)
    }

    @Test
    func a_new_user_wakes_a_sampler_whose_gates_are_closed() async throws {
        let sampler = makeSampler()
        let hidden = sampler.acquire { false }
        try await waitFor { sampler.isWaiting }
        #expect(sampler.reads == 0)
        let shown = sampler.acquire { true }
        try await waitFor { sampler.reads == 1 }
        sampler.release(hidden)
        sampler.release(shown)
        #expect(!sampler.isRunning)
    }

    @Test
    func a_release_and_a_new_user_start_a_new_run() async throws {
        let sampler = makeSampler()
        sampler.release(sampler.acquire { true })
        #expect(!sampler.isRunning)
        let id = sampler.acquire { true }
        try await waitFor { sampler.reads >= 1 && clock.sleeping == 1 }
        try await step(sampler)
        #expect(sampler.isRunning)
        sampler.release(id)
        try await waitFor { clock.sleeping == 0 }
    }

    @Test
    func a_use_that_is_cancelled_at_once_releases() async {
        let sampler = makeSampler()
        let use = Task { await sampler.use { true } }
        use.cancel()
        await use.value
        #expect(!sampler.isRunning)
    }

    /// The first read after a pause gives no value (a difference), and the
    /// history still has no sample older than two minutes.
    @Test
    func a_long_pause_empties_the_history_before_the_next_value() async throws {
        final class Difference: SystemReader {
            var count = 0
            var hasBase = false
            func reset() {
                hasBase = false
            }

            func read(at _: ContinuousClock.Instant) async -> Int? {
                count += 1
                defer { hasBase = true }
                return hasBase ? count : nil
            }
        }
        let sampler = SystemSampler(reader: Difference(), cadence: .seconds(2), clock: clock, observesSystem: false)
        let open = LockedBox(true)
        let id = sampler.acquire { open.value }
        try await waitFor { sampler.reads == 1 && clock.sleeping == 1 }
        for _ in 0 ..< 2 {
            let reads = sampler.reads
            clock.advance(by: .seconds(2))
            try await waitFor { sampler.reads == reads + 1 && clock.sleeping == 1 }
        }
        #expect(sampler.history.samples.count == 2)
        open.mutate { $0 = false }
        clock.advance(by: .seconds(2))
        try await waitFor { sampler.isWaiting }
        clock.advance(by: .seconds(600))
        open.mutate { $0 = true }
        sampler.gateMayHaveOpened()
        try await waitFor { sampler.reads == 4 && clock.sleeping == 1 }
        #expect(sampler.history.samples.isEmpty)
        sampler.release(id)
    }

    @Test
    func an_occlusion_change_wakes_a_waiting_sampler() async throws {
        let sampler = SystemSampler(reader: reader, cadence: .seconds(2), clock: clock, observesSystem: true)
        let open = LockedBox(false)
        let id = sampler.acquire { open.value }
        try await waitFor { sampler.isWaiting }
        open.mutate { $0 = true }
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        try await waitFor { sampler.reads == 1 }
        sampler.release(id)
    }

    @Test
    func one_read_with_no_value_adds_no_sample_and_is_no_pause() async throws {
        final class Gaps: SystemReader {
            var count = 0
            func reset() {}
            func read(at _: ContinuousClock.Instant) async -> Int? {
                count += 1
                return count == 2 ? nil : count
            }
        }
        let sampler = SystemSampler(reader: Gaps(), cadence: .seconds(2), clock: clock, observesSystem: false)
        let id = sampler.acquire { true }
        try await waitFor { sampler.reads == 1 && clock.sleeping == 1 }
        for _ in 0 ..< 2 {
            let reads = sampler.reads
            clock.advance(by: .seconds(2))
            try await waitFor { sampler.reads == reads + 1 && clock.sleeping == 1 }
        }
        #expect(sampler.history.unbroken(at: clock.now).map(\.value) == [1, 3])
        sampler.release(id)
    }

    /// Behind another app the app's use reads on, and the card stands still.
    /// When its gate opens it has every sample at once (issue 1366).
    @Test
    func a_closed_card_stands_still_and_then_has_every_sample() async throws {
        let sampler = makeSampler()
        let open = LockedBox(true)
        let app = sampler.acquire(nil)
        let card = sampler.acquire { open.value }
        try await waitFor { sampler.reads == 1 && clock.sleeping == 1 }
        #expect(sampler.history.samples.map(\.value) == [1])

        open.mutate { $0 = false }
        let shownAt = sampler.shownAt
        try await step(sampler)
        try await step(sampler)
        #expect(sampler.history.samples.map(\.value) == [1])
        #expect(sampler.shownAt == shownAt)
        #expect(sampler.latest == 1)

        open.mutate { $0 = true }
        sampler.gateMayHaveOpened()
        #expect(sampler.history.unbroken(at: sampler.shownAt).map(\.value) == [1, 2, 3])
        #expect(sampler.shownAt == clock.now)
        sampler.release(card)
        sampler.release(app)
        #expect(!sampler.isRunning)
    }

    @Test
    func a_placed_chart_card_keeps_its_sampler_running() async throws {
        let samplers = SystemSamplers()
        samplers.keepSampling([CardOffer.cpu.id, CardOffer.disk.id])
        #expect(samplers.cpu.isRunning)
        #expect(!samplers.memory.isRunning && !samplers.network.isRunning)
        #expect(samplers.isKeptAwake)
        // It reads with no window: its use has no gate.
        try await waitFor { samplers.cpu.reads > 0 }
        #expect(!samplers.cpu.isWaiting)
        samplers.keepSampling([CardOffer.memory.id, CardOffer.network.id])
        #expect(!samplers.cpu.isRunning)
        #expect(samplers.memory.isRunning && samplers.network.isRunning)
        samplers.keepSampling([CardOffer.disk.id])
        #expect(!samplers.memory.isRunning && !samplers.network.isRunning)
        #expect(!samplers.isKeptAwake)
    }

    @Test
    func it_follows_the_arrangement_of_the_cards() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let layout = CardLayout(store: CardLayoutStore(directoryURL: directory))
        let samplers = SystemSamplers()
        samplers.follow(layout)
        #expect(!samplers.cpu.isRunning)
        var arrangement = CardArrangement(screen: [], insights: [], seen: [])
        arrangement.addToScreen(.cpu, size: .medium)
        try layout.write(arrangement)
        try await waitFor { samplers.cpu.isRunning }
        try layout.write(CardArrangement(screen: [], insights: [], seen: []))
        try await waitFor { !samplers.cpu.isRunning }
    }
}
