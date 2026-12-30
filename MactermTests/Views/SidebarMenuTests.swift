import Foundation
@testable import Macterm
import Testing

/// The rows of the sidebar's context menus (design 013 §2.6): the menu of a
/// tab and of a project have groups with dividers (issue 1253), each with
/// the rows of its own kind only (ui-review 0697), and a set has only the
/// move to a project and Remove. `SidebarMenu.rows(for:appState:store:)`.
@MainActor
struct SidebarMenuTests {
    /// Two top-level projects, `a` and `b`, each with its first tab, and a
    /// key window on `a`.
    @MainActor
    private final class Fixture {
        let state: AppState
        let store: ProjectStore
        let a: Project
        let b: Project
        let window: WindowState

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

        func tab(_ index: Int = 0, of project: UUID) throws -> SidebarItem {
            let tabs = state.model.tabs(of: project)
            try #require(tabs.indices.contains(index))
            return .tab(projectID: project, tabID: tabs[index].id)
        }

        @discardableResult
        func newTab(in project: Project) throws -> UUID {
            try #require(state.createTab(projectID: project.id, projects: store.projects))
        }

        func rows(_ items: [SidebarItem]) -> [SidebarMenuRow] {
            SidebarMenu.rows(for: items, appState: state, store: store)
        }

        /// The menu as a list of words: a divider is "-", a disabled row
        /// ends with " (off)", and the rows that the view draws with its own
        /// words have a name in angle brackets.
        func labels(_ items: [SidebarItem]) -> [String] {
            rows(items).map { row in
                let words = switch row.kind {
                case .divider: "-"
                case .color: "<color>"
                default: row.title
                }
                return row.isEnabled ? words : words + " (off)"
            }
        }
    }

    /// A row shows the key of its action only when the key acts on the
    /// rows that the menu acts on (the command target).
    @Test
    func a_row_shows_its_key_only_on_the_command_target() {
        let shown = SidebarItem.tab(projectID: UUID(), tabID: UUID())
        let other = SidebarItem.tab(projectID: UUID(), tabID: UUID())
        let project = SidebarItem.project(UUID())
        func key(_ kind: SidebarMenuRow.Kind, _ items: [SidebarItem]) -> HotkeyAction? {
            SidebarMenu.hotkey(
                for: SidebarMenuRow(kind: kind, title: "", items: items),
                tabTarget: [shown],
                projectTarget: [project]
            )
        }
        #expect(key(.command(.renameTab), [shown]) == .renameTab)
        #expect(key(.remove, [shown]) == .closeTab)
        #expect(key(.command(.renameTab), [other]) == nil)
        #expect(key(.remove, [other]) == nil)
        #expect(key(.command(.renameProject), [project]) == .renameProject)
        #expect(key(.remove, [project]) == .removeProject)
        #expect(key(.remove, [.project(UUID())]) == nil)
        #expect(key(.remove, [shown, project]) == nil, "a mixed set has no command")
        #expect(key(.moveToScratchTabs, [shown]) == nil, "no command, no key")
    }

    /// A set that is the target (a selection of more rows) shows the key.
    @Test
    func a_selected_set_shows_the_key_of_its_remove() {
        let tabs = [SidebarItem.tab(projectID: UUID(), tabID: UUID()), .tab(projectID: UUID(), tabID: UUID())]
        let row = SidebarMenuRow(kind: .remove, title: "", items: tabs)
        #expect(SidebarMenu.hotkey(for: row, tabTarget: tabs.reversed(), projectTarget: []) == .closeTab)
    }

    /// The menu of the tab that the window shows has its keys; the menu of
    /// a tab that it does not show has none.
    @Test
    func only_the_shown_tab_has_keys() throws {
        let f = try Fixture()
        let shown = try f.tab(of: f.a.id)
        let notShown = try f.tab(of: f.b.id)
        try #require(f.state.tabTarget(store: f.store) == [shown])
        let keys = f.rows([shown]).map(\.hotkey)
        #expect(keys.contains(.renameTab))
        #expect(keys.contains(.closeTab))
        #expect(f.rows([notShown]).allSatisfy { $0.hotkey == nil })
    }

    /// Ethan, ui-review 0697: "tab's context menu shouldn't show project
    /// actions".
    @Test
    func a_tab_has_only_its_own_rows_then_close() throws {
        let f = try Fixture()
        let tab = try f.tab(of: f.a.id)
        #expect(f.labels([tab]) == [
            "Rename Tab",
            "Pin Tab",
            "-",
            "Move Tab Up (off)",
            "Move Tab Down (off)",
            "Move Tab to Project",
            "Move to Scratch Tabs",
            "-",
            "Close Tab",
        ])
        #expect(f.rows([tab]).allSatisfy { $0.items == [tab] || $0.kind == .divider }, "every row acts on the tab")
    }

    @Test
    func a_tab_of_a_split_offers_separate_and_moves_among_its_siblings() throws {
        let f = try Fixture()
        try f.newTab(in: f.a)
        let first = try f.tab(0, of: f.a.id)
        let tabs = f.state.model.tabs(of: f.a.id)
        let pane = try #require(tabs[0].splitRoot.allPanes().first)
        _ = try #require(f.state.splitPane(pane.id, direction: .horizontal, projectID: f.a.id, projectDirectory: "/tmp"))
        #expect(f.labels([first]) == [
            "Rename Tab",
            "Pin Tab",
            "-",
            "Move Tab Up (off)",
            "Move Tab Down",
            "Move Tab to Project",
            "Move to Scratch Tabs",
            "-",
            "Separate All Panes",
            "-",
            "Close Tab",
        ])
    }

    @Test
    func a_project_has_only_project_rows_in_groups() throws {
        let f = try Fixture()
        let child = try #require(f.store.create(name: "child", path: "/tmp/child", parent: f.b.id))
        #expect(f.labels([.project(f.b.id)]) == [
            "New Tab",
            "New Project Inside",
            "-",
            "Rename Project",
            "<color>",
            "-",
            "Move Project Up",
            "Move Project Down (off)",
            "Move into Project",
            "-",
            "Apply Layout (off)",
            "Save Layout",
            "-",
            "Remove Project",
        ])
        #expect(f.labels([.project(child.id)]) == [
            "New Tab",
            "New Project Inside",
            "-",
            "Rename Project",
            "<color>",
            "-",
            "Move Project Up (off)",
            "Move Project Down (off)",
            "Move into Project",
            "Move Out of Project",
            "-",
            "Apply Layout (off)",
            "Save Layout",
            "-",
            "Remove Project",
        ])
    }

    /// The layout rows act on the clicked project, not on the shown one, and
    /// Apply Layout needs a file that declares tabs. An invalid file keeps it
    /// on, so that the apply shows the error.
    @Test
    func apply_layout_follows_the_file_of_the_clicked_project() throws {
        let f = try Fixture()
        let folder = f.state.projectFiles.directoryURL
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let item = [SidebarItem.project(f.b.id)]
        func apply(_ yaml: String) throws -> SidebarMenuRow {
            try yaml.write(to: folder.appending(path: "b.yaml"), atomically: true, encoding: .utf8)
            return try #require(f.rows(item).first { $0.kind == .command(.applyLayout) })
        }
        #expect(try !apply("path: /tmp/b\n").isEnabled)
        #expect(try apply("path: /tmp/b\ntabs: 12\n").isEnabled)
        let row = try apply("path: /tmp/b\ntabs:\n  - name: dev\n")
        #expect(row.isEnabled)
        #expect(row.items == item)
        #expect(row.hotkey == nil, "the key acts on the shown project")
        #expect(f.rows([.project(f.a.id)]).first { $0.kind == .command(.applyLayout) }?.isEnabled == false)
    }

    @Test
    func a_project_with_no_folder_selects_one_and_has_no_layout() throws {
        let f = try Fixture()
        let empty = try #require(f.store.add(Project(name: "empty", path: "")))
        #expect(f.labels([.project(empty.id)]) == [
            "New Tab",
            "New Project Inside",
            "-",
            "Rename Project",
            "<color>",
            "Select Folder…",
            "-",
            "Move Project Up",
            "Move Project Down (off)",
            "Move into Project",
            "-",
            "Apply Layout (off)",
            "Save Layout (off)",
            "-",
            "Remove Project",
        ])
    }

    /// Only a host name where the user declined the server has the install.
    @Test
    func a_declined_host_offers_the_server_install() throws {
        let f = try Fixture()
        let remote = try #require(f.store.create(name: "api", path: "me@box:~/api"))
        func kinds(_ declined: Set<String>) -> [SidebarMenuRow.Kind] {
            SidebarMenu.rows(for: [.project(remote.id)], appState: f.state, store: f.store, declinedHosts: declined).map(\.kind)
        }
        let install = SidebarMenuRow.Kind.installServer(destination: "me@box")
        #expect(kinds(["me@box"]).suffix(4) == [.divider, install, .divider, .remove])
        #expect(!kinds(["box"]).contains(install), "another name of the host")
        #expect(!kinds([]).contains(install))
    }

    @Test
    func a_set_of_tabs_moves_to_a_project_and_closes() throws {
        let f = try Fixture()
        try f.newTab(in: f.a)
        let items = try [f.tab(0, of: f.a.id), f.tab(1, of: f.a.id)]
        #expect(f.labels(items) == ["Move 2 Tabs to Project", "-", "Close 2 Tabs"])
        let move = try #require(f.rows(items).first)
        #expect(move.kind == .move(.moveToProject, destinations: [f.b.id]))
        #expect(move.items == items)
    }

    @Test
    func a_set_of_projects_with_no_destination_disables_the_move() throws {
        let f = try Fixture()
        let items: [SidebarItem] = [.project(f.a.id), .project(f.b.id)]
        #expect(f.labels(items) == ["Move 2 Projects into Project (off)", "-", "Remove 2 Projects"])
    }

    /// Ethan, ui-review 0697: "Move Tab to Project should say how many
    /// items". A project and its own tab are two selected rows, although the
    /// tab moves with the project.
    @Test
    func a_project_and_its_own_tab_say_two_items() throws {
        let f = try Fixture()
        let items = try [SidebarItem.project(f.a.id), f.tab(of: f.a.id)]
        #expect(f.labels(items) == ["Move 2 Items to Project", "-", "Remove 2 Items"])
        #expect(f.rows(items).first?.kind == .move(.moveToProject, destinations: [f.b.id]))
    }

    @Test
    func a_mixed_set_has_only_move_and_remove() throws {
        let f = try Fixture()
        let c = try #require(f.store.create(name: "c", path: "/tmp/c"))
        let items = try [SidebarItem.project(f.a.id), f.tab(of: f.b.id)]
        #expect(f.labels(items) == ["Move 2 Items to Project", "-", "Remove 2 Items"])
        #expect(f.rows(items).first?.kind == .move(.moveToProject, destinations: [c.id]))
    }

    @Test
    func a_pinned_tab_unpins_and_has_no_project_rows() throws {
        let f = try Fixture()
        let tabID = try f.newTab(in: f.a)
        f.state.pin(tabID, fromProject: f.a.id, store: f.store, in: f.window)
        let pinned = try #require(f.state.pinnedProjectID)
        #expect(f.labels([.tab(projectID: pinned, tabID: tabID)]) == [
            "Rename Tab",
            "Unpin Tab",
            "-",
            "Move Tab Up (off)",
            "Move Tab Down (off)",
            "Move Tab to Project",
            "-",
            "Close Tab",
        ])
    }

    @Test
    func a_scratch_tab_has_no_scratch_row_and_no_project_rows() throws {
        let f = try Fixture()
        let tabID = try f.newTab(in: f.a)
        f.state.moveToScratchTabs(tabID, from: f.a.id, store: f.store, in: f.window)
        let scratch = try #require(f.state.scratchProjectID)
        #expect(f.labels([.tab(projectID: scratch, tabID: tabID)]) == [
            "Rename Tab",
            "Pin Tab",
            "-",
            "Move Tab Up (off)",
            "Move Tab Down (off)",
            "Move Tab to Project",
            "-",
            "Close Tab",
        ])
    }

    @Test
    func a_tab_of_a_nested_project_has_no_project_rows() throws {
        let f = try Fixture()
        let child = try #require(f.store.create(name: "child", path: "/tmp/child", parent: f.b.id))
        let tab = try f.newTab(in: child)
        #expect(f.labels([.tab(projectID: child.id, tabID: tab)]) == [
            "Rename Tab",
            "Pin Tab",
            "-",
            "Move Tab Up",
            "Move Tab Down (off)",
            "Move Tab to Project",
            "Move to Scratch Tabs",
            "-",
            "Close Tab",
        ])
    }

    /// A project with a project inside it: two selected rows, although only
    /// the outer project moves.
    @Test
    func a_project_and_its_child_say_two_projects() throws {
        let f = try Fixture()
        let child = try #require(f.store.create(name: "child", path: "/tmp/child", parent: f.b.id))
        let items: [SidebarItem] = [.project(f.b.id), .project(child.id)]
        #expect(f.labels(items) == ["Move 2 Projects into Project", "-", "Remove 2 Projects"])
        #expect(f.rows(items).first?.kind == .move(.moveProjectToProject, destinations: [f.a.id]))
    }

    @Test
    func an_unloaded_pinned_row_moves_and_unpins_only() throws {
        let f = try Fixture()
        let tabID = try f.newTab(in: f.a)
        f.state.pin(tabID, fromProject: f.a.id, store: f.store, in: f.window)
        let pinned = try #require(f.state.pinnedProjectID)
        let row = SidebarItem.tab(projectID: pinned, tabID: tabID)
        f.state.requestRemove([row], store: f.store)
        try #require(!f.state.isPinnedTabLoaded(tabID))
        #expect(f.labels([row]) == ["Unpin Tab", "-", "Move Tab Up (off)", "Move Tab Down (off)"])
        let aTab = try f.tab(of: f.a.id)
        #expect(f.labels([row, aTab]) == ["Close 2 Tabs"], "a set with a dead row has no move")
    }

    @Test
    func no_rows_for_no_items() throws {
        let f = try Fixture()
        #expect(f.rows([]).isEmpty)
    }
}
