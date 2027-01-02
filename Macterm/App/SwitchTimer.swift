import AppKit
import os

private let logger = Logger(subsystem: appBundleID, category: "SwitchTimer")

/// Logs how long each switch of a window's content takes, from the key or
/// the click to the frame (issue 1606). `WindowContentView` calls it, so each
/// way to another tab or project screen is in.
///
/// - `commit`: the main thread finished the first frame after the switch.
/// - `frame`: each pane shows a new, whole frame (`GhosttyTerminalNSView`),
///   or its document. For a project screen it is `commit`.
/// - `busy`: each time that the main thread gave no turn for more than
///   `busyLimit`, as start and length, in the first `watch` of the switch.
@MainActor
enum SwitchTimer {
    private static let watch = 1.0
    private static let busyLimit = 0.004

    private struct Run {
        let name: String
        let event: String
        let start: TimeInterval
        /// The pane views that the switch shows, with the frame that each had.
        let panes: [Pane]
        let host: SurfaceHost
        let earlierFrames: [UUID: Int]
        var commit: TimeInterval?
        var frame: TimeInterval?
        var busy: [(TimeInterval, TimeInterval)] = []
    }

    private static var shown: [UUID: String] = [:]
    private static var run: Run?
    private static var wake: TimeInterval?
    private static var observer: CFRunLoopObserver?
    /// The newest press or key that no switch used yet. The body can run in
    /// a later turn than its event, so `NSApp.currentEvent` does not have it.
    private static var input: (type: NSEvent.EventType, time: TimeInterval)?
    private static var inputMonitor: Any?

    /// `content` is what the window shows now: a tab, or a project screen.
    static func showing(tab: TerminalTab?, project: UUID, in window: UUID) {
        observe()
        let id = tab.map { "tab \($0.id)" } ?? "screen \(project)"
        guard shown[window] != id else { return }
        let earlier = shown.updateValue(id, forKey: window)
        guard let earlier else { return }
        finish()
        let panes = tab?.shownRoot.allPanes() ?? []
        let host = SurfaceHost.window(window)
        let now = ProcessInfo.processInfo.systemUptime
        let event = input.flatMap { now - $0.time < 2 ? $0 : nil }
        input = nil
        run = Run(
            name: "\(earlier) -> \(id)",
            event: event.map { "\($0.type.rawValue)" } ?? "none",
            start: event?.time ?? now,
            panes: panes,
            host: host,
            earlierFrames: Dictionary(panes.map { ($0.id, frame(of: $0) ?? -1) }) { first, _ in first }
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + watch) { [name = run?.name] in
            if run?.name == name { finish() }
        }
    }

    private static func frame(of pane: Pane) -> Int? {
        SurfaceRegistry.shared.surfaces(of: pane).compactMap { $0.terminal?.nsView?.shownFrame }.max()
    }

    private static func showsNewFrame(_ run: Run) -> Bool {
        run.panes.allSatisfy { pane in
            guard let surface = SurfaceRegistry.shared.surfaces(of: pane).first(where: { $0.host == run.host }) else { return false }
            switch surface.kind {
            case let .document(document): return document.hasWholePicture
            case let .terminal(terminal):
                guard let view = terminal.nsView else { return false }
                return view.shownFrame > (run.earlierFrames[pane.id] ?? -1) && view.frameIsWhole
            }
        }
    }

    private static func observe() {
        guard observer == nil else { return }
        wake = ProcessInfo.processInfo.systemUptime
        let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.afterWaiting.rawValue
        observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, .max) { _, activity in
            MainActor.assumeIsolated { turn(activity) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        inputMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .flagsChanged]) { event in
            MainActor.assumeIsolated { input = (event.type, event.timestamp) }
            return event
        }
        // The router consumes a keybind before a later monitor sees it.
        KeyRouter.shared.registerKeyObserver {
            guard let event = NSApp.currentEvent, event.type == .keyDown else { return }
            input = (event.type, event.timestamp)
        }
    }

    private static func turn(_ activity: CFRunLoopActivity) {
        let now = ProcessInfo.processInfo.systemUptime
        if activity == .afterWaiting {
            wake = now
            return
        }
        guard var current = run else { return }
        if let wake, now - wake > busyLimit { current.busy.append((wake - current.start, now - wake)) }
        if current.commit == nil { current.commit = now - current.start }
        if current.frame == nil, showsNewFrame(current) { current.frame = now - current.start }
        run = current
    }

    private static func finish() {
        guard let run else { return }
        self.run = nil
        let busy = run.busy.map { "\(ms($0.0))+\(ms($0.1))" }.joined(separator: " ")
        logger.notice("""
        switch event=\(run.event, privacy: .public) commit=\(run.commit.map(ms) ?? "none", privacy: .public) \
        frame=\(run.frame.map(ms) ?? "none", privacy: .public) panes=\(run.panes.count, privacy: .public) \
        busy=[\(busy, privacy: .public)] \(run.name, privacy: .public)
        """)
    }

    private static func ms(_ time: TimeInterval) -> String {
        String(format: "%.1f", time * 1000)
    }
}
