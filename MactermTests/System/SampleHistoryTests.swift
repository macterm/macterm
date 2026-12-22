@testable import Macterm
import Testing

struct SampleHistoryTests {
    let start = ContinuousClock.now

    func time(_ seconds: Int) -> ContinuousClock.Instant {
        start + .seconds(seconds)
    }

    @Test
    func it_keeps_the_last_60_samples() {
        var history = SampleHistory<Int>(cadence: .seconds(2))
        for index in 0 ..< 70 {
            history.append(index, at: time(index * 2))
        }
        #expect(history.samples.count == 60)
        #expect(history.samples.first?.value == 10)
        #expect(history.segments.count == 1)
    }

    @Test
    func a_step_longer_than_two_and_a_half_cadences_is_a_gap() {
        var history = SampleHistory<Int>(cadence: .seconds(2))
        history.append(1, at: time(0))
        history.append(2, at: time(4))
        history.append(3, at: time(10))
        history.append(4, at: time(12))
        #expect(history.segments.map { $0.map(\.value) } == [[1, 2], [3, 4]])
    }

    @Test
    func a_late_tick_is_no_gap() {
        var history = SampleHistory<Int>(cadence: .seconds(2))
        for (index, second) in [0, 3, 6, 8, 11].enumerated() {
            history.append(index, at: time(second))
        }
        #expect(history.segments.count == 1)
    }

    @Test
    func a_sample_that_starts_a_run_is_a_gap_at_any_step() {
        var history = SampleHistory<Int>(cadence: .seconds(2))
        history.append(1, at: time(0))
        history.append(2, at: time(2))
        history.append(3, at: time(4), startsRun: true)
        history.append(4, at: time(6))
        #expect(history.segments.map { $0.map(\.value) } == [[1, 2], [3, 4]])
    }

    @Test
    func a_slow_reading_keeps_two_minutes_too() {
        var history = SampleHistory<Int>(cadence: .seconds(30))
        for index in 0 ..< 10 {
            history.append(index, at: time(index * 30))
        }
        #expect(history.samples.map(\.value) == [5, 6, 7, 8, 9])
    }

    @Test
    func after_two_minutes_away_it_is_empty() {
        var history = SampleHistory<Int>(cadence: .seconds(2))
        history.append(1, at: time(0))
        history.append(2, at: time(2))
        #expect(history.latest(at: time(100))?.value == 2)
        #expect(history.latest(at: time(123)) == nil)
        history.prune(at: time(123))
        #expect(history.samples.isEmpty)
        history.append(3, at: time(130))
        #expect(history.samples.map(\.value) == [3])
    }
}
