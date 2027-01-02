#if DEBUG
import AppKit
import os

private let logger = Logger(subsystem: appBundleID, category: "SwitchTimer")

/// Logs what each switch of a window to another tab or project screen costs
/// the main thread, in a scripted run (`scripts/e2e/test_switch_speed.py`).
/// `WindowContentView` calls it, so it sees each way to switch.
///
/// - `first`: from the start of the turn of the main thread that made the
///   content to the end of that turn, when Core Animation has the new frame.
/// - `later`: the longest turn after it, in the `watch` after the switch.
@MainActor
enum SwitchTimer {
    private static let watch = 0.5

    private struct Run {
        let content: String
        var first: TimeInterval?
        var later: TimeInterval = 0
    }

    private static var shown: [UUID: String] = [:]
    private static var run: Run?
    private static var turnStart = ProcessInfo.processInfo.systemUptime
    private static var observer: CFRunLoopObserver?

    /// `tab` is the tab that the window shows now, or nil for the project
    /// screen of `project`.
    static func showing(tab: UUID?, project: UUID, in window: UUID) {
        guard BenchmarkControl.isEnabled else { return }
        observe()
        let content = (tab ?? project).uuidString
        guard let earlier = shown.updateValue(content, forKey: window), earlier != content else { return }
        run = Run(content: content)
        DispatchQueue.main.asyncAfter(deadline: .now() + watch) { finish(content) }
    }

    private static func observe() {
        guard observer == nil else { return }
        let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.afterWaiting.rawValue
        // The last observer, after the one that commits to Core Animation.
        observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, .max) { _, activity in
            MainActor.assumeIsolated {
                let now = ProcessInfo.processInfo.systemUptime
                guard activity == .beforeWaiting else { return turnStart = now }
                endTurn(now - turnStart)
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    private static func endTurn(_ length: TimeInterval) {
        guard let current = run else { return }
        if current.first == nil {
            run?.first = length
        } else {
            run?.later = max(current.later, length)
        }
    }

    private static func finish(_ content: String) {
        guard let run, run.content == content, let first = run.first else { return }
        self.run = nil
        logger.notice("""
        switch to=\(content, privacy: .public) first=\(ms(first), privacy: .public) later=\(ms(run.later), privacy: .public)
        """)
    }

    private static func ms(_ time: TimeInterval) -> String {
        String(format: "%.1f", time * 1000)
    }
}
#endif
