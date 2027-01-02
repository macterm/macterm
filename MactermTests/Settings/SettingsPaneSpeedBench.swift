import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The time from the choice of a pane in the Settings sidebar to its first
/// complete frame (issue 1438), without Extensions, which reads the network. A measure, not a check, so it runs only on
/// request: `TEST_RUNNER_MACTERM_SETTINGS_BENCH=<output file>`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["MACTERM_SETTINGS_BENCH"] != nil))
struct SettingsPaneSpeedBench {
    @Test
    func panes() async throws {
        let state = TestModel.appState()
        let window = Self.window(SettingsView().environment(state).environment(TestModel.projectStore(state)))
        defer { window.close() }
        try await Task.sleep(for: .seconds(2))
        let table = try #require(Self.views(in: window.contentView).lazy.compactMap { $0 as? NSTableView }.first)
        let updates = try #require(table.row(of: .updates))
        // From Updates each time, so that the end of a heavy pane does not
        // count for the next one.
        for visit in 1 ... 3 {
            for pane in SettingsPane.visible where ![.extensions, .updates].contains(pane) {
                let row = try #require(table.row(of: pane))
                let open = await Self.time(window) { table.selectRowIndexes([row], byExtendingSelection: false) }
                Self.write("visit \(visit) \(pane.rawValue): \(open)")
                let leave = await Self.time(window) { table.selectRowIndexes([updates], byExtendingSelection: false) }
                Self.write("visit \(visit) \(pane.rawValue) → Updates: \(leave)")
            }
        }
    }

    // MARK: - Harness

    private static let output = ProcessInfo.processInfo.environment["MACTERM_SETTINGS_BENCH"] ?? ""

    private static func write(_ line: String) {
        if !FileManager.default.fileExists(atPath: output) { FileManager.default.createFile(atPath: output, contents: nil) }
        guard let handle = FileHandle(forWritingAtPath: output) else { return }
        handle.seekToEndOfFile()
        handle.write(Data((line + "\n").utf8))
        try? handle.close()
    }

    private static func ms(since start: CFAbsoluteTime) -> String {
        String(format: "%.1f ms", (CFAbsoluteTimeGetCurrent() - start) * 1000)
    }

    private static func window(_ content: some View) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 700, height: 600),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.keepOffTiling()
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: content)
        window.orderFrontRegardless()
        return window
    }

    /// Each change of the view tree in the first 1.5 s after `change`, and the
    /// longest time that the main thread gave no turn.
    private static func time(_ window: NSWindow, _ change: () -> Void) async -> String {
        let start = CFAbsoluteTimeGetCurrent()
        var last = start
        var longest = 0.0
        var count = views(in: window.contentView).count
        var steps: [String] = []
        change()
        while last - start < 1.5 {
            try? await Task.sleep(for: .milliseconds(1))
            window.displayIfNeeded()
            let now = CFAbsoluteTimeGetCurrent()
            longest = max(longest, now - last)
            last = now
            let found = views(in: window.contentView).count
            if found != count {
                steps.append("\(ms(since: start)) → \(found) views")
                count = found
            }
        }
        return "blocked \(String(format: "%.1f ms", longest * 1000)); " + steps.joined(separator: ", ")
    }

    private static func views(in view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { views(in: $0) }
    }
}
