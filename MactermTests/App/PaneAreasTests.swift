import Foundation
@testable import Macterm
import Testing

/// When a window's pane area settles, and which window's area a tab that no
/// window shows takes (`PaneAreas`).
@MainActor
struct PaneAreasTests {
    /// A `PaneAreas` whose timers run only when the test says so.
    private final class Clock {
        var work: [DispatchWorkItem] = []
        var resizing: Set<UUID> = []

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
        areas.isResizing = { clock.resizing.contains($0) }
        return areas
    }

    private let window = UUID()
    private let project = UUID()

    @Test
    func the_first_size_of_a_window_settles_at_once() {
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
        clock.resizing = [window]
        areas.report(CGSize(width: 700, height: 500), project: project, window: window) { count += 1 }
        clock.runAll()
        clock.runAll()
        #expect(count == 1)
        clock.resizing = []
        clock.runAll()
        #expect(count == 2)
        #expect(areas.area(forProjectShownIn: [window]) == CGSize(width: 700, height: 500))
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
        areas.report(CGSize(width: 900, height: 600), project: UUID(), window: other) {}
        #expect(areas.area(forProjectShownIn: [first, second]) == CGSize(width: 1200, height: 800))
        #expect(areas.area(forProjectShownIn: [second, first]) == CGSize(width: 1200, height: 800))
        #expect(areas.area(forProjectShownIn: [first]) == CGSize(width: 400, height: 300))
        #expect(areas.area(forProjectShownIn: []) == CGSize(width: 900, height: 600))
        areas.forget(second)
        #expect(areas.area(forProjectShownIn: [first, second]) == CGSize(width: 400, height: 300))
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
}
