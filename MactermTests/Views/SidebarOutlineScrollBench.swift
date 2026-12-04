import AppKit
import Foundation
@testable import Macterm
import SwiftUI
import Testing

/// The scroll cost of the real sidebar rows: the `List` against our outline
/// view with hosted rows (design 016 §2, issue 0776). A measure, not a
/// check, so it runs only on request:
/// `TEST_RUNNER_MACTERM_SIDEBAR_BENCH=1 mise run test`. It prints one line
/// for each sidebar, and adds it to the file `MACTERM_SIDEBAR_BENCH_OUT`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["MACTERM_SIDEBAR_BENCH"] == "1"))
struct SidebarOutlineScrollBench {
    @Test(arguments: [false, true])
    func scroll_200_steps(outline: Bool) async throws {
        let prior = Preferences.defaults.object(forKey: Preferences.Keys.sidebarOutline.name)
        defer { Preferences.defaults.set(prior, forKey: Preferences.Keys.sidebarOutline.name) }
        Preferences.defaults.set(outline, forKey: Preferences.Keys.sidebarOutline.name)

        let state = TestModel.appState()
        let store = TestModel.projectStore(state)
        let windowState = WindowState()
        state.registerWindow(windowState)
        for p in 0 ..< 4 {
            let project = TestModel.project(state, name: "p\(p)", path: "/tmp")
            for _ in 0 ..< 99 {
                _ = state.createTab(projectID: project.id, projectPath: project.path, focus: false)
            }
            windowState.expandedRows.insert(project.id)
        }
        let content = SidebarContent(presentation: windowState.sidebar, isInteractive: true)
            .environment(state)
            .environment(windowState)
            .environment(store)
            .frame(width: 240, height: 800)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 800),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: content)
        window.layoutIfNeeded()

        var found: NSOutlineView?
        for _ in 0 ..< 100 where found == nil {
            found = try Self.outline(in: #require(window.contentView))
            if (found?.numberOfRows ?? 0) < 400 { found = nil }
            try await Task.sleep(for: .milliseconds(20))
        }
        let table = try #require(found)
        let scroll = try #require(table.enclosingScrollView)
        let ms = Self.scroll(scroll, table)
        let line = "\(outline ? "outline" : "list") rows=\(table.numberOfRows) scroll200=\(ms)ms\n"
        print(line)
        // xcbeautify hides the output of a test that passes; this file keeps it.
        if let path = ProcessInfo.processInfo.environment["MACTERM_SIDEBAR_BENCH_OUT"] {
            let handle = FileHandle(forWritingAtPath: path) ?? {
                FileManager.default.createFile(atPath: path, contents: nil)
                return FileHandle(forWritingAtPath: path)
            }()
            handle?.seekToEndOfFile()
            handle?.write(Data(line.utf8))
            try? handle?.close()
        }
    }

    /// 200 steps of 60 pt, each drawn. Returns the milliseconds.
    private static func scroll(_ scroll: NSScrollView, _ table: NSOutlineView) -> Int {
        let clip = scroll.contentView
        let start = CFAbsoluteTimeGetCurrent()
        for step in 0 ..< 200 {
            clip.scroll(to: NSPoint(x: 0, y: CGFloat(step) * 60))
            scroll.reflectScrolledClipView(clip)
            table.displayIfNeeded()
            RunLoop.current.run(until: Date())
        }
        return Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
    }

    private static func outline(in view: NSView) -> NSOutlineView? {
        if let outline = view as? NSOutlineView { return outline }
        for sub in view.subviews {
            if let found = outline(in: sub) { return found }
        }
        return nil
    }
}
