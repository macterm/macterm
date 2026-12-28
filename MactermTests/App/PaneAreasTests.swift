import AppKit
import Foundation
@testable import Macterm
import SwiftUI
import Testing

/// When a window's pane area settles, and which window's area a tab that no
/// window shows takes (`PaneAreas`).
@MainActor
struct PaneAreasTests {
    /// A `PaneAreas` whose timers run only when the test says so.
    private final class Clock {
        var work: [DispatchWorkItem] = []
        var layingOut: Set<UUID> = []

        func runAll() {
            let due = work
            work = []
            for item in due where !item.isCancelled {
                item.perform()
            }
        }
    }

    private func areas(_ clock: Clock) -> PaneAreas {
        let areas = PaneAreas()
        areas.schedule = { _, item in clock.work.append(item) }
        areas.isLayingOut = { clock.layingOut.contains($0) }
        return areas
    }

    private let window = UUID()
    private let project = UUID()

    @Test
    func the_first_size_of_the_first_window_settles_at_once() {
        let clock = Clock()
        let areas = areas(clock)
        var count = 0
        areas.report(CGSize(width: 800, height: 500), project: project, window: window) { count += 1 }
        #expect(count == 1)
        #expect(areas.area(forProjectShownIn: [window]) == CGSize(width: 800, height: 500))
    }

    /// The steps of a resize give one layout, at the last size.
    @Test
    func a_run_of_changes_settles_once_at_the_last_size() {
        let clock = Clock()
        let areas = areas(clock)
        var count = 0
        areas.report(CGSize(width: 800, height: 500), project: project, window: window) { count += 1 }
        for width in stride(from: 790, through: 600, by: -10) {
            areas.report(CGSize(width: CGFloat(width), height: 500), project: project, window: window) { count += 1 }
        }
        #expect(count == 1)
        #expect(areas.area(forProjectShownIn: [window]) == CGSize(width: 800, height: 500))
        clock.runAll()
        #expect(count == 2)
        #expect(areas.area(forProjectShownIn: [window]) == CGSize(width: 600, height: 500))
    }

    @Test
    func a_live_resize_settles_when_it_ends() {
        let clock = Clock()
        let areas = areas(clock)
        var count = 0
        areas.report(CGSize(width: 800, height: 500), project: project, window: window) { count += 1 }
        clock.layingOut = [window]
        areas.report(CGSize(width: 700, height: 500), project: project, window: window) { count += 1 }
        clock.runAll()
        clock.runAll()
        #expect(count == 1)
        clock.layingOut = []
        // A size that waited for a layout waits one more delay.
        clock.runAll()
        #expect(count == 1)
        clock.runAll()
        #expect(count == 2)
        #expect(areas.area(forProjectShownIn: [window]) == CGSize(width: 700, height: 500))
    }

    /// A new window first has the sidebar width of its content, and its
    /// saved width lands later (issue 1219). The wide size is never the
    /// area, also when a wait ends after the layout and before the window
    /// reports its new size.
    @Test
    func a_new_window_does_not_settle_the_size_from_before_its_sidebar_width() {
        let clock = Clock()
        let areas = areas(clock)
        let second = UUID()
        var settles: [CGSize] = []
        let size = CGSize(width: 800, height: 500)
        areas.report(size, project: project, window: window) { settles.append(size) }
        clock.layingOut = [second]
        let wide = CGSize(width: 864, height: 500)
        areas.report(wide, project: project, window: second) { settles.append(wide) }
        // Longer than the delay: the restore of the width takes its time.
        clock.runAll()
        clock.runAll()
        // The width lands. The wait that runs next must not commit the wide
        // size: SwiftUI reports the new size on a later turn.
        clock.layingOut = []
        clock.runAll()
        #expect(settles == [size])
        #expect(areas.area(forProjectShownIn: [window, second]) == size)
        areas.report(size, project: project, window: second) { settles.append(size) }
        clock.runAll()
        #expect(!settles.contains(wide))
        #expect(areas.area(forProjectShownIn: [window, second]) == size)
    }

    /// The first window waits for its sidebar too, and then settles once.
    @Test
    func the_first_window_waits_while_it_lays_out() {
        let clock = Clock()
        let areas = areas(clock)
        var count = 0
        clock.layingOut = [window]
        areas.report(CGSize(width: 864, height: 500), project: project, window: window) { count += 1 }
        #expect(count == 0)
        #expect(areas.area(forProjectShownIn: [window]) == nil)
        clock.layingOut = []
        areas.report(CGSize(width: 800, height: 500), project: project, window: window) { count += 1 }
        clock.runAll()
        #expect(count == 1)
        #expect(areas.area(forProjectShownIn: [window]) == CGSize(width: 800, height: 500))
    }

    /// A change back to the settled size before the delay lays out nothing.
    @Test
    func a_change_back_to_the_settled_size_lays_out_nothing() {
        let clock = Clock()
        let areas = areas(clock)
        var count = 0
        areas.report(CGSize(width: 800, height: 500), project: project, window: window) { count += 1 }
        areas.report(CGSize(width: 700, height: 500), project: project, window: window) { count += 1 }
        areas.report(CGSize(width: 800, height: 500), project: project, window: window) { count += 1 }
        clock.runAll()
        #expect(count == 1)
    }

    /// Another project at the same size is no resize: it settles at once.
    @Test
    func a_new_project_at_the_same_size_settles_at_once() {
        let clock = Clock()
        let areas = areas(clock)
        var count = 0
        areas.report(CGSize(width: 800, height: 500), project: project, window: window) { count += 1 }
        areas.report(CGSize(width: 800, height: 500), project: UUID(), window: window) { count += 1 }
        #expect(count == 2)
    }

    @Test
    func an_empty_size_is_ignored() {
        let clock = Clock()
        let areas = areas(clock)
        var count = 0
        areas.report(.zero, project: project, window: window) { count += 1 }
        #expect(count == 0)
        #expect(areas.area(forProjectShownIn: [window]) == nil)
    }

    /// Of the windows that show the project, the one that settled last
    /// decides. With none, the window that settled last decides.
    @Test
    func a_tab_that_no_window_shows_takes_the_area_that_settled_last() {
        let clock = Clock()
        let areas = areas(clock)
        let first = UUID()
        let second = UUID()
        let other = UUID()
        areas.report(CGSize(width: 400, height: 300), project: project, window: first) {}
        areas.report(CGSize(width: 1200, height: 800), project: project, window: second) {}
        clock.runAll()
        areas.report(CGSize(width: 900, height: 600), project: UUID(), window: other) {}
        clock.runAll()
        #expect(areas.area(forProjectShownIn: [first, second]) == CGSize(width: 1200, height: 800))
        #expect(areas.area(forProjectShownIn: [second, first]) == CGSize(width: 1200, height: 800))
        #expect(areas.area(forProjectShownIn: [first]) == CGSize(width: 400, height: 300))
        #expect(areas.area(forProjectShownIn: []) == CGSize(width: 900, height: 600))
        areas.forget(second)
        #expect(areas.area(forProjectShownIn: [first, second]) == CGSize(width: 400, height: 300))
    }

    /// SwiftUI can change the first size of a new window right after it, so
    /// another window's first size waits, and the two sizes give one layout.
    @Test
    func the_first_size_of_another_window_waits() {
        let clock = Clock()
        let areas = areas(clock)
        let second = UUID()
        var count = 0
        areas.report(CGSize(width: 800, height: 500), project: project, window: window) { count += 1 }
        areas.report(CGSize(width: 1200, height: 800), project: project, window: second) { count += 1 }
        areas.report(CGSize(width: 1200, height: 760), project: project, window: second) { count += 1 }
        #expect(count == 1)
        clock.runAll()
        #expect(count == 2)
        #expect(areas.area(forProjectShownIn: [second]) == CGSize(width: 1200, height: 760))
    }

    /// A window that does not count (minimized) is skipped while another
    /// window counts.
    @Test
    func a_window_that_does_not_count_is_skipped() {
        let clock = Clock()
        let areas = areas(clock)
        let minimized = UUID()
        areas.report(CGSize(width: 800, height: 500), project: project, window: window) {}
        areas.report(CGSize(width: 1200, height: 800), project: project, window: minimized) {}
        clock.runAll()
        areas.counts = { $0 != minimized }
        #expect(areas.area(forProjectShownIn: [window, minimized]) == CGSize(width: 800, height: 500))
        #expect(areas.area(forProjectShownIn: [minimized]) == CGSize(width: 800, height: 500))
        areas.counts = { _ in false }
        #expect(areas.area(forProjectShownIn: []) == CGSize(width: 1200, height: 800))
    }

    /// A settle of a window that does not count does not make it the window
    /// that settled last.
    @Test
    func a_settle_of_a_window_that_does_not_count_keeps_its_order() {
        let clock = Clock()
        let areas = areas(clock)
        let minimized = UUID()
        areas.report(CGSize(width: 1200, height: 800), project: project, window: minimized) {}
        areas.report(CGSize(width: 800, height: 500), project: project, window: window) {}
        clock.runAll()
        areas.counts = { $0 != minimized }
        areas.report(CGSize(width: 1200, height: 800), project: UUID(), window: minimized) {}
        areas.counts = { _ in true }
        #expect(areas.area(forProjectShownIn: []) == CGSize(width: 800, height: 500))
    }

    @Test
    func forget_says_whether_the_window_had_an_area() {
        let clock = Clock()
        let areas = areas(clock)
        #expect(!areas.forget(window))
        areas.report(CGSize(width: 800, height: 500), project: project, window: window) {}
        #expect(areas.forget(window))
        #expect(areas.area(forProjectShownIn: []) == nil)
    }

    /// A project, the tab that its window shows, and a second tab that no
    /// window shows.
    private func twoTabs() throws -> (AppState, Project, WindowState, hidden: TerminalTab) {
        let state = TestModel.appState()
        let project = TestModel.project(state)
        let window = WindowState(activeProjectID: project.id)
        state.registerWindow(window)
        let shown = try #require(state.selectedTab(for: project.id, in: window))
        let root = SplitNode.pane(Pane(projectPath: "/tmp", projectID: project.id))
        let hidden = try #require(state.writer.tabCreate(in: project.id, root: root, focus: false))
        #expect(state.isShown(shown, in: project.id))
        #expect(!state.isShown(hidden, in: project.id))
        return (state, project, window, hidden)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(2)
        while !condition(), Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// The settle lays out the tabs that no window shows, and only those.
    @Test
    func a_settle_lays_out_the_tabs_that_no_window_shows() async throws {
        let (state, project, window, hidden) = try twoTabs()
        var laidOut: [UUID: CGSize] = [:]
        state.layOutBackgroundTab = { tab, size in
            laidOut[tab.id] = size
            return []
        }
        state.paneAreaChanged(CGSize(width: 800, height: 500), project: project.id, in: window)
        try await waitUntil { !laidOut.isEmpty }
        #expect(laidOut == [hidden.id: CGSize(width: 800, height: 500)])
    }

    /// A split of a tab that no window shows lays out the tab again, so the
    /// old pane takes its new half.
    @Test
    func a_change_of_a_hidden_tab_lays_it_out() async throws {
        let (state, project, window, hidden) = try twoTabs()
        var laidOut: [UUID] = []
        state.layOutBackgroundTab = { tab, _ in
            laidOut.append(tab.id)
            return []
        }
        state.paneAreaChanged(CGSize(width: 800, height: 500), project: project.id, in: window)
        try await waitUntil { !laidOut.isEmpty }
        laidOut = []
        let first = try #require(hidden.splitRoot.allPanes().first)
        let second = Pane(projectPath: "/tmp", projectID: project.id)
        let root = SplitNode.split(SplitBranch(direction: .horizontal, first: .pane(first), second: .pane(second)))
        #expect(state.writer.tabLayout(hidden.id, root: root, focusedPaneID: first.id))
        #expect(laidOut == [hidden.id])
    }

    /// A new background pane starts at its size in the area.
    @Test
    func a_new_background_pane_starts_at_its_size_in_the_area() throws {
        let (state, project, window, hidden) = try twoTabs()
        let pane = try #require(hidden.splitRoot.allPanes().first)
        #expect(state.backgroundPaneSize(of: pane) == nil)
        state.layOutBackgroundTab = { _, _ in [] }
        state.paneAreaChanged(CGSize(width: 800, height: 500), project: project.id, in: window)
        #expect(state.backgroundPaneSize(of: pane) == CGSize(width: 800, height: 500))
    }

    /// The close of a window gives the tabs that had its area the area of a
    /// window that stays.
    @Test
    func a_closed_window_gives_its_tabs_the_area_of_a_window_that_stays() async throws {
        let state = TestModel.appState()
        let project = TestModel.project(state)
        let small = state.canonicalWindowState(for: NSWindow(), proposed: WindowState(activeProjectID: project.id))
        let largeWindow = NSWindow()
        let large = state.canonicalWindowState(for: largeWindow, proposed: WindowState(activeProjectID: project.id))
        let root = SplitNode.pane(Pane(projectPath: "/tmp", projectID: project.id))
        let hidden = try #require(state.writer.tabCreate(in: project.id, root: root, focus: false))
        var laidOut: [UUID: CGSize] = [:]
        state.layOutBackgroundTab = { tab, size in
            laidOut[tab.id] = size
            return []
        }
        state.paneAreas.schedule = { _, work in DispatchQueue.main.async(execute: work) }
        // The test's windows are not on screen.
        state.paneAreas.counts = { _ in true }
        state.paneAreaChanged(CGSize(width: 800, height: 500), project: project.id, in: small)
        state.paneAreaChanged(CGSize(width: 1400, height: 900), project: project.id, in: large)
        try await waitUntil { laidOut[hidden.id] == CGSize(width: 1400, height: 900) }
        try #require(laidOut[hidden.id] == CGSize(width: 1400, height: 900))
        state.windowDidClose(largeWindow)
        try await waitUntil { laidOut[hidden.id] == CGSize(width: 800, height: 500) }
        #expect(laidOut[hidden.id] == CGSize(width: 800, height: 500))
    }

    /// A minimize of a window lays out the tabs that no window shows at the
    /// area of a window that counts.
    @Test
    func a_minimized_window_gives_its_tabs_the_area_of_a_window_that_counts() async throws {
        let state = TestModel.appState()
        let project = TestModel.project(state)
        let small = state.canonicalWindowState(for: NSWindow(), proposed: WindowState(activeProjectID: project.id))
        let largeWindow = NSWindow()
        let large = state.canonicalWindowState(for: largeWindow, proposed: WindowState(activeProjectID: project.id))
        let root = SplitNode.pane(Pane(projectPath: "/tmp", projectID: project.id))
        let hidden = try #require(state.writer.tabCreate(in: project.id, root: root, focus: false))
        var laidOut: [UUID: CGSize] = [:]
        state.layOutBackgroundTab = { tab, size in
            laidOut[tab.id] = size
            return []
        }
        state.paneAreas.schedule = { _, work in DispatchQueue.main.async(execute: work) }
        // The test's windows are not on screen.
        state.paneAreas.counts = { _ in true }
        state.paneAreaChanged(CGSize(width: 800, height: 500), project: project.id, in: small)
        state.paneAreaChanged(CGSize(width: 1400, height: 900), project: project.id, in: large)
        try await waitUntil { laidOut[hidden.id] == CGSize(width: 1400, height: 900) }
        try #require(laidOut[hidden.id] == CGSize(width: 1400, height: 900))
        state.paneAreas.counts = { $0 != large.id }
        state.terminalWindowVisibilityChanged(largeWindow)
        #expect(laidOut[hidden.id] == CGSize(width: 800, height: 500))
    }

    // MARK: - The panes at a launch (UI review 1314)

    /// A launch starts no restored pane before the window has its last size:
    /// not at the size from before the sidebar has its saved width, and not
    /// with no size. Each pane then starts one time, at its size in the area.
    @Test
    func at_a_launch_the_panes_start_at_the_settled_size_only() async throws {
        let (state, project, window, hidden) = try twoTabs()
        let pane = try #require(hidden.splitRoot.allPanes().first)
        var started: [UUID: [CGSize?]] = [:]
        state.incubatePane = { [weak state] in started[$0.id, default: []].append(state?.backgroundPaneSize(of: $0)) }
        state.layOutBackgroundTab = { _, _ in [] }
        let clock = Clock()
        state.paneAreas.schedule = { _, item in clock.work.append(item) }
        var hasSidebarWidth = false
        state.paneAreas.isLayingOut = { _ in !hasSidebarWidth }

        state.holdWarmsUntilPaneArea()
        state.restoreWindows(adopting: window)
        state.warmStaggered([pane])
        // A second path of the launch names the same pane.
        state.warmStaggered([pane])
        state.paneAreaChanged(CGSize(width: 864, height: 500), project: project.id, in: window)
        clock.runAll()
        try await Task.sleep(for: .milliseconds(50))
        #expect(started.isEmpty)

        hasSidebarWidth = true
        state.paneAreaChanged(CGSize(width: 800, height: 500), project: project.id, in: window)
        clock.runAll()
        try await waitUntil { !started.isEmpty }
        #expect(started == [pane.id: [CGSize(width: 800, height: 500)]])

        // After the launch, a pane starts at once.
        state.warmStaggered([pane])
        #expect(started[pane.id]?.count == 2)
    }

    /// With two restored windows, no pane starts before each has its area: a
    /// pane of the project of the second one would start at the size of the
    /// first.
    @Test
    func at_a_launch_the_panes_wait_for_each_window() async throws {
        let (state, project, window, hidden) = try twoTabs()
        let pane = try #require(hidden.splitRoot.allPanes().first)
        let other = TestModel.project(state, name: "other", select: false)
        let second = WindowState(activeProjectID: other.id)
        state.registerWindow(second)
        let root = SplitNode.pane(Pane(projectPath: "/tmp", projectID: other.id))
        let otherHidden = try #require(state.writer.tabCreate(in: other.id, root: root, focus: false))
        let otherPane = try #require(otherHidden.splitRoot.allPanes().first)
        var started: [UUID: CGSize?] = [:]
        state.incubatePane = { [weak state] in started[$0.id] = state?.backgroundPaneSize(of: $0) }
        state.layOutBackgroundTab = { _, _ in [] }
        let clock = Clock()
        state.paneAreas.schedule = { _, item in clock.work.append(item) }

        state.holdWarmsUntilPaneArea()
        state.restoreWindows(adopting: window)
        state.warmStaggered([pane, otherPane])
        state.paneAreaChanged(CGSize(width: 800, height: 500), project: project.id, in: window)
        try await Task.sleep(for: .milliseconds(50))
        #expect(started.isEmpty)
        state.paneAreaChanged(CGSize(width: 1400, height: 900), project: other.id, in: second)
        clock.runAll()
        try await waitUntil { started.count == 2 }
        #expect(started == [
            pane.id: CGSize(width: 800, height: 500), otherPane.id: CGSize(width: 1400, height: 900),
        ])
    }

    /// The real rule of the app: a window lays out until its sidebar has its
    /// saved width, and a model that comes late does not end that.
    @Test
    func a_window_whose_sidebar_waits_for_its_width_lays_out() {
        let state = TestModel.appState()
        let window = offScreenWindow(CGSize(width: 800, height: 500))
        defer { window.close() }
        window.isReleasedWhenClosed = false
        let windowState = state.canonicalWindowState(for: window, proposed: WindowState())
        #expect(!state.paneAreas.isLayingOut(windowState.id))
        WindowAppearance.armSidebarWidthRestore(for: window) { nil }
        #expect(state.paneAreas.isLayingOut(windowState.id))
        WindowAppearance.forgetSidebarWidthRestore(for: window)
        #expect(!state.paneAreas.isLayingOut(windowState.id))
    }

    /// A window whose sidebar was hidden at the quit can show the column at
    /// its content width first. It lays out until the column is closed, so
    /// the panes do not start at the narrower area (issue 1325).
    @Test
    func a_window_whose_hidden_sidebar_is_still_open_lays_out() async throws {
        let state = TestModel.appState()
        let window = offScreenWindow(CGSize(width: 800, height: 500))
        defer { window.close() }
        window.isReleasedWhenClosed = false
        let split = NSSplitViewController()
        let sidebar = NSSplitViewItem(sidebarWithViewController: Self.controller(width: 200))
        split.addSplitViewItem(sidebar)
        split.addSplitViewItem(NSSplitViewItem(viewController: Self.controller(width: 600)))
        window.contentViewController = split
        window.contentView?.layoutSubtreeIfNeeded()
        let windowState = state.canonicalWindowState(for: window, proposed: WindowState())
        WindowAppearance.armSidebarWidthRestore(for: window) { .init(width: 200, visible: false) }
        defer { WindowAppearance.forgetSidebarWidthRestore(for: window) }

        // Some tries of the restore, 50 ms apart.
        try await Task.sleep(for: .milliseconds(300))
        #expect(state.paneAreas.isLayingOut(windowState.id))
        sidebar.isCollapsed = true
        try await waitUntil { !state.paneAreas.isLayingOut(windowState.id) }
        #expect(!state.paneAreas.isLayingOut(windowState.id))
    }

    private static func controller(width: CGFloat) -> NSViewController {
        let controller = NSViewController()
        controller.view = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 500))
        return controller
    }

    /// A hidden sidebar closes with an animation after the window got its
    /// record. The steps of it do not settle.
    @Test
    func the_first_size_after_a_layout_waits_too() {
        let clock = Clock()
        let areas = areas(clock)
        var settles: [CGFloat] = []
        clock.layingOut = [window]
        for width in [640.0, 700, 760, 800] {
            areas.report(CGSize(width: width, height: 500), project: project, window: window) { settles.append(width) }
            clock.layingOut = []
        }
        #expect(settles.isEmpty)
        clock.runAll()
        #expect(settles == [800])
    }

    /// A window that gives no area holds the panes only for a time, and a
    /// pane that closed in that time does not start.
    @Test
    func a_launch_with_no_area_starts_the_panes_that_are_left() async throws {
        let (state, _, _, hidden) = try twoTabs()
        let pane = try #require(hidden.splitRoot.allPanes().first)
        let closed = Pane(projectPath: "/tmp", projectID: pane.projectID)
        var started: [UUID] = []
        state.incubatePane = { started.append($0.id) }
        state.holdWarmsUntilPaneArea(timeout: 0.05)
        state.warmStaggered([closed, pane])
        #expect(started.isEmpty)
        try await waitUntil { !started.isEmpty }
        #expect(started == [pane.id])
    }

    // MARK: - The window's content area (UI review 1304)

    /// Show the content of a window (`WindowContentView`) in `window`, which
    /// is not on screen.
    private func host(_ state: AppState, _ windowState: WindowState, in window: NSWindow) {
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: WindowContentView()
                .environment(state)
                .environment(windowState)
                .environment(TestModel.projectStore(state))
        )
        window.alphaValue = 0
        window.orderFrontRegardless()
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private func offScreenWindow(_ size: CGSize) -> NSWindow {
        NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: size),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
    }

    /// The project screen gives each pane of a tab with four panes its
    /// quarter of the window's area, and the cards the shape of that area. No
    /// window drew a terminal.
    @Test
    func the_project_screen_gives_the_tabs_the_size_of_the_window_area() async throws {
        let state = TestModel.appState()
        let project = TestModel.project(state)
        let area = CGSize(width: 901, height: 601)
        let window = offScreenWindow(area)
        defer { window.close() }
        let windowState = state.canonicalWindowState(for: window, proposed: WindowState(activeProjectID: project.id))
        state.showProjectScreen(project, in: windowState)
        let panes = (0 ..< 4).map { _ in Pane(projectPath: "/tmp", projectID: project.id) }
        func column(_ top: Pane, _ bottom: Pane) -> SplitNode {
            .split(SplitBranch(direction: .vertical, first: .pane(top), second: .pane(bottom)))
        }
        let root = SplitNode.split(SplitBranch(
            direction: .horizontal, first: column(panes[0], panes[1]), second: column(panes[2], panes[3])
        ))
        let active = try #require(state.model.tabs(of: project.id).first)
        let grid = try #require(state.writer.tabCreate(in: project.id, root: root, focus: false))
        var laidOut: [UUID: CGSize] = [:]
        state.layOutBackgroundTab = { tab, size in
            laidOut[tab.id] = size
            return []
        }
        #expect(state.paneAreaAspect(in: windowState) == nil)

        host(state, windowState, in: window)
        try await waitUntil { laidOut.count == 2 }

        #expect(laidOut == [active.id: area, grid.id: area])
        #expect(state.paneAreaAspect(in: windowState) == area.width / area.height)
        for pane in panes {
            #expect(state.backgroundPaneSize(of: pane) == CGSize(width: 450, height: 300))
        }
    }

    /// A window with no project gives its area too: a sidebar row of any
    /// project can show a card there.
    @Test
    func a_window_with_no_project_gives_its_area() async throws {
        let state = TestModel.appState()
        let project = TestModel.project(state)
        let area = CGSize(width: 820, height: 510)
        let window = offScreenWindow(area)
        defer { window.close() }
        let windowState = state.canonicalWindowState(for: window, proposed: WindowState(activeProjectID: nil))
        windowState.activeProjectID = nil
        let pane = try #require(state.model.tabs(of: project.id).first?.splitRoot.allPanes().first)
        state.layOutBackgroundTab = { _, _ in [] }
        host(state, windowState, in: window)
        try await waitUntil { state.backgroundPaneSize(of: pane) != nil }
        #expect(state.backgroundPaneSize(of: pane) == area)
    }

    /// A view that SwiftUI made for no window reports nothing.
    @Test
    func a_view_of_an_unregistered_window_reports_nothing() async throws {
        let state = TestModel.appState()
        let window = offScreenWindow(CGSize(width: 820, height: 510))
        defer { window.close() }
        let stray = WindowState(activeProjectID: nil)
        host(state, stray, in: window)
        try await Task.sleep(for: .milliseconds(200))
        #expect(state.paneAreaAspect(in: stray) == nil)
    }

    /// The switcher's cards take the shape of the key window's area.
    @Test
    func the_switcher_takes_the_shape_of_the_window_area() throws {
        let (state, project, window, _) = try twoTabs()
        let shows = Preferences.shared.showTabSwitcherOverlay
        Preferences.shared.showTabSwitcherOverlay = true
        defer { Preferences.shared.showTabSwitcherOverlay = shows }
        state.layOutBackgroundTab = { _, _ in [] }
        state.tabCycler.setRendersForPreview = { _, _ in }
        state.noteKeyWindow(window)
        state.paneAreaChanged(CGSize(width: 900, height: 300), project: project.id, in: window)
        state.cycleRecentTab(projectID: project.id)
        defer { _ = state.tabCycler.finish() }
        #expect(state.paneContainerAspect == 3)
    }

    /// The cards follow a resize at once, before the size settles, and a
    /// closed window keeps no size.
    @Test
    func the_current_area_is_the_last_reported_one() {
        let clock = Clock()
        let areas = areas(clock)
        areas.report(CGSize(width: 800, height: 500), project: project, window: window) {}
        areas.report(CGSize(width: 600, height: 500), project: project, window: window) {}
        #expect(areas.area(forProjectShownIn: [window]) == CGSize(width: 800, height: 500))
        #expect(areas.current(in: window) == CGSize(width: 600, height: 500))
        areas.forget(window)
        #expect(areas.current(in: window) == nil)
    }
}
