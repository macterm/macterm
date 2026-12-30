import Foundation
@testable import Macterm
import Testing

/// A remove from the sidebar (`AppState.requestRemove(_:in:store:)`): a
/// close of a row that the window does not show changes nothing in what the
/// window shows (issue 1362, UI review 1375). A close of the shown row
/// selects and shows the next row.
@MainActor
struct AppStateSidebarKeysTests {
    /// Two projects, `a` with two tabs and `b` with one, one scratch tab
    /// and one pinned tab, and a key window on the first tab of `a`.
    @MainActor
    private final class Fixture {
        let state: AppState
        let store: ProjectStore
        let a: Project
        let b: Project
        let window: WindowState
        let aTabs: [UUID]
        let bTab: UUID
        let scratchTab: UUID
        let scratch: UUID
        let pinnedTab: UUID
        let pinned: UUID

        init() throws {
            let tmp = FileManager.default.temporaryDirectory
            state = TestModel.appState(
                projectFiles: ProjectFileStore(
                    directoryURL: tmp.appendingPathComponent("macterm-tests-projects-\(UUID().uuidString)", isDirectory: true)
                )
            )
            state.sessionClient = .noop
            state.hasFinishedStartingPinnedTabs = true
            store = TestModel.projectStore(state)
            store.onAdd = { [state] in state.projectAdded($0) }
            a = try #require(store.create(name: "a", path: "/tmp/a"))
            b = try #require(store.create(name: "b", path: "/tmp/b"))
            state.incubatePane = { _ in }
            window = WindowState(activeProjectID: nil)
            state.registerWindow(window)
            state.noteKeyWindow(window)
            _ = try #require(state.createTab(projectID: a.id, projects: store.projects))
            aTabs = state.model.tabs(of: a.id).map(\.id)
            bTab = try #require(state.model.tabs(of: b.id).first?.id)
            pinnedTab = try #require(state.createPinnedTab())
            pinned = try #require(state.pinnedProjectID)
            scratchTab = try #require(state.createScratchTab())
            scratch = try #require(state.scratchProjectID)
            state.showTab(aTabs[0], of: a, in: window)
            publishRows()
            window.sidebar.selection = [.tab(projectID: a.id, tabID: aTabs[0])]
        }

        /// The rows of the sidebar, in order: the pinned row, the projects
        /// with their tabs, and the scratch row.
        func publishRows() {
            window.sidebar.orderedItems = [.tab(projectID: pinned, tabID: pinnedTab), .project(a.id)]
                + aTabs.map { .tab(projectID: a.id, tabID: $0) }
                + [.project(b.id), .tab(projectID: b.id, tabID: bTab), .tab(projectID: scratch, tabID: scratchTab)]
        }

        func showProjectScreenOfA() {
            state.showProjectScreen(a, in: window)
            window.sidebar.selection = [.project(a.id)]
        }

        /// The Close Tab of a row's menu: the row that the menu opened on.
        func closeFromMenu(_ row: SidebarItem) {
            state.requestRemove([row], in: window, store: store)
        }

        var shownTab: UUID? {
            window.showsProjectScreen ? nil : state.selectedTab(for: a.id, in: window)?.id
        }
    }

    @Test
    func closing_a_project_tab_that_the_window_does_not_show_keeps_the_shown_tab() throws {
        let f = try Fixture()
        f.closeFromMenu(.tab(projectID: f.b.id, tabID: f.bTab))
        #expect(f.state.model.tabs(of: f.b.id).isEmpty)
        #expect(f.window.activeProjectID == f.a.id)
        #expect(f.shownTab == f.aTabs[0])
        #expect(f.window.sidebar.selection == [.tab(projectID: f.a.id, tabID: f.aTabs[0])])
    }

    @Test
    func closing_a_project_tab_from_a_project_screen_keeps_the_screen() throws {
        let f = try Fixture()
        f.showProjectScreenOfA()
        f.closeFromMenu(.tab(projectID: f.b.id, tabID: f.bTab))
        #expect(f.window.activeProjectID == f.a.id)
        #expect(f.window.showsProjectScreen)
        #expect(f.window.sidebar.selection == [.project(f.a.id)])
    }

    @Test
    func closing_the_only_scratch_tab_that_the_window_does_not_show_keeps_the_shown_tab() throws {
        let f = try Fixture()
        f.closeFromMenu(.tab(projectID: f.scratch, tabID: f.scratchTab))
        #expect(f.state.model.tabs(of: f.scratch).isEmpty)
        #expect(f.window.activeProjectID == f.a.id)
        #expect(f.shownTab == f.aTabs[0])
    }

    @Test
    func closing_the_only_scratch_tab_from_a_project_screen_keeps_the_screen() throws {
        let f = try Fixture()
        f.showProjectScreenOfA()
        f.closeFromMenu(.tab(projectID: f.scratch, tabID: f.scratchTab))
        #expect(f.window.activeProjectID == f.a.id)
        #expect(f.window.showsProjectScreen)
    }

    @Test
    func closing_a_pinned_tab_that_the_window_does_not_show_keeps_the_shown_tab() throws {
        let f = try Fixture()
        f.closeFromMenu(.tab(projectID: f.pinned, tabID: f.pinnedTab))
        #expect(f.state.model.tabs(of: f.pinned).isEmpty)
        #expect(f.state.pinnedRecords.map(\.id) == [f.pinnedTab])
        #expect(f.window.activeProjectID == f.a.id)
        #expect(f.shownTab == f.aTabs[0])
    }

    @Test
    func closing_a_pinned_tab_from_a_project_screen_keeps_the_screen() throws {
        let f = try Fixture()
        f.showProjectScreenOfA()
        f.closeFromMenu(.tab(projectID: f.pinned, tabID: f.pinnedTab))
        #expect(f.window.activeProjectID == f.a.id)
        #expect(f.window.showsProjectScreen)
    }

    /// The close of the shown tab still selects and shows the next row.
    @Test
    func closing_the_shown_tab_shows_the_next_row() throws {
        let f = try Fixture()
        f.closeFromMenu(.tab(projectID: f.a.id, tabID: f.aTabs[0]))
        #expect(f.window.activeProjectID == f.a.id)
        #expect(f.shownTab == f.aTabs[1])
        #expect(f.window.sidebar.selection == [.tab(projectID: f.a.id, tabID: f.aTabs[1])])
    }

    /// The shown tab, Cmd-clicked out of a selection, has the highlight
    /// again after Close 2 Tabs of the rest (issue 1377).
    @Test
    func closing_a_selection_without_the_shown_tab_selects_the_shown_tab_again() throws {
        let f = try Fixture()
        f.window.sidebar.selection = [.tab(projectID: f.a.id, tabID: f.aTabs[1]), .tab(projectID: f.b.id, tabID: f.bTab)]
        f.state.requestRemove(f.window.sidebar.selection, in: f.window, store: f.store)
        #expect(f.shownTab == f.aTabs[0])
        #expect(f.window.sidebar.selection == [.tab(projectID: f.a.id, tabID: f.aTabs[0])])
    }

    /// A pinned tab of the remove leaves the selection though its row
    /// stays, so the shown tab has the highlight again (issue 1377).
    @Test
    func closing_a_pinned_tab_and_another_row_selects_the_shown_tab_again() throws {
        let f = try Fixture()
        f.window.sidebar.selection = [.tab(projectID: f.pinned, tabID: f.pinnedTab), .tab(projectID: f.b.id, tabID: f.bTab)]
        f.state.requestRemove(f.window.sidebar.selection, in: f.window, store: f.store)
        #expect(f.shownTab == f.aTabs[0])
        #expect(f.window.sidebar.selection == [.tab(projectID: f.a.id, tabID: f.aTabs[0])])
    }
}
