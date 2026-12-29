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

    /// Only the launch window takes the saved sidebar. A window that the user
    /// opens before the restore ends shows its sidebar.
    @Test
    func a_window_the_user_opens_before_the_restore_does_not_take_the_saved_sidebar() {
        let state = TestModel.appState(guiStateStore: savedStore([WindowSnapshot(sidebarVisible: false)]))
        #expect(state.sidebarOfNextWindow?.visible == false)
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 400, height: 300),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer {
            state.forgetWindowState(for: window)
            window.close()
        }
        _ = state.canonicalWindowState(for: window, proposed: WindowState())
        #expect(state.sidebarOfNextWindow == nil)
    }

    /// The window shows first with its sidebar at the last quit: hidden, or
    /// shown at its saved width, with one plus button. The first frames had
    /// a sidebar at 144 pt with two plus buttons, which then closed or grew.
    /// The restore shows the window, before the hold's limit. The window is
    /// at alpha 1 here, off the screen, because the alpha is what the test
    /// reads.
    @Test(arguments: [false, true])
    func the_window_shows_first_with_the_sidebar_of_the_quit(visible: Bool) async throws {
        var saved = WindowSnapshot(sidebarVisible: visible)
        saved.sidebarWidth = 300
        let state = TestModel.appState(guiStateStore: savedStore([saved]))
        TestModel.project(state)
        state.paneAreas.schedule = { _, _ in }
        let window = hostedWindow(state, alpha: 1)
        defer { close(window, state) }
        let start = Date()
        window.orderFrontRegardless()
        var shown: [Sidebar] = []
        var firstShown: TimeInterval?
        while Date().timeIntervalSince(start) < 1.5 {
            if window.alphaValue > 0 {
                firstShown = firstShown ?? Date().timeIntervalSince(start)
                shown.append(sidebar(of: window))
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        let expected = Sidebar(collapsed: !visible, width: visible ? 300 : nil, plusButtons: visible ? 1 : 0)
        let shownAt = try #require(firstShown)
        #expect(shownAt < WindowAppearance.sidebarHoldLimit, "shown at \(shownAt) s")
        #expect(shown.allSatisfy { $0 == expected }, "expected \(expected), shown \(Set(shown.map(\.description)))")
    }

    /// What a frame shows of the sidebar. The width counts only when the
    /// sidebar shows.
    private struct Sidebar: Equatable, CustomStringConvertible {
        var collapsed: Bool
        var width: CGFloat?
        var plusButtons: Int

        var description: String {
            "collapsed \(collapsed), width \(width.map { "\($0)" } ?? "-"), plus buttons \(plusButtons)"
        }
    }

    private func sidebar(of window: NSWindow) -> Sidebar {
        let item = window.contentView?.firstSplitView?.owningSplitViewController?.splitViewItems.first
        let collapsed = item?.isCollapsed ?? false
        var plusButtons = 0
        window.contentView?.forEachDescendant(withClassName: "PressButton") { button in
            if !button.isHiddenOrHasHiddenAncestor { plusButtons += 1 }
        }
        let width = collapsed ? nil : item.map { $0.viewController.view.frame.width.rounded() }
        return Sidebar(collapsed: collapsed, width: width, plusButtons: plusButtons)
    }

    /// The first `MainWindow` of a launch, made as the scene makes it, in a
    /// window off the screen at `alpha`.
    private func hostedWindow(_ state: AppState, alpha: CGFloat) -> NSWindow {
        let root = MainWindow(savedSidebar: state.sidebarOfNextWindow)
            .environment(state)
            .environment(TestModel.projectStore(state))
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 1000, height: 600),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = alpha
        window.contentViewController = NSHostingController(rootView: root)
        window.setContentSize(NSSize(width: 1000, height: 600))
        return window
    }

    private func close(_ window: NSWindow, _ state: AppState) {
        WindowAppearance.forgetSidebarWidthRestore(for: window)
        state.forgetWindowState(for: window)
        window.close()
    }

    /// A `gui-state.json` in a folder of its own with the windows `saved`.
    private func savedStore(_ saved: [WindowSnapshot]) -> GUIStateStore {
        let store = GUIStateStore(fileURL: TestModel.folder("gui").appending(path: "gui-state.json"))
        if !saved.isEmpty { store.save(GUIStateFile(version: GUIStateStore.currentVersion, windows: saved)) }
        return store
    }

    /// Every pane-area size that the first `MainWindow` of a launch reports
    /// in its first second (and up to 5 s for its first size), and the content size of its window. `saved` is
    /// the windows of `gui-state.json`. The window is made as the scene makes
    /// it. The test runs none of the waits of `PaneAreas`: it reads each size
    /// that the window reports.
    private func paneAreas(saved: [WindowSnapshot]) async throws -> ([CGSize], CGSize) {
        let state = TestModel.appState(guiStateStore: savedStore(saved))
        TestModel.project(state)
        var waits: [DispatchWorkItem] = []
        state.paneAreas.schedule = { _, work in waits.append(work) }
        let window = hostedWindow(state, alpha: 0)
        defer {
            waits.forEach { $0.cancel() }
            close(window, state)
        }
        window.orderFrontRegardless()
        var sizes: [CGSize] = []
        let start = Date()
        while Date().timeIntervalSince(start) < 1 || (sizes.isEmpty && Date().timeIntervalSince(start) < 5) {
            if let id = state.windows.first?.id, let size = state.paneAreas.current(in: id), sizes.last != size {
                sizes.append(size)
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        return (sizes, window.contentLayoutRect.size)
    }
}
