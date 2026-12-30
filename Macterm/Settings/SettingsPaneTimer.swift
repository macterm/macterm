import AppKit
import os

private let logger = Logger(subsystem: appBundleID, category: "SettingsPaneTimer")

/// Logs how long each pane of Settings takes from the choice in the sidebar
/// to its first frame, so that a pane that gets slow again is in the log
/// (`mise run logs`): a notice for a pane over `limit`, a debug line for the
/// others.
@MainActor
enum SettingsPaneTimer {
    /// A longer wait does not feel immediate (issue 1438).
    static let limit = Duration.milliseconds(100)

    /// Call it when the choice comes, before SwiftUI builds the pane. The
    /// frame is complete when the main run loop is about to sleep: SwiftUI
    /// and Core Animation do their work in observers of the same moment, and
    /// this observer has the last place.
    static func paneChosen(_ pane: String) {
        let start = clickTime ?? ContinuousClock.now
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, .max) { _, _ in
            let time = ContinuousClock.now - start
            let ms = Int(time / .milliseconds(1))
            if time > limit {
                logger.notice("pane \(pane, privacy: .public) opened in \(ms, privacy: .public) ms, over the limit")
            } else {
                logger.debug("pane \(pane, privacy: .public) opened in \(ms, privacy: .public) ms")
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    /// When the click or the key of the choice came from the system. An old
    /// event is not the choice: VoiceOver selects a row with no event.
    private static var clickTime: ContinuousClock.Instant? {
        guard let event = NSApp.currentEvent, [.leftMouseDown, .leftMouseUp, .keyDown].contains(event.type) else { return nil }
        let age = ProcessInfo.processInfo.systemUptime - event.timestamp
        guard (0 ..< 5).contains(age) else { return nil }
        return ContinuousClock.now - .seconds(age)
    }
}
