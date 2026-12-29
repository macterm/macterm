import AppKit
import Observation

/// One reading of the system: CPU, memory, network or the space of a
/// volume. A reader that needs two reads for a value (a difference of
/// counters) keeps the first read and gives no value for it.
@MainActor
protocol SystemReader: AnyObject {
    associatedtype Value: Sendable
    /// Forgets the last read. The sampler calls it before the first read
    /// after a pause, so that a difference never spans a time that nobody
    /// measured.
    func reset()
    /// The value at `now`, or nil when there is none: the first read of a
    /// difference, a counter that went down, a call that failed.
    func read(at now: ContinuousClock.Instant) async -> Value?
}

/// The host port of the readers, taken once: each `mach_host_self()` adds
/// a reference to the port.
enum SystemHost {
    static let port = mach_host_self()
}

/// The time of a sampler. The tests give a clock that they move by hand.
@MainActor
protocol SamplerClock: AnyObject {
    var now: ContinuousClock.Instant { get }
    func sleep(for duration: Duration) async throws
}

final class SystemClock: SamplerClock {
    var now: ContinuousClock.Instant { .now }
    /// With a tolerance, so that the system can put the wakeups of the
    /// samplers together. It is far under a pause of the history
    /// (`SampleHistory.gapFactor`).
    func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration, tolerance: duration / 4)
    }
}

/// Wakes a sampler that waits with every gate closed: a new user, or one of
/// `CardRunGate.openingNotifications` (only while it waits, and only with
/// `observesSystem`).
@MainActor
final class SamplerWakeup {
    private let observesSystem: Bool
    private var continuation: CheckedContinuation<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    init(observesSystem: Bool) {
        self.observesSystem = observesSystem
    }

    var isWaiting: Bool { continuation != nil }

    func wait() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume() }
                self.continuation = continuation
                observe()
            }
        } onCancel: {
            Task { @MainActor in self.wake() }
        }
    }

    func wake() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        let waiting = continuation
        continuation = nil
        waiting?.resume()
    }

    private func observe() {
        guard observesSystem else { return }
        observers = CardRunGate.openingNotifications.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.wake() }
            }
        }
    }
}

/// The one sampler of a reading (design 021 §3). Two cards that show the
/// same reading, in one window or in two, share it, so the system is read
/// once for both.
///
/// It runs only while it has a user: a card on a visible screen, an open
/// preview of the gallery, or the app itself for a card that is placed on
/// the project screen (`SystemSamplers.follow`). Each user brings its gate
/// (`CardRunGate`). The sampler reads each `cadence` while at least one gate
/// is open. With every gate closed it waits with no timer, and with no user
/// it has no task. The history (`SampleHistory`) keeps what it measured.
@MainActor
@Observable
final class SystemSampler<Reader: SystemReader> {
    typealias Gate = @MainActor () -> Bool

    let cadence: Duration
    private(set) var history: SampleHistory<Reader.Value>
    /// How many reads the sampler made. Tests count them.
    @ObservationIgnored private(set) var reads = 0

    @ObservationIgnored private let reader: Reader
    @ObservationIgnored private let timeSource: SamplerClock
    @ObservationIgnored private let wakeup: SamplerWakeup
    @ObservationIgnored private var users: [UUID: Gate] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?

    init(reader: Reader, cadence: Duration, clock: SamplerClock? = nil, observesSystem: Bool = true) {
        self.reader = reader
        self.cadence = cadence
        timeSource = clock ?? SystemClock()
        wakeup = SamplerWakeup(observesSystem: observesSystem)
        history = SampleHistory(cadence: cadence)
    }

    /// Whether the sampler has a task. Not observed: for tests.
    var isRunning: Bool { task != nil }
    /// True while the sampler has users and every gate is closed. Not
    /// observed: for tests.
    var isWaiting: Bool { wakeup.isWaiting }

    /// The newest value, if it is in the history's span.
    var latest: Reader.Value? { history.latest(at: timeSource.now)?.value }

    /// The values in the history's span, oldest first.
    var recentReadings: [Reader.Value] {
        let now = timeSource.now
        return history.samples.filter { now - $0.time <= SampleHistory<Reader.Value>.span }.map(\.value)
    }

    /// Makes the caller a user while its task runs, then releases it. A card
    /// calls it from its `.task`, with its window's gate.
    func use(while gate: @escaping Gate) async {
        let id = acquire(gate)
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                guard !Task.isCancelled else { return continuation.resume() }
                releases[id] = continuation
            }
        } onCancel: {
            Task { @MainActor in self.endUse(id) }
        }
        release(id)
    }

    @ObservationIgnored private var releases: [UUID: CheckedContinuation<Void, Never>] = [:]

    private func endUse(_ id: UUID) {
        releases.removeValue(forKey: id)?.resume()
    }

    /// Adds a user. The first user starts the sampler.
    func acquire(_ gate: @escaping Gate) -> UUID {
        let id = UUID()
        users[id] = gate
        if task == nil {
            // The task holds the sampler until the last release cancels it.
            task = Task { await self.run() }
        } else {
            wakeup.wake()
        }
        return id
    }

    /// Removes a user. The last user stops the sampler.
    func release(_ id: UUID) {
        guard users.removeValue(forKey: id) != nil, users.isEmpty else { return }
        task?.cancel()
        task = nil
        wakeup.wake()
    }

    /// The gate of a user may have opened. The app has the notifications;
    /// tests call this.
    func gateMayHaveOpened() {
        wakeup.wake()
    }

    private func run() async {
        // The time of the last read. Nil after a closed gate.
        var lastRead: ContinuousClock.Instant?
        while !Task.isCancelled, !users.isEmpty {
            guard users.values.contains(where: { $0() }) else {
                lastRead = nil
                await wakeup.wait()
                continue
            }
            let now = timeSource.now
            if lastRead.map({ history.isPause(from: $0, to: now) }) ?? true {
                // After a pause (also a sleep of the Mac): a new difference,
                // and no sample that is older than the history's span, also
                // when this read gives no value.
                reader.reset()
                history.prune(at: now)
            }
            lastRead = now
            reads += 1
            history.noteRead(at: now)
            let value = await reader.read(at: now)
            if Task.isCancelled { return }
            if let value {
                history.append(value, at: now)
            } else {
                history.noteMiss()
            }
            do { try await timeSource.sleep(for: cadence) } catch { return }
        }
    }
}
