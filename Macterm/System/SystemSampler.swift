import AppKit
import Observation
import SwiftUI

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
    /// False for a value that says why a read gave nothing. The history
    /// keeps it apart from the samples (`SampleHistory.noteFailure`).
    static func isSample(_ value: Value) -> Bool
    /// False for a value with no number for a card, such as a lost host. The
    /// next number then only switches (`SystemSampler.catchUp`).
    static func hasNumber(_ value: Value) -> Bool
}

extension SystemReader {
    static func isSample(_: Value) -> Bool {
        true
    }

    static func hasNumber(_ value: Value) -> Bool {
        isSample(value)
    }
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

/// Wakes a sampler that waits with every gate closed.
@MainActor
final class SamplerWakeup {
    private var continuation: CheckedContinuation<Void, Never>?

    var isWaiting: Bool { continuation != nil }

    func wait() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume() }
                self.continuation = continuation
            }
        } onCancel: {
            Task { @MainActor in self.wake() }
        }
    }

    func wake() {
        let waiting = continuation
        continuation = nil
        waiting?.resume()
    }
}

/// The one sampler of a reading (design 021 §3). Two cards that show the
/// same reading, in one window or in two, share it, so the system is read
/// once for both.
///
/// It runs only while it has a user: a card on a visible screen, an open
/// preview of the gallery, or the app itself for a card that is placed on
/// the project screen (`SystemSamplers.follow`). A card brings its gate
/// (`CardRunGate`), and the use of the app has none. The sampler reads each
/// `cadence` while the app uses it or at least one gate is open. With every
/// gate closed it waits with no timer, and with no user it has no task.
///
/// `history` is what the cards draw. It changes only while the gate of a card
/// is open, so a read that no card may show draws nothing (issue 1366: the
/// drawing was the cost). It then takes every sample at once.
@MainActor
@Observable
final class SystemSampler<Reader: SystemReader> {
    typealias Gate = @MainActor () -> Bool

    let cadence: Duration
    /// The samples that the cards draw, as of `shownAt`.
    private(set) var history: SampleHistory<Reader.Value>
    /// The time of `history`: a card draws the ages of its samples from it,
    /// so that a chart that stands still does not move or empty.
    private(set) var shownAt: ContinuousClock.Instant
    /// The samples that the sampler has.
    @ObservationIgnored private var recorded: SampleHistory<Reader.Value>
    /// How many reads the sampler made. Tests count them.
    @ObservationIgnored private(set) var reads = 0

    @ObservationIgnored private let reader: Reader
    @ObservationIgnored private let timeSource: SamplerClock
    @ObservationIgnored private let wakeup: SamplerWakeup
    /// The users, each with its gate. The use of the app has none.
    @ObservationIgnored private var users: [UUID: Gate?] = [:]
    @ObservationIgnored private let observesSystem: Bool
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    /// An observed value whose change makes the sampler read at once, for a
    /// slow cadence. Nil for none.
    @ObservationIgnored private let trigger: (@MainActor () -> AnyHashable)?
    @ObservationIgnored private var lastTrigger: AnyHashable?
    /// The watch of `trigger` that counts. Nil with no user.
    @ObservationIgnored private var watch: UUID?
    /// The sleep between two reads.
    @ObservationIgnored private var sleep: Task<Void, any Error>?
    /// The next read starts with no sleep.
    @ObservationIgnored private var readsAgain = false

    init(
        reader: Reader,
        cadence: Duration,
        clock: SamplerClock? = nil,
        observesSystem: Bool = true,
        readsOnChangeOf trigger: (@MainActor () -> AnyHashable)? = nil
    ) {
        self.reader = reader
        self.trigger = trigger
        self.cadence = cadence
        let time = clock ?? SystemClock()
        timeSource = time
        self.observesSystem = observesSystem
        wakeup = SamplerWakeup()
        history = SampleHistory(cadence: cadence)
        shownAt = time.now
        recorded = SampleHistory(cadence: cadence)
    }

    /// Whether a change of an observed value makes it read. For tests.
    var hasTrigger: Bool { trigger != nil }
    /// Whether the sampler has a task. Not observed: for tests.
    var isRunning: Bool { task != nil }
    /// True while the sampler has users and every gate is closed. Not
    /// observed: for tests.
    var isWaiting: Bool { wakeup.isWaiting }

    /// The newest value, if it is in the history's span.
    var latest: Reader.Value? { history.latest(at: shownAt)?.value }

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

    /// Adds a user: a card with its gate, or the app with none. The first
    /// user starts the sampler. A new card draws at once.
    func acquire(_ gate: Gate?) -> UUID {
        let id = UUID()
        users[id] = .some(gate)
        if gate != nil { catchUp() }
        if task == nil {
            observe()
            let watch = UUID()
            self.watch = watch
            watchTrigger(watch)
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
        watch = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        wakeup.wake()
    }

    /// The gate of a card may have opened. The app has the notifications;
    /// tests call this.
    func gateMayHaveOpened() {
        if isWatched { catchUp() }
        wakeup.wake()
    }

    private var isWatched: Bool { users.values.contains { $0?() == true } }

    private func show() {
        history = recorded
        shownAt = timeSource.now
    }

    /// Shows the samples with animations off. Used for the samples of the
    /// time when no card showed, and for the first number after a pause or
    /// after a read that gave none (a lost host, a failed read): they are not
    /// a change that the user sees, so the numbers do not roll
    /// (`View.rollingNumber`).
    private func catchUp() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { show() }
    }

    private func observe() {
        guard observesSystem else { return }
        observers = CardRunGate.openingNotifications.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.gateMayHaveOpened() }
            }
        }
    }

    private func watchTrigger(_ id: UUID) {
        guard let trigger else { return }
        let seen = withObservationTracking(trigger) { [weak self] in
            // The change is not applied yet: read it in the next turn.
            Task { @MainActor in self?.triggerChanged(id) }
        }
        if let last = lastTrigger, last != seen { readNow() }
        lastTrigger = seen
    }

    private func triggerChanged(_ id: UUID) {
        guard watch == id else { return }
        watchTrigger(id)
    }

    /// Reads with no wait for the cadence. During a read, one more follows it.
    private func readNow() {
        readsAgain = true
        sleep?.cancel()
    }

    /// Waits for the cadence or for `readNow`.
    private func pause() async {
        guard !readsAgain else { return }
        let sleep = Task { try await timeSource.sleep(for: cadence) }
        self.sleep = sleep
        await withTaskCancellationHandler {
            _ = try? await sleep.value
        } onCancel: {
            sleep.cancel()
        }
    }

    private func run() async {
        // The time of the last read. Nil after a closed gate.
        var lastRead: ContinuousClock.Instant?
        // The last read gave no number, or there was none since the last
        // pause. The first read of a difference gives none.
        var isFirstValue = true
        while !Task.isCancelled, !users.isEmpty {
            guard users.values.contains(where: { $0?() ?? true }) else {
                lastRead = nil
                await wakeup.wait()
                continue
            }
            let now = timeSource.now
            if lastRead.map({ recorded.isPause(from: $0, to: now) }) ?? true {
                // After a pause (also a sleep of the Mac): a new difference,
                // and no sample that is older than the history's span, also
                // when this read gives no value.
                reader.reset()
                isFirstValue = true
                recorded.prune(at: now)
            }
            lastRead = now
            readsAgain = false
            reads += 1
            recorded.noteRead(at: now)
            let value = await reader.read(at: now)
            if Task.isCancelled { return }
            if let value, Reader.isSample(value) {
                recorded.append(value, at: now)
            } else if let value {
                recorded.noteFailure(value)
            } else {
                recorded.noteMiss()
            }
            if isWatched {
                if isFirstValue { catchUp() } else { show() }
            }
            isFirstValue = !(value.map(Reader.hasNumber) ?? false)
            await pause()
        }
    }
}
