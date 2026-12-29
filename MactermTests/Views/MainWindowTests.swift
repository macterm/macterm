import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The first frames of a window at launch (issue 1325).
@MainActor
struct MainWindowTests {
    /// A window whose sidebar was hidden at the quit gives its panes the
    /// whole width from its first size. A window that showed the sidebar
    /// until the restore closed it gave them a narrower size first, and the
    /// panes then reflowed to the wider one.
    @Test
    func a_window_whose_sidebar_was_hidden_never_gives_its_panes_a_narrower_size() async throws {
        let (sizes, content) = try await paneAreas(saved: [WindowSnapshot(sidebarVisible: false)])
        #expect(!sizes.isEmpty)
        #expect(sizes.allSatisfy { abs($0.width - content.width) < 1 }, "sizes \(sizes), content \(content)")
    }

    /// A new window shows its sidebar, so its panes are narrower than the
    /// window from the first size.
    @Test
    func a_new_window_shows_its_sidebar() async throws {
        let (sizes, content) = try await paneAreas(saved: [])
        let first = try #require(sizes.first)
        #expect(first.width < content.width - 100, "sizes \(sizes), content \(content)")
    }

    /// Every pane-area size that the first `MainWindow` of a launch reports
    /// in its first second, and the content size of its window. `saved` is
    /// the windows of `gui-state.json`. The window is made as the scene makes
    /// it. The test runs none of the waits of `PaneAreas`: it reads each size
    /// that the window reports.
    private func paneAreas(saved: [WindowSnapshot]) async throws -> ([CGSize], CGSize) {
        let store = GUIStateStore(fileURL: TestModel.folder("gui").appending(path: "gui-state.json"))
        if !saved.isEmpty { store.save(GUIStateFile(version: GUIStateStore.currentVersion, windows: saved)) }
        let state = TestModel.appState(guiStateStore: store)
        TestModel.project(state)
        var waits: [DispatchWorkItem] = []
        state.paneAreas.schedule = { _, work in waits.append(work) }
        let root = MainWindow(sidebarVisible: state.sidebarVisibleOfNextWindow)
            .environment(state)
            .environment(TestModel.projectStore(state))
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 1000, height: 600),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: root)
        window.setContentSize(NSSize(width: 1000, height: 600))
        defer {
            waits.forEach { $0.cancel() }
            WindowAppearance.forgetSidebarWidthRestore(for: window)
            state.forgetWindowState(for: window)
            window.close()
        }
        window.alphaValue = 0
        window.orderFrontRegardless()
        var sizes: [CGSize] = []
        let deadline = Date().addingTimeInterval(1)
        while Date() < deadline {
            if let id = state.windows.first?.id, let size = state.paneAreas.current(in: id), sizes.last != size {
                sizes.append(size)
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        return (sizes, window.contentLayoutRect.size)
    }
}
