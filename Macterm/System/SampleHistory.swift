import Foundation

/// The last two minutes of one reading, in memory only (design 021 §3,
/// option B). It holds at most `capacity` samples, each with its time, and
/// drops a sample that is older than `span`. After two minutes
/// with no sample it is empty.
///
/// A chart draws only `unbroken`: the newest samples with no pause between
/// them. A step longer than `gapFactor` cadences is a pause (the Mac slept,
/// the sampler did not run), and the chart then starts again from the right,
/// as at a launch. It never has a gap, and no line goes across a time that
/// nobody measured (Ethan, issue 1366). A late timer is no pause: on a busy
/// Mac a step of the 2 s cadence is often 3 s (UI review 1100). One read with
/// no value is no pause either.
struct SampleHistory<Value: Sendable> {
    struct Sample {
        let time: ContinuousClock.Instant
        let value: Value
    }

    /// 60 samples: two minutes at the 2 s cadence.
    static var capacity: Int { 60 }
    /// Two minutes for every reading. A slower reading (Disk, 30 s) keeps
    /// fewer samples, never an older one.
    static var span: Duration { .seconds(120) }
    /// A step longer than this many cadences is a pause.
    static var gapFactor: Double { 2.5 }

    let cadence: Duration
    private(set) var samples: [Sample] = []

    /// The newest sample, if it is in the span at `now`.
    func latest(at now: ContinuousClock.Instant) -> Sample? {
        samples.last.flatMap { now - $0.time <= Self.span ? $0 : nil }
    }

    mutating func append(_ value: Value, at time: ContinuousClock.Instant) {
        prune(at: time)
        samples.append(Sample(time: time, value: value))
        if samples.count > Self.capacity { samples.removeFirst(samples.count - Self.capacity) }
    }

    /// Drops the samples that are older than the span at `now`.
    mutating func prune(at now: ContinuousClock.Instant) {
        samples.removeAll { now - $0.time > Self.span }
    }

    /// Whether no sample came for a pause between `earlier` and `later`.
    func isPause(from earlier: ContinuousClock.Instant, to later: ContinuousClock.Instant) -> Bool {
        later - earlier > cadence * Self.gapFactor
    }

    /// The newest samples with no pause between them, oldest first: what a
    /// chart draws. Empty when the newest one is a pause before `now`.
    func unbroken(at now: ContinuousClock.Instant) -> ArraySlice<Sample> {
        var start = samples.endIndex
        var next = now
        while start > samples.startIndex, !isPause(from: samples[start - 1].time, to: next) {
            start -= 1
            next = samples[start].time
        }
        return samples[start...]
    }
}
