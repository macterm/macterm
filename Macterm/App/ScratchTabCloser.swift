import Foundation
import Observation
import os

private let logger = Logger(subsystem: appBundleID, category: "ScratchTabCloser")

/// Closes the scratch tabs that nobody used for the time of
/// `Preferences.scratchTabLifetime`. The rules of use are in `ScratchTabUse`.
///
/// **Nothing polls.** Observation of the scratch tabs, of the windows that
/// show them and of the run state of their panes starts each evaluation, and
/// one timer waits for the next tab that is due. While the setting is Off,
/// only the setting is observed.
///
/// **A close fails closed.** A tab closes only when each of its panes is
/// known to be idle. A pane with no report keeps its tab open.
@MainActor
final class ScratchTabCloser {
    private weak var appState: AppState?

    /// The clock. A seam for the tests.
    var now: () -> Date = { Date() }
    /// How long a tab can be unused, nil for Off. A seam for the tests.
    var lifetime: () -> TimeInterval? = { ScratchTabCloser.configuredLifetime }

    private(set) var use = ScratchTabUse()
    private var timer: Timer?
    private var isStarted = false
    /// The expired tabs whose silent panes were looked up (`wakeSilentPanes`),
    /// so that each is looked up once.
    private var lookedUp: Set<UUID> = []

    /// How long an idle report must stand before a tab closes on it. At an
    /// attach, the session sends the foreground and the run state as two
    /// messages.
    static let settleTime: TimeInterval = 2

    init(appState: AppState) {
        self.appState = appState
    }

    /// The setting. In a Debug build, `MACTERM_SCRATCH_TAB_SECONDS` replaces
    /// the time of every choice but Off, so that a reviewer does not wait for
    /// hours.
    private static var configuredLifetime: TimeInterval? {
        let lifetime = Preferences.shared.scratchTabLifetime.duration
        #if DEBUG
        if lifetime != nil, let text = ProcessInfo.processInfo.environment["MACTERM_SCRATCH_TAB_SECONDS"],
           let seconds = TimeInterval(text), seconds > 0
        {
            return seconds
        }
        #endif
        return lifetime
    }

    // MARK: - Saved records

    /// The records of the last run, from `gui-state.json`.
    func restore(_ saved: [String: Date]?) {
        let records = (saved ?? [:]).compactMap { key, date in UUID(uuidString: key).map { ($0, date) } }
        use = ScratchTabUse(unusedSince: Dictionary(records, uniquingKeysWith: { first, _ in first }))
    }

    /// The records to save. nil when there are none.
    var saved: [String: Date]? {
        guard !use.unusedSince.isEmpty else { return nil }
        return Dictionary(uniqueKeysWithValues: use.unusedSince.map { ($0.key.uuidString, $0.value) })
    }

    // MARK: - Evaluation

    /// Starts the observation, after the launch restore. Before it, no window
    /// shows its tab yet.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        observe()
    }

    private func observe() {
        let state = withObservationTracking { read() } onChange: { [weak self] in
            // It fires before the change, so the evaluation waits for the
            // next turn.
            Task { @MainActor in self?.observe() }
        }
        apply(state)
    }

    /// Evaluates now: the timer, and the wake of the Mac.
    func evaluate() {
        guard isStarted else { return }
        apply(read())
    }

    /// Someone acted on a pane with no change of the model: the CLI typed
    /// into it or read it.
    func noteUse(of pane: Pane) {
        guard let appState, let place = appState.model.locate(pane: pane.id), use.unusedSince[place.tab.id] != nil else { return }
        use.restart(place.tab.id, now: now())
        appState.persistWindows()
        evaluate()
    }

    private enum State {
        case off
        /// The model or the windows are not known.
        case notReady
        case on(TimeInterval, [ScratchTabUse.Tab])
    }

    private func read() -> State {
        guard let lifetime = lifetime() else { return .off }
        guard let appState, appState.showsRestoredWindows, appState.model.data != nil else { return .notReady }
        guard let project = appState.scratchProjectID else { return .on(lifetime, []) }
        return .on(lifetime, appState.model.tabs(of: project).map { tab in
            ScratchTabUse.Tab(
                id: tab.id,
                isShown: appState.isShown(tab, in: project),
                activity: Self.activity(of: tab),
                content: Self.content(of: tab)
            )
        })
    }

    private func apply(_ state: State) {
        guard !AppTerminationState.isTerminating else { return }
        let before = use.unusedSince
        timer?.invalidate()
        timer = nil
        switch state {
        case .notReady:
            return
        case .off:
            // The times start when the user turns the setting on.
            use = ScratchTabUse()
            lookedUp = []
        case let .on(lifetime, tabs):
            let now = now()
            use.observe(tabs, now: now)
            let settled = closeExpired(lifetime: lifetime, tabs: tabs, now: now)
            schedule([use.nextExpiry(after: lifetime, now: now), settled].compactMap(\.self).min(), now: now)
        }
        if use.unusedSince != before { appState?.persistWindows() }
    }

    /// Closes the expired tabs that are idle. Returns when to look again at
    /// a tab whose idle report is too new.
    private func closeExpired(lifetime: TimeInterval, tabs: [ScratchTabUse.Tab], now: Date) -> Date? {
        let expired = use.expired(after: lifetime, now: now)
        lookedUp.formIntersection(expired)
        guard let appState, !expired.isEmpty else { return nil }
        var settled: Date?
        var closing: [UUID] = []
        var silent: [UUID] = []
        for value in tabs where expired.contains(value.id) {
            guard let tab = appState.model.tab(value.id) else { continue }
            let panes = tab.splitRoot.allPanes()
            guard value.activity == .idle else {
                if lookedUp.insert(value.id).inserted { silent.append(value.id) }
                continue
            }
            // Only a tab with no terminal has no report, and it has none to
            // wait for.
            let newest = panes.compactMap(\.foregroundSample?.sampledAt).max() ?? .distantPast
            let settles = newest.addingTimeInterval(Self.settleTime)
            if settles > now, newest <= now {
                settled = min(settled ?? settles, settles)
            } else if closeWouldAsk(panes) {
                // The close confirmation would ask. Its reading of the
                // surface is not observable, so the time starts again.
                use.restart(value.id, now: now)
            } else {
                closing.append(value.id)
            }
        }
        close(closing)
        if !silent.isEmpty { Task { await wakeSilentPanes(of: silent) } }
        return settled
    }

    /// The close confirmation would ask for one of `panes`.
    private func closeWouldAsk(_ panes: [Pane]) -> Bool {
        guard let appState, appState.confirmCloseSurface().judgesPaneState else { return false }
        return panes.contains(where: appState.paneNeedsConfirmClose)
    }

    private func close(_ tabs: [UUID]) {
        guard !tabs.isEmpty, let appState, let project = appState.scratchProjectID else { return }
        for id in tabs {
            let since = use.unusedSince[id]?.description ?? "-"
            logger.info("close: \(id.uuidString, privacy: .public), unused since \(since, privacy: .public)")
        }
        appState.closeTabs(tabs.map { (tabID: $0, projectID: project) })
    }

    private func schedule(_ date: Date?, now: Date) {
        guard let date else { return }
        let interval = max(date.timeIntervalSince(now), 0.1)
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.evaluate() }
        }
        timer.tolerance = min(interval * 0.1, 60)
        self.timer = timer
    }

    // MARK: - Panes with no report

    /// After a launch, only the panes of the focused project are attached to
    /// their sessions, so an expired tab can have panes that say nothing.
    /// - A local pane whose session is gone (a restart of the Mac) runs
    ///   nothing. A tab of only such panes and idle ones closes, with no new
    ///   shell.
    /// - A local pane whose session runs gets its view off screen. Its report
    ///   then starts the next evaluation.
    /// - A remote pane stays as it is: its connection can ask for a login.
    ///   Its tab is judged after the user shows Scratch Tabs.
    private func wakeSilentPanes(of ids: [UUID]) async {
        guard let appState else { return }
        guard let sessions = await appState.sessionClient.listSessions() else {
            lookedUp.subtract(ids)
            return
        }
        // The wait was long enough for a change.
        guard !AppTerminationState.isTerminating, case let .on(lifetime, tabs) = read() else { return }
        use.observe(tabs, now: now())
        let expired = use.expired(after: lifetime, now: now())
        // The server does not list a v1 session that runs on.
        let running = Set(sessions.filter(\.isRunning).map(\.name)).union(KeptV1Sessions.shared.names)
        var closing: [UUID] = []
        var waking: [Pane] = []
        for value in tabs where ids.contains(value.id) && expired.contains(value.id) && value.activity == .unknown {
            let panes = appState.model.tab(value.id)?.splitRoot.allPanes() ?? []
            let silent = panes.filter { Self.activity(of: $0) == .unknown }
            let unattached = silent.filter { !$0.isRemote && SurfaceRegistry.shared.view(of: $0) == nil }
            let alive = unattached.filter { $0.sessionName.map(running.contains) == true }
            if unattached.count == silent.count, alive.isEmpty, !closeWouldAsk(panes) {
                closing.append(value.id)
            } else {
                waking += alive
            }
        }
        close(closing)
        appState.warmStaggered(waking)
    }

    // MARK: - Reading a tab

    private static func activity(of tab: TerminalTab) -> ScratchTabUse.Activity {
        let panes = tab.splitRoot.allPanes().map(activity(of:))
        if panes.contains(.running) { return .running }
        return panes.contains(.unknown) ? .unknown : .idle
    }

    /// The session's own word. It does not read `confirm-close-surface`:
    /// with `false`, the close confirmation calls every pane idle. Nothing
    /// runs in a pane that shows a Markdown file.
    private static func activity(of pane: Pane) -> ScratchTabUse.Activity {
        guard pane.sessionName != nil else { return .idle }
        // The last report of a lost connection can be old.
        if pane.looksRemoteLinkLost { return .unknown }
        if pane.executionState == .running { return .running }
        guard let sample = pane.foregroundSample, sample.name != nil else { return .unknown }
        return sample.isIdleShell ? .idle : .running
    }

    private static func content(of tab: TerminalTab) -> ScratchTabUse.Content {
        ScratchTabUse.Content(
            title: tab.customTitle,
            panes: tab.splitRoot.allPanes().map(\.id),
            ratios: ratios(of: tab.splitRoot),
            focusedPane: tab.focusedPaneID,
            zoomedPane: tab.zoomedPaneID
        )
    }

    private static func ratios(of node: SplitNode) -> [Double] {
        guard case let .split(branch) = node else { return [] }
        return [Double(branch.ratio)] + ratios(of: branch.first) + ratios(of: branch.second)
    }
}
