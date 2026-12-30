import Foundation

/// The last two minutes of one reading, in memory only (design 021 §3,
/// option B). It holds at most `capacity` samples, each with its time, and
/// drops a sample that is older than `span`. After two minutes
/// with no sample it is empty.
///
/// A chart draws only `unbroken`: the samples since the last pause. A step
/// between two reads that is longer than `gapFactor` cadences is a pause (the
/// Mac slept, the sampler did not run), and so are two reads in a row with no
/// value. The chart then starts again from the right, as at a launch. It
/// never has a gap (Ethan, issue 1366). A late timer is no pause: on a busy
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
    private var lastRead: ContinuousClock.Instant?
    /// The time of the first read since the last pause.
    private var runStart: ContinuousClock.Instant?
    /// The reads in a row with no value.
    private var misses = 0
    /// `runStart` as it was at the newest sample.
    private var sampleRunStart: ContinuousClock.Instant?
    /// Why the reads after the newest sample gave none, when the reader
    /// says why (`SystemReader.isSample`). A sample ends it.
    private(set) var failure: Value?

    /// A read starts at `time`.
    mutating func noteRead(at time: ContinuousClock.Instant) {
        if runStart == nil || lastRead.map({ isPause(from: $0, to: time) }) ?? true { runStart = time }
        lastRead = time
    }

    /// A read gave no value.
    mutating func noteMiss() {
        misses += 1
        if misses > 1 { runStart = nil }
    }

    /// A read gave a reason in place of a value. It is a miss, and it takes
    /// no slot of the samples.
    mutating func noteFailure(_ reason: Value) {
        failure = reason
        noteMiss()
    }

    /// The history as it was at its newest sample, which a chart draws still
    /// at the time of that sample.
    func standing() -> Self {
        var standing = self
        standing.lastRead = samples.last?.time
        standing.runStart = sampleRunStart
        return standing
    }

    /// The newest sample, if it is in the span at `now`.
    func latest(at now: ContinuousClock.Instant) -> Sample? {
        samples.last.flatMap { now - $0.time <= Self.span ? $0 : nil }
    }

    mutating func append(_ value: Value, at time: ContinuousClock.Instant) {
        noteRead(at: time)
        misses = 0
        failure = nil
        sampleRunStart = runStart
        prune(at: time)
        samples.append(Sample(time: time, value: value))
        if samples.count > Self.capacity { samples.removeFirst(samples.count - Self.capacity) }
    }

    /// Drops the samples that are older than the span at `now`.
    mutating func prune(at now: ContinuousClock.Instant) {
        samples.removeAll { now - $0.time > Self.span }
    }

    /// Whether the time from `earlier` to `later` is a pause.
    func isPause(from earlier: ContinuousClock.Instant, to later: ContinuousClock.Instant) -> Bool {
        later - earlier > cadence * Self.gapFactor
    }

    /// The samples since the last pause, oldest first: what a chart draws.
    /// Empty when the last read is a pause before `now`.
    func unbroken(at now: ContinuousClock.Instant) -> [Sample] {
        guard let lastRead, let runStart, !isPause(from: lastRead, to: now) else { return [] }
        return samples.filter { $0.time >= runStart }
    }
}
