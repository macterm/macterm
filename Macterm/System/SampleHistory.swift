import Foundation

/// The last two minutes of one reading, in memory only (design 021 §3,
/// option B). It holds at most `capacity` samples, each with its time, and
/// drops a sample that is older than `span`. After two minutes
/// with no sample it is empty, so a card that comes back after a long time
/// starts with an empty line.
///
/// A hole is never filled. Where the time between two samples is more than
/// `gapFactor` cadences (the sampler was paused, or a read gave no value),
/// `segments` breaks the line there, so that a chart draws a gap and never a
/// value that nobody measured.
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
    /// A step longer than this many cadences is a gap.
    static var gapFactor: Double { 1.5 }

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

    /// The samples as runs with no gap in them, oldest first: a chart draws
    /// one line for each run.
    var segments: [[Sample]] {
        var runs: [[Sample]] = []
        for sample in samples {
            if let previous = runs.last?.last, sample.time - previous.time <= cadence * Self.gapFactor {
                runs[runs.count - 1].append(sample)
            } else {
                runs.append([sample])
            }
        }
        return runs
    }
}
