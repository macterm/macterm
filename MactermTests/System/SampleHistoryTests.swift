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
        #expect(history.unbroken(at: time(138)).count == 60)
    }

    @Test
    func a_step_longer_than_two_and_a_half_cadences_starts_the_chart_again() {
        var history = SampleHistory<Int>(cadence: .seconds(2))
        history.append(1, at: time(0))
        history.append(2, at: time(4))
        #expect(history.unbroken(at: time(4)).map(\.value) == [1, 2])
        history.append(3, at: time(10))
        #expect(history.unbroken(at: time(10)).map(\.value) == [3])
        history.append(4, at: time(12))
        #expect(history.unbroken(at: time(12)).map(\.value) == [3, 4])
    }

    /// After a sleep, the chart is empty before the first new value.
    @Test
    func the_chart_is_empty_when_the_newest_sample_is_a_pause_ago() {
        var history = SampleHistory<Int>(cadence: .seconds(2))
        history.append(1, at: time(0))
        #expect(history.unbroken(at: time(5)).count == 1)
        #expect(history.unbroken(at: time(6)).isEmpty)
        #expect(history.latest(at: time(6))?.value == 1)
    }

    /// Also with late ticks around it: the step between the two samples is
    /// then longer than a pause, but no step between the reads is.
    @Test
    func one_read_with_no_value_is_no_pause_and_two_are() {
        var history = SampleHistory<Int>(cadence: .seconds(2))
        history.append(1, at: time(0))
        history.noteRead(at: time(3))
        history.noteMiss()
        history.append(2, at: time(6))
        #expect(history.unbroken(at: time(6)).map(\.value) == [1, 2])
        for second in [8, 10] {
            history.noteRead(at: time(second))
            history.noteMiss()
        }
        history.append(3, at: time(12))
        #expect(history.unbroken(at: time(12)).map(\.value) == [3])
    }

    @Test
    func a_late_tick_is_no_pause() {
        var history = SampleHistory<Int>(cadence: .seconds(2))
        for (index, second) in [0, 3, 6, 8, 11].enumerated() {
            history.append(index, at: time(second))
        }
        #expect(history.unbroken(at: time(11)).count == 5)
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
