import Foundation
@testable import Macterm
import Testing

/// The target of commands (design 013 §2.1), the one engine of Close Tab
/// and Remove Project (§2.4), and the actions on a node that act on the
/// target: Rename, Move Up, Move Down and Move to Project (§2.3, §2.6,
/// §2.7). `AppState.commandTarget(store:)`, `AppState.requestRemove`,
/// `AppState.moveNodes`.
@MainActor
struct CommandTargetTests {
    /// Two top-level projects, `a` and `b`, each with tabs, and a key window
    /// on the last tab of `a`.
    @MainActor
    private final class Fixture {
        let state: AppState
        let store: ProjectStore
        let a: Project
        let b: Project
        let window: WindowState
        var ctx: AppCommandContext { AppCommandContext(appState: state, projectStore: store) }

        init() throws {
            let tmp = FileManager.default.temporaryDirectory
            state = TestModel.appState(
                projectFiles: ProjectFileStore(
                    directoryURL: tmp.appendingPathComponent("macterm-tests-projects-\(UUID().uuidString)", isDirectory: true)
                )
            )
            store = TestModel.projectStore(state)
            store.onAdd = { [state] in state.projectAdded($0) }
            a = try #require(store.create(name: "a", path: "/tmp/a"))
            b = try #require(store.create(name: "b", path: "/tmp/b"))
            state.incubatePane = { _ in }
            window = WindowState(activeProjectID: nil)
            state.registerWindow(window)
            state.noteKeyWindow(window)
            state.selectProject(b, in: window)
            state.selectProject(a, in: window)
        }

        func tabs(of project: Project) -> [UUID] {
            state.model.tabs(of: project.id).map(\.id)
        }

        @discardableResult
        func newTab(in project: Project) throws -> UUID {
            try #require(state.createTab(projectID: project.id, projects: store.projects))
        }

        /// Select `rows` in the sidebar, as a click does, with the rows that
        /// the sidebar shows.
        func select(_ rows: Set<SidebarItem>) {
            publishRows()
            window.sidebar.selection = rows
        }

        /// The rows of the sidebar, in order, as `SidebarContent` publishes them.
        func publishRows() {
            window.sidebar.orderedItems = [.project(a.id)] + tabs(of: a).map { .tab(projectID: a.id, tabID: $0) }
                + [.project(b.id)] + tabs(of: b).map { .tab(projectID: b.id, tabID: $0) }
        }
    }

    // MARK: - The target

    @Test
    func the_target_is_the_shown_tab_and_on_the_project_screen_the_project() throws {
        let f = try Fixture()
        let tab = try #require(f.state.selectedTab(for: f.a.id, in: f.window))
        #expect(f.state.commandTarget(store: f.store) == [.tab(projectID: f.a.id, tabID: tab.id)])

        f.state.showProjectScreen(f.a, in: f.window)
        #expect(f.state.commandTarget(store: f.store) == [.project(f.a.id)])
    }

    @Test
    func a_selection_of_more_rows_is_the_target_until_the_user_works_in_a_pane() throws {
        let f = try Fixture()
        let bTab = try #require(f.tabs(of: f.b).first)
        let shown = try #require(f.state.selectedTab(for: f.a.id, in: f.window))
        f.publishRows()
        f.select([.tab(projectID: f.b.id, tabID: bTab), .project(f.a.id)])
        #expect(
            f.state.commandTarget(store: f.store) == [.project(f.a.id), .tab(projectID: f.b.id, tabID: bTab)],
            "the selection, in the order of the rows"
        )

        // A key or a click in a pane collapses the selection to the shown
        // tab, so the highlighted rows are the target.
        f.state.collapseSidebarSelection(in: f.window)
        #expect(f.window.sidebar.selection == [.tab(projectID: f.a.id, tabID: shown.id)])
        #expect(f.state.commandTarget(store: f.store) == [.tab(projectID: f.a.id, tabID: shown.id)])
    }

    @Test
    func two_selected_projects_are_the_target_on_the_project_screen() throws {
        let f = try Fixture()
        f.state.showProjectScreen(f.a, in: f.window)
        f.select([.project(f.a.id), .project(f.b.id)])
        #expect(AppCommand.removeProject.title(in: f.ctx) == "Remove 2 Projects")
        #expect(AppCommand.closeTab.action(in: f.ctx) == nil)
        let rows = try #require(CommandSource().emptyItems(context: PaletteContext(appState: f.state, projectStore: f.store)))
        #expect(rows.contains { $0.title == "Remove 2 Projects" }, "the palette offers it")
        f.state.isCommandPaletteVisible = true
        #expect(AppCommand.removeProject.title(in: f.ctx) == "Remove 2 Projects", "also with the palette up")
        f.state.isCommandPaletteVisible = false
    }

    @Test
    func a_focus_that_code_gives_back_keeps_the_selection() throws {
        let f = try Fixture()
        let bTab = try #require(f.tabs(of: f.b).first)
        let shown = try #require(f.state.selectedTab(for: f.a.id, in: f.window))
        f.select([.tab(projectID: f.b.id, tabID: bTab), .project(f.a.id)])
        // The palette closes and gives the focus back to the pane.
        let pane = try #require(shown.focusedPaneID ?? shown.splitRoot.allPanes().first?.id)
        f.state.focusPane(pane, projectID: f.a.id, windowID: f.window.id)
        #expect(f.state.commandTarget(store: f.store).count == 2)
    }

    @Test
    func a_row_that_the_sidebar_does_not_show_is_not_in_the_target() throws {
        let f = try Fixture()
        let second = try f.newTab(in: f.a)
        let first = try #require(f.tabs(of: f.a).first)
        f.select([.tab(projectID: f.a.id, tabID: first), .tab(projectID: f.a.id, tabID: second)])
        // Project a closes: its tab rows leave the sidebar.
        f.window.sidebar.orderedItems = [.project(f.a.id), .project(f.b.id)]
        #expect(f.state.commandTarget(store: f.store).count == 1, "the shown tab")
    }

    @Test
    func a_hidden_sidebar_gives_no_target() throws {
        let f = try Fixture()
        let bTab = try #require(f.tabs(of: f.b).first)
        f.select([.tab(projectID: f.b.id, tabID: bTab), .project(f.a.id)])
        f.window.sidebarVisible = false
        #expect(f.state.commandTarget(store: f.store).count == 1, "the shown tab")
    }

    @Test
    func the_title_follows_the_selection() throws {
        let f = try Fixture()
        let second = try f.newTab(in: f.a)
        let first = try #require(f.tabs(of: f.a).first)
        #expect(AppCommand.closeTab.title(in: f.ctx) == "Close Tab")
        f.select([.tab(projectID: f.a.id, tabID: first), .tab(projectID: f.a.id, tabID: second)])
        #expect(AppCommand.closeTab.title(in: f.ctx) == "Close 2 Tabs")
        f.state.collapseSidebarSelection(in: f.window)
        #expect(AppCommand.closeTab.title(in: f.ctx) == "Close Tab")
    }

    @Test
    func the_palette_records_the_target_when_it_opens() throws {
        let f = try Fixture()
        let bTab = try #require(f.tabs(of: f.b).first)
        f.publishRows()
        let selection: [SidebarItem] = [.project(f.a.id), .tab(projectID: f.b.id, tabID: bTab)]
        f.select(Set(selection))

        f.state.isCommandPaletteVisible = true
        // A change of the selection while the palette is up does not move
        // the target.
        f.window.sidebar.selection = []
        #expect(f.state.commandTarget(store: f.store) == selection)
        #expect(AppCommand.closeTab.action(in: f.ctx) == nil, "a mixed set is neither Close Tab nor Remove Project")
        #expect(AppCommand.removeProject.action(in: f.ctx) == nil)

        f.state.isCommandPaletteVisible = false
        #expect(f.window.paletteTarget == nil)
        #expect(f.state.commandTarget(store: f.store).count == 1, "the shown tab again")
    }

    @Test
    func the_project_of_pinned_tabs_is_not_a_node() throws {
        let f = try Fixture()
        let pinned = try f.newTab(in: f.b)
        f.state.pinTab(pinned, fromProject: f.b.id)
        let pinnedProject = try #require(f.state.pinnedProjectID)
        f.select([.project(pinnedProject), .project(f.a.id)])
        f.window.sidebar.orderedItems.insert(.project(pinnedProject), at: 0)
        #expect(f.state.commandTarget(store: f.store) == [.project(f.a.id)], "Pinned is not a project to remove")
        #expect(AppCommand.removeProject.title(in: f.ctx) == "Remove Project")
    }

    // MARK: - Two actions, one engine

    @Test
    func close_tab_acts_on_tabs_and_remove_project_on_projects() throws {
        let f = try Fixture()
        #expect(AppCommand.closeTab.action(in: f.ctx) != nil)
        #expect(AppCommand.removeProject.paletteSubtitle(in: f.ctx) == "a", "the project of the shown tab")
        #expect(AppCommand.closeTab.paletteSubtitle(in: f.ctx) != nil, "the row names the tab")
        #expect(AppCommand.removeProject.paletteSubtitlePath(in: f.ctx) == ["a"], "the row draws the project path")
        #expect(AppCommand.closeTab.paletteSubtitlePath(in: f.ctx) == nil, "a tab title is not a path")

        f.state.showProjectScreen(f.a, in: f.window)
        #expect(AppCommand.closeTab.action(in: f.ctx) == nil, "no hidden tab closes")
        #expect(AppCommand.removeProject.action(in: f.ctx) != nil)
        #expect(AppCommand.removeProject.title(in: f.ctx) == "Remove Project")
        #expect(AppCommand.removeProject.paletteSubtitle(in: f.ctx) == "a", "the row names the project")

        f.publishRows()
        f.select([.project(f.a.id), .project(f.b.id)])
        #expect(AppCommand.removeProject.title(in: f.ctx) == "Remove 2 Projects")
        #expect(AppCommand.closeTab.title(in: f.ctx) == "Close Tab", "the count is of its own kind")
        #expect(AppCommand.closeTab.action(in: f.ctx) == nil)
    }

    @Test
    func a_mixed_set_keeps_both_titles_plain() throws {
        let f = try Fixture()
        let bTab = try #require(f.tabs(of: f.b).first)
        f.select([.project(f.a.id), .tab(projectID: f.b.id, tabID: bTab)])
        #expect(AppCommand.closeTab.title(in: f.ctx) == "Close Tab")
        #expect(AppCommand.removeProject.title(in: f.ctx) == "Remove Project")
    }

    @Test
    func remove_project_from_a_shown_tab_removes_its_project() throws {
        let f = try Fixture()
        let remove = try #require(AppCommand.removeProject.action(in: f.ctx))
        remove()
        #expect(f.state.pendingDialog == nil, "no process runs: no question")
        #expect(f.store.row(f.a.id) == nil)
    }

    // MARK: - Remove

    @Test
    func close_tab_closes_the_shown_tab() throws {
        let f = try Fixture()
        let tab = try f.newTab(in: f.a)
        let close = try #require(AppCommand.closeTab.action(in: f.ctx))
        close()
        #expect(!f.tabs(of: f.a).contains(tab))
        #expect(f.store.row(f.a.id) != nil)
    }

    @Test
    func close_tab_and_close_pane_ask_about_what_they_close() throws {
        let f = try Fixture()
        f.state.paneNeedsConfirmClose = { _ in true }
        let tab = try #require(f.state.selectedTab(for: f.a.id, in: f.window))

        let closeTab = try #require(AppCommand.closeTab.action(in: f.ctx))
        closeTab()
        #expect(f.state.pendingDialog?.kind == .closeTab(tabID: tab.id, projectID: f.a.id))
        #expect(f.state.pendingDialog?.message == "A process is still running in this tab. Closing the tab ends it.")
        f.state.dismissPendingDialog()

        // Close Pane on the last pane also closes the tab.
        let pane = try #require(tab.splitRoot.allPanes().first)
        let closePane = try #require(AppCommand.closePane.action(in: f.ctx))
        closePane()
        #expect(f.state.pendingDialog?.kind == .closePane(paneID: pane.id, projectID: f.a.id))
        #expect(
            f.state.pendingDialog?.message
                == "A process is still running in this pane. Closing the pane ends it and closes the tab."
        )
        f.state.dismissPendingDialog()

        // With a split, only the pane goes.
        f.state.splitPane(direction: .vertical, projectID: f.a.id, projects: f.store.projects)
        #expect(tab.splitRoot.allPanes().count == 2)
        let closeSplitPane = try #require(AppCommand.closePane.action(in: f.ctx))
        closeSplitPane()
        #expect(f.state.pendingDialog?.message == "A process is still running in this pane. Close the pane anyway?")
    }

    @Test
    func remove_on_the_project_screen_asks_with_the_counts_of_the_project() throws {
        let f = try Fixture()
        f.state.paneNeedsConfirmClose = { _ in true }
        f.state.showProjectScreen(f.a, in: f.window)
        let remove = try #require(AppCommand.removeProject.action(in: f.ctx))
        remove()
        #expect(f.state.pendingDialog?.kind == .removeProject(f.a.id))
        #expect(f.state.pendingDialog?.message == "This project contains 1 tab. A process is still running.")
        f.state.confirmPendingDialog()
        #expect(f.store.row(f.a.id) == nil)
    }

    @Test
    func a_mixed_set_asks_one_question_and_removes_every_node() throws {
        let f = try Fixture()
        f.state.paneNeedsConfirmClose = { _ in true }
        let bTabs = try [#require(f.tabs(of: f.b).first), f.newTab(in: f.b)]
        f.state.requestRemove([.project(f.a.id), .tab(projectID: f.b.id, tabID: bTabs[0])], store: f.store)

        #expect(f.state.pendingDialog?.kind == .removeSelection)
        #expect(f.state.pendingDialog?.title == "Remove 2 Items?")
        #expect(f.state.pendingDialog?.confirmTitle == "Remove")
        #expect(
            f.state.pendingDialog?.message == "The selected items contain 2 tabs. A process is still running.",
            "the tab of a and the selected tab of b"
        )
        #expect(f.store.row(f.a.id) != nil, "nothing goes before the answer")

        f.state.confirmPendingDialog()
        #expect(f.store.row(f.a.id) == nil)
        #expect(f.tabs(of: f.b) == [bTabs[1]])
    }

    @Test
    func a_tab_whose_project_goes_is_not_counted_or_closed_twice() throws {
        let f = try Fixture()
        f.state.paneNeedsConfirmClose = { _ in true }
        let aTab = try #require(f.tabs(of: f.a).first)
        f.state.requestRemove([.project(f.a.id), .tab(projectID: f.a.id, tabID: aTab)], store: f.store)

        // Two selected rows: the question of a set, with the count of the
        // rows as the menu says, and the tab counted once.
        #expect(f.state.pendingDialog?.title == "Remove 2 Items?")
        #expect(f.state.pendingDialog?.message == "The selected items contain 1 tab. A process is still running.")
    }

    @Test
    func a_project_inside_a_selected_project_goes_with_it() throws {
        let f = try Fixture()
        f.state.paneNeedsConfirmClose = { _ in true }
        let child = try #require(f.store.create(name: "child", path: "/tmp/child", parent: f.b.id))
        f.state.requestRemove([.project(f.a.id), .project(f.b.id), .project(child.id)], store: f.store)
        #expect(
            f.state.pendingDialog?.message == "The selected projects contain 3 tabs and 1 nested project. A process is still running.",
            "each project has its first tab"
        )
        #expect(f.state.pendingDialog?.title == "Remove 3 Projects?", "the count of the selected rows, as the menu says")
        f.state.confirmPendingDialog()
        #expect(f.store.projects.isEmpty)
    }

    @Test
    func an_idle_set_of_projects_and_tabs_goes_at_once() throws {
        let f = try Fixture()
        let child = try #require(f.store.create(name: "child", path: "/tmp/child", parent: f.b.id))
        let bTab = try f.newTab(in: f.b)
        f.state.requestRemove([.project(f.a.id), .project(child.id), .tab(projectID: f.b.id, tabID: bTab)], store: f.store)
        #expect(f.state.pendingDialog == nil)
        #expect(f.store.row(f.a.id) == nil)
        #expect(f.store.row(child.id) == nil)
        #expect(!f.tabs(of: f.b).contains(bTab))
    }

    @Test
    func tabs_with_no_running_process_go_at_once() throws {
        let f = try Fixture()
        let first = try #require(f.tabs(of: f.a).first)
        let second = try f.newTab(in: f.a)
        f.state.requestRemove([.tab(projectID: f.a.id, tabID: first), .tab(projectID: f.a.id, tabID: second)], store: f.store)
        #expect(f.state.pendingDialog == nil)
        #expect(f.tabs(of: f.a).isEmpty)
    }

    @Test
    func a_running_process_asks_first() throws {
        let f = try Fixture()
        f.state.paneNeedsConfirmClose = { _ in true }
        let first = try #require(f.tabs(of: f.a).first)
        let second = try f.newTab(in: f.a)

        f.state.requestRemove([.tab(projectID: f.a.id, tabID: first)], store: f.store)
        #expect(f.state.pendingDialog?.kind == .closeTab(tabID: first, projectID: f.a.id), "one tab: the dialog of Close Tab")
        f.state.dismissPendingDialog()

        f.state.requestRemove([.tab(projectID: f.a.id, tabID: first), .tab(projectID: f.a.id, tabID: second)], store: f.store)
        #expect(f.state.pendingDialog?.kind == .removeSelection)
        #expect(f.state.pendingDialog?.title == "Close 2 Tabs?", "tabs close, as the action says")
        #expect(f.state.pendingDialog?.confirmTitle == "Close")
        #expect(f.state.pendingDialog?.message == "A process is still running in one of the tabs. Closing them ends every process in them.")
        #expect(f.tabs(of: f.a).count == 2, "nothing goes before the answer")
        f.state.confirmPendingDialog()
        #expect(f.tabs(of: f.a).isEmpty)
    }

    @Test
    func a_busy_project_in_a_set_says_that_a_process_runs() throws {
        let f = try Fixture()
        f.state.paneNeedsConfirmClose = { _ in true }
        f.state.requestRemove([.project(f.a.id), .project(f.b.id)], store: f.store)
        #expect(f.state.pendingDialog?.kind == .removeSelection)
        #expect(f.state.pendingDialog?.title == "Remove 2 Projects?")
        #expect(f.state.pendingDialog?.confirmTitle == "Remove")
        #expect(f.state.pendingDialog?.message.hasSuffix("A process is still running.") == true)
    }

    @Test
    func a_pinned_tab_in_a_set_keeps_its_record_and_is_not_counted() throws {
        let f = try Fixture()
        f.state.paneNeedsConfirmClose = { _ in true }
        let pinned = try f.newTab(in: f.b)
        f.state.pinTab(pinned, fromProject: f.b.id)
        let pinnedProject = try #require(f.state.pinnedProjectID)
        f.state.requestRemove([.project(f.a.id), .tab(projectID: pinnedProject, tabID: pinned)], store: f.store)

        #expect(
            f.state.pendingDialog?.message == "The selected items contain 1 tab. A process is still running.",
            "the tab of a; the pinned tab does not go"
        )
        f.state.confirmPendingDialog()
        #expect(f.store.row(f.a.id) == nil)
        #expect(f.state.pinnedRecords.map(\.id) == [pinned], "the row stays")
        #expect(f.state.pinnedTabs.isEmpty, "its processes end")
    }

    @Test
    func a_busy_set_of_tabs_with_a_pinned_tab_says_close() throws {
        let f = try Fixture()
        f.state.paneNeedsConfirmClose = { _ in true }
        let pinned = try f.newTab(in: f.b)
        f.state.pinTab(pinned, fromProject: f.b.id)
        let pinnedProject = try #require(f.state.pinnedProjectID)
        let aTab = try #require(f.tabs(of: f.a).first)
        f.state.requestRemove([.tab(projectID: f.a.id, tabID: aTab), .tab(projectID: pinnedProject, tabID: pinned)], store: f.store)
        #expect(f.state.pendingDialog?.title == "Close 2 Tabs?")
        #expect(f.state.pendingDialog?.confirmTitle == "Close")
    }

    @Test
    func rename_is_off_for_a_set_of_more_rows() throws {
        let f = try Fixture()
        let second = try f.newTab(in: f.a)
        let first = try #require(f.tabs(of: f.a).first)
        #expect(AppCommand.renameTab.action(in: f.ctx) != nil)
        #expect(AppCommand.renameProject.action(in: f.ctx) != nil)
        f.select([.tab(projectID: f.a.id, tabID: first), .tab(projectID: f.a.id, tabID: second)])
        #expect(AppCommand.renameTab.action(in: f.ctx) == nil)
        #expect(AppCommand.renameProject.action(in: f.ctx) == nil)
        #expect(AppCommand.renameProject.inputScope(in: f.ctx) == nil, "no keybind opens it either")
    }

    @Test
    func the_palette_rows_follow_the_set() throws {
        let f = try Fixture()
        let second = try f.newTab(in: f.a)
        let first = try #require(f.tabs(of: f.a).first)
        f.publishRows()
        f.select([.tab(projectID: f.a.id, tabID: first), .tab(projectID: f.a.id, tabID: second)])
        f.state.isCommandPaletteVisible = true
        let titles = try #require(CommandSource().emptyItems(context: PaletteContext(appState: f.state, projectStore: f.store)))
            .map(\.title)
        #expect(titles.contains("Close 2 Tabs"))
        #expect(!titles.contains(AppCommand.renameTab.title))
        #expect(!titles.contains(AppCommand.renameProject.title))
        #expect(!titles.contains("Remove Project"), "a set of tabs has no Remove Project")
    }

    @Test
    func a_busy_mixed_set_says_remove() throws {
        let f = try Fixture()
        f.state.paneNeedsConfirmClose = { _ in true }
        let empty = try #require(f.store.create(name: "empty", path: "/tmp/empty"))
        for tab in f.tabs(of: empty) {
            f.state.closeTab(tab, projectID: empty.id)
        }
        let bTab = try #require(f.tabs(of: f.b).first)
        f.state.requestRemove([.project(empty.id), .tab(projectID: f.b.id, tabID: bTab)], store: f.store)
        #expect(f.state.pendingDialog?.title == "Remove 2 Items?")
        #expect(f.state.pendingDialog?.confirmTitle == "Remove")
        #expect(f.state.pendingDialog?.message.hasPrefix("A process is still running in one of the selected items.") == true)
    }

    @Test
    func removed_rows_leave_the_selection() throws {
        let f = try Fixture()
        let first = try #require(f.tabs(of: f.a).first)
        let second = try f.newTab(in: f.a)
        let items: [SidebarItem] = [.tab(projectID: f.a.id, tabID: first), .tab(projectID: f.a.id, tabID: second)]
        f.window.sidebar.selection = Set(items)
        f.state.requestRemove(items, store: f.store)
        #expect(f.window.sidebar.selection.isDisjoint(with: items))
    }

    // MARK: - The actions of each kind of node (Ethan, ui-review 0673)

    @Test
    func a_tab_offers_its_own_actions_and_those_of_its_project() throws {
        let f = try Fixture()
        let tab = try #require(f.state.selectedTab(for: f.a.id, in: f.window))
        let renameTab = try #require(AppCommand.renameTab.inputScope(in: f.ctx))
        #expect(try renameTab == .input(#require(PaletteInput.renameTab(tab.id, in: f.a.id, appState: f.state))))
        #expect(AppCommand.renameTab.paletteSubtitle(in: f.ctx) == tab.sidebarTitle, "the row names the tab")
        let renameProject = try #require(AppCommand.renameProject.inputScope(in: f.ctx))
        #expect(try renameProject == .input(#require(PaletteInput.renameProject(f.a.id, appState: f.state, store: f.store))))
        #expect(AppCommand.renameProject.paletteSubtitle(in: f.ctx) == "a", "the row names the tab's project")
        #expect(AppCommand.moveProjectDown.action(in: f.ctx) != nil, "the tab's project can move down")
        #expect(AppCommand.moveToProject.action(in: f.ctx) != nil)
        #expect(AppCommand.moveProjectToProject.action(in: f.ctx) != nil, "a can go into b")
    }

    @Test
    func a_project_offers_only_the_project_actions() throws {
        let f = try Fixture()
        f.state.showProjectScreen(f.a, in: f.window)
        for command in [AppCommand.renameTab, .moveTabUp, .moveTabDown, .moveToProject] {
            #expect(command.action(in: f.ctx) == nil, "\(command) is a tab action")
        }
        let renameProject = try #require(AppCommand.renameProject.inputScope(in: f.ctx))
        #expect(try renameProject == .input(#require(PaletteInput.renameProject(f.a.id, appState: f.state, store: f.store))))
    }

    @Test
    func move_tab_up_and_down_move_the_selected_tabs_of_one_project_together() throws {
        let f = try Fixture()
        let t1 = try #require(f.tabs(of: f.a).first)
        let t2 = try f.newTab(in: f.a)
        let t3 = try f.newTab(in: f.a)
        f.select([.tab(projectID: f.a.id, tabID: t2), .tab(projectID: f.a.id, tabID: t3)])
        #expect(AppCommand.moveTabDown.action(in: f.ctx) == nil, "the last tab is at the end")
        #expect(AppCommand.moveProjectUp.action(in: f.ctx) == nil, "a set of tabs offers no project action")
        #expect(AppCommand.moveTabUp.title(in: f.ctx) == "Move 2 Tabs Up", "the title says the set")
        let up = try #require(AppCommand.moveTabUp.action(in: f.ctx))
        up()
        #expect(f.tabs(of: f.a) == [t2, t3, t1], "the two tabs keep their order")
        #expect(AppCommand.moveTabDown.title(in: f.ctx) == "Move 2 Tabs Down")
        #expect(AppCommand.moveTabUp.action(in: f.ctx) == nil)
        let down = try #require(AppCommand.moveTabDown.action(in: f.ctx))
        down()
        #expect(f.tabs(of: f.a) == [t1, t2, t3])
    }

    @Test
    func move_project_up_and_down_move_a_project_among_its_siblings() throws {
        let f = try Fixture()
        f.state.showProjectScreen(f.b, in: f.window)
        #expect(AppCommand.moveProjectUp.paletteSubtitle(in: f.ctx) == "b")
        #expect(AppCommand.moveProjectDown.action(in: f.ctx) == nil)
        let up = try #require(AppCommand.moveProjectUp.action(in: f.ctx))
        up()
        #expect(f.store.children(of: nil).map(\.id) == [f.b.id, f.a.id])
    }

    @Test
    func the_moves_of_a_set_of_projects_say_the_set() throws {
        let f = try Fixture()
        let c = try #require(f.store.create(name: "c", path: "/tmp/c"))
        f.select([.project(f.a.id), .project(f.b.id)])
        f.window.sidebar.orderedItems.append(.project(c.id))
        #expect(AppCommand.moveProjectUp.action(in: f.ctx) == nil, "a is first")
        #expect(AppCommand.moveProjectDown.title(in: f.ctx) == "Move 2 Projects Down")
        #expect(AppCommand.moveProjectUp.title(in: f.ctx) == "Move 2 Projects Up")
        f.select([.project(f.b.id)])
        f.state.showProjectScreen(f.b, in: f.window)
        #expect(AppCommand.moveProjectDown.title(in: f.ctx) == "Move Project Down", "one project keeps the title")
    }

    @Test
    func move_project_up_from_a_shown_tab_moves_its_project() throws {
        let f = try Fixture()
        let bTab = try #require(f.tabs(of: f.b).first)
        f.state.selectProject(f.b, in: f.window)
        #expect(f.state.commandTarget(store: f.store) == [.tab(projectID: f.b.id, tabID: bTab)])
        let up = try #require(AppCommand.moveProjectUp.action(in: f.ctx))
        up()
        #expect(f.store.children(of: nil).map(\.id) == [f.b.id, f.a.id])
        #expect(f.tabs(of: f.b) == [bTab], "the tab stays in its project")
    }

    @Test
    func a_mixed_selection_keeps_only_move_tab_to_project() throws {
        let f = try Fixture()
        let c = try #require(f.store.create(name: "c", path: "/tmp/c"))
        let aTab = try #require(f.tabs(of: f.a).first)
        f.select([.project(f.b.id), .tab(projectID: f.a.id, tabID: aTab)])
        let oneKind: [AppCommand] = [
            .renameTab, .renameProject, .moveTabUp, .moveTabDown, .moveProjectUp, .moveProjectDown,
            .moveProjectToProject, .pinTab, .separateAllPanes, .moveOutOfProject, .newProjectInside,
        ]
        for command in oneKind {
            #expect(command.action(in: f.ctx) == nil, "\(command) acts on one node or on nodes of one kind")
        }
        #expect(AppCommand.moveToProject.title(in: f.ctx) == "Move 2 Items to Project")
        let scope = try #require(AppCommand.moveToProject.paletteScope(in: f.ctx))
        #expect(scope == .moveToProject([.tab(projectID: f.a.id, tabID: aTab), .project(f.b.id)]))
        #expect(scope.pill.title == "Move 2 Items to Project", "the pill is the title of the row that opened the screen")
        #expect(SidebarTree.moveDestinations(for: f.state.commandTarget(store: f.store), in: f.store).map(\.id) == [c.id])
    }

    /// The palette records its target when it opens, and its close leaves
    /// the sidebar's set as it was. The key that comes to the pane after
    /// the close is `GhosttyTerminalNSViewTests`'s case.
    @Test
    func the_palette_keeps_the_sidebar_selection() throws {
        let f = try Fixture()
        let bTab = try #require(f.tabs(of: f.b).first)
        let aTab = try #require(f.tabs(of: f.a).first)
        let set: Set<SidebarItem> = [.tab(projectID: f.a.id, tabID: aTab), .tab(projectID: f.b.id, tabID: bTab)]
        f.select(set)
        f.state.isCommandPaletteVisible = true
        #expect(f.window.paletteTarget?.count == 2)
        f.state.isCommandPaletteVisible = false
        #expect(f.window.sidebar.selection == set)
        #expect(f.state.commandTarget(store: f.store).count == 2, "the next palette acts on the set again")
    }

    /// A set of rows is the target, so the palette offers the actions of
    /// the set and none of the shown pane: Return on "close" closes the
    /// set, not one pane. One row keeps the pane actions.
    @Test
    func the_palette_on_a_set_offers_no_pane_actions() throws {
        let f = try Fixture()
        let t1 = try #require(f.tabs(of: f.a).first)
        let t2 = try f.newTab(in: f.a)
        let palette = PaletteContext(appState: f.state, projectStore: f.store)
        let one = CommandSource().items(query: "close", context: palette).map(\.title)
        #expect(one.contains(AppCommand.closePane.title), "one row keeps Close Pane")

        f.select([.tab(projectID: f.a.id, tabID: t1), .tab(projectID: f.a.id, tabID: t2)])
        // The palette is up: its rows read the target that it recorded.
        f.state.isCommandPaletteVisible = true
        let set = CommandSource().items(query: "close", context: palette).rankedByScore().map(\.title)
        #expect(!set.contains(AppCommand.closePane.title))
        #expect(set.first == "Close 2 Tabs", "Return on close acts on the set")
        let all = try #require(CommandSource().emptyItems(context: palette)).map(\.title)
        for command in AppCommand.allCases where command.actsOnShownTab {
            #expect(!all.contains(command.title), "\(command) acts on the shown pane, not on the set")
        }
        #expect(all.contains(AppCommand.newTab.title), "an action that is not on the shown pane stays")
        #expect(all.contains("Move 2 Tabs to Project"))
        #expect(AppCommand.closePane.action(in: f.ctx) != nil, "the key and the menu item still close the shown pane")
    }

    // MARK: - Move to Project for a set

    @Test
    func a_node_inside_a_moving_project_moves_with_it() throws {
        let f = try Fixture()
        let inner = try #require(f.store.create(name: "inner", path: "/tmp/inner"))
        #expect(f.store.move(inner.id, into: f.a.id))
        let aTab = try #require(f.tabs(of: f.a).first)
        let items: [SidebarItem] = [.project(f.a.id), .tab(projectID: f.a.id, tabID: aTab), .project(inner.id), .project(f.b.id)]
        #expect(SidebarTree.movingNodes(items, in: f.store) == [.project(f.a.id), .project(f.b.id)])
        _ = try #require(f.store.create(name: "c", path: "/tmp/c"))
        f.select(Set(items))
        // The sidebar shows `a`, its tab and `b`, not `inner` (the fixture's
        // rows). The title counts those selected rows, as Remove does
        // (ui-review 0697), not the two projects that move.
        #expect(AppCommand.moveToProject.title(in: f.ctx) == "Move 3 Items to Project")
        let scope = try #require(AppCommand.moveToProject.paletteScope(in: f.ctx))
        #expect(
            scope == .moveToProject([.project(f.a.id), .tab(projectID: f.a.id, tabID: aTab), .project(f.b.id)]),
            "the screen keeps the selected rows"
        )
        #expect(scope.pill.title == "Move 3 Items to Project")
    }

    /// The palette names a set of one kind as the sidebar's menu does.
    @Test
    func a_set_of_one_kind_says_its_kind_in_the_title_and_the_pill() throws {
        let f = try Fixture()
        _ = try #require(f.store.create(name: "c", path: "/tmp/c"))
        let aTab = try #require(f.tabs(of: f.a).first)
        let bTab = try #require(f.tabs(of: f.b).first)
        f.select([.tab(projectID: f.a.id, tabID: aTab), .tab(projectID: f.b.id, tabID: bTab)])
        #expect(AppCommand.moveToProject.title(in: f.ctx) == "Move 2 Tabs to Project")
        #expect(try #require(AppCommand.moveToProject.paletteScope(in: f.ctx)).pill.title == "Move 2 Tabs to Project")
        f.select([.project(f.a.id), .project(f.b.id)])
        #expect(AppCommand.moveProjectToProject.title(in: f.ctx) == "Move 2 Projects into Project")
        #expect(try #require(AppCommand.moveProjectToProject.paletteScope(in: f.ctx)).pill.title == "Move 2 Projects into Project")
    }

    @Test
    func the_destinations_of_a_set_are_good_for_every_node() throws {
        let f = try Fixture()
        let c = try #require(f.store.create(name: "c", path: "/tmp/c"))
        let inner = try #require(f.store.create(name: "inner", path: "/tmp/inner"))
        #expect(f.store.move(inner.id, into: f.a.id))
        let bTab = try #require(f.tabs(of: f.b).first)
        // `a` cannot go into itself or into `inner`; the tab of `b` cannot go
        // into `b`.
        let items: [SidebarItem] = [.project(f.a.id), .tab(projectID: f.b.id, tabID: bTab)]
        #expect(SidebarTree.moveDestinations(for: items, in: f.store).map(\.id) == [c.id])
        #expect(SidebarTree.moveDestinations(for: [], in: f.store).isEmpty)
    }

    @Test
    func a_set_moves_to_the_end_of_the_destination_and_opens_it() throws {
        let f = try Fixture()
        let c = try #require(f.store.create(name: "c", path: "/tmp/c"))
        let child = try #require(f.store.create(name: "child", path: "/tmp/child"))
        #expect(f.store.move(child.id, into: c.id))
        let cTab = try #require(f.tabs(of: c).first)
        let bTab = try #require(f.tabs(of: f.b).first)
        f.select([.project(f.a.id), .tab(projectID: f.b.id, tabID: bTab)])
        let items = f.state.commandTarget(store: f.store)

        #expect(f.state.moveNodes(items, to: c.id, store: f.store, in: f.window))
        #expect(f.store.children(of: c.id).map(\.id) == [child.id, f.a.id], "a project goes after the projects of c")
        #expect(f.tabs(of: c) == [cTab, bTab], "a tab goes after the tabs of c")
        #expect(f.window.expandedRows.contains(c.id))
    }

    /// A project with no folder holds no first tab (`AppState.projectAdded`),
    /// so a tab that moves into it is its only tab.
    @Test
    func a_tab_that_moves_into_a_project_with_no_folder_is_its_only_tab() throws {
        let f = try Fixture()
        let group = try #require(f.store.create(name: "group", path: ""))
        #expect(f.tabs(of: group).isEmpty)
        let bTab = try #require(f.tabs(of: f.b).first)
        let items: [SidebarItem] = [.tab(projectID: f.b.id, tabID: bTab)]
        #expect(SidebarTree.moveDestinations(for: items, in: f.store).contains { $0.id == group.id })

        #expect(f.state.moveNodes(items, to: group.id, store: f.store, in: f.window))
        #expect(f.window.activeProjectID == group.id)
        #expect(f.tabs(of: group) == [bTab], "the move adds no tab")
        f.state.selectProject(group, in: f.window)
        #expect(f.tabs(of: group) == [bTab], "a window that selects the project adds no tab")
    }

    @Test
    func a_set_with_no_destination_hides_the_move() throws {
        let f = try Fixture()
        f.select([.project(f.a.id), .project(f.b.id)])
        #expect(AppCommand.moveProjectToProject.action(in: f.ctx) == nil, "each project is the only destination of the other")
        let c = try #require(f.store.create(name: "c", path: "/tmp/c"))
        f.window.sidebar.orderedItems.append(.project(c.id))
        #expect(AppCommand.moveProjectToProject.action(in: f.ctx) != nil, "c can take both")
        #expect(AppCommand.moveProjectToProject.title(in: f.ctx) == "Move 2 Projects into Project")
        #expect(AppCommand.moveToProject.action(in: f.ctx) == nil, "a set of projects has no tab action")
    }

    /// Pin Tab, Move to Scratch Tabs and Move to Project are one move
    /// (`AppState.moveNode`): the pin is a node move to the hidden Pinned
    /// project, and the move to Scratch Tabs one to that hidden project.
    @Test
    func pin_and_scratch_are_the_move_of_move_to_project() throws {
        let f = try Fixture()
        let pinnedTab = try f.newTab(in: f.b)
        let scratchTab = try f.newTab(in: f.b)

        // The move itself pins: a node move to the Pinned project keeps a
        // record, as Pin Tab does.
        let pinned = try #require(f.state.ensurePinnedProject())
        #expect(f.state.moveNode(.tab(projectID: f.b.id, tabID: pinnedTab), to: pinned, store: f.store, in: f.window))
        #expect(f.state.pinnedRecord(pinnedTab) != nil)
        #expect(f.state.model.tabs(of: pinned).last?.id == pinnedTab)

        // Pin Tab calls the same move.
        let viaCommand = try f.newTab(in: f.b)
        f.state.pin(viaCommand, fromProject: f.b.id, store: f.store, in: f.window)
        #expect(f.state.model.tabs(of: pinned).map(\.id).suffix(2) == [pinnedTab, viaCommand])
        #expect(f.state.pinnedRecord(viaCommand) != nil)

        f.state.moveToScratchTabs(scratchTab, from: f.b.id, store: f.store, in: f.window)
        let scratch = try #require(f.state.scratchProjectID)
        #expect(f.state.model.tabs(of: scratch).last?.id == scratchTab)
        #expect(!f.state.model.tabs(of: f.b.id).contains { $0.id == scratchTab })
    }
}
