import Foundation
@testable import Macterm
import Testing

/// The palette's tab rows (Ethan, feedback 2026-12-05): found by name, with
/// the project as the subtitle.
@MainActor
struct TabSourceTests {
    @MainActor
    private struct Fixture {
        let state: AppState
        let store: ProjectStore
        var context: PaletteContext { PaletteContext(appState: state, projectStore: store) }

        func items(_ query: String) -> [PaletteItem] {
            TabSource().items(query: query, context: context)
        }
    }

    private func makeFixture() -> Fixture {
        let state = TestModel.appState()
        state.sessionClient = .noop
        state.incubatePane = { _ in }
        return Fixture(state: state, store: TestModel.projectStore(state))
    }

    /// The first tab of `project`, with `program` in front of its pane.
    @discardableResult
    private func firstTab(_ state: AppState, of project: Project, program: String? = nil) throws -> TerminalTab {
        let tab = try #require(state.model.tabs(of: project.id).first)
        if let program {
            try #require(tab.splitRoot.allPanes().first).applyForeground(SessionForeground(comm: program, command: program))
        }
        return tab
    }

    @discardableResult
    private func addTab(_ state: AppState, in project: Project, program: String? = nil) throws -> TerminalTab {
        let id = try #require(state.createTab(projectID: project.id, projectPath: project.path))
        let tab = try #require(state.model.tab(id))
        if let program {
            try #require(tab.splitRoot.allPanes().first).applyForeground(SessionForeground(comm: program, command: program))
        }
        return tab
    }

    // MARK: - Matching

    @Test
    func a_tab_is_found_by_the_name_it_shows_with_its_project_as_subtitle() throws {
        let fx = makeFixture()
        let api = TestModel.project(fx.state, name: "api", path: "/tmp/api")
        let tab = try firstTab(fx.state, of: api, program: "btop")

        let item = try #require(fx.items("btop").first)
        #expect(item.id == "tab:\(tab.id.uuidString)")
        #expect(item.title == "btop")
        #expect(item.subtitle == "api")
        #expect(item.subtitlePath == ["api"])
        #expect(item.highlights == [0, 1, 2, 3])
    }

    @Test
    func a_renamed_tab_is_found_by_its_name_and_by_the_program_title() throws {
        let fx = makeFixture()
        let api = TestModel.project(fx.state, name: "api", path: "/tmp/api")
        let tab = try firstTab(fx.state, of: api, program: "hx")
        fx.state.setTabTitle(tab, title: "editor")

        #expect(fx.items("editor").map(\.title) == ["editor"])
        // The row shows the custom name; the program's title still finds it.
        #expect(fx.items("hx").map(\.title) == ["editor"])
    }

    @Test
    func a_tab_shows_the_path_of_its_project_but_is_never_found_by_it() throws {
        // Ethan, decision 2026-12-06: "tabs should not be searchable by
        // project name. only by tab name".
        let fx = makeFixture()
        let homelab = TestModel.project(fx.state, name: "homelab", path: "/tmp/homelab")
        let node = TestModel.project(fx.state, name: "node-1", path: "/tmp/node-1")
        #expect(fx.store.move(node.id, into: homelab.id))
        let tab = try firstTab(fx.state, of: node, program: "hx")

        let item = try #require(fx.items("hx").first)
        #expect(item.id == "tab:\(tab.id.uuidString)")
        #expect(item.subtitle == "homelab \u{203A} node-1")
        #expect(item.subtitlePath == ["homelab", "node-1"])
        for query in [
            "homelab", "node-1", "node-1 hx", "homelab hx",
            "homelab>node-1", "homelab > node-1", "homelab\u{3009}node-1", "homelab>node-1 hx", "homelab \u{203A} node-1",
        ] {
            #expect(fx.items(query).isEmpty, "\(query)")
        }
    }

    @Test
    func a_query_that_names_a_project_lists_the_project_and_no_tab_of_it() throws {
        let fx = makeFixture()
        let homelab = TestModel.project(fx.state, name: "homelab", path: "/tmp/homelab")
        let node = TestModel.project(fx.state, name: "node-1", path: "/tmp/node-1")
        #expect(fx.store.move(node.id, into: homelab.id))
        try firstTab(fx.state, of: homelab, program: "hx")
        try firstTab(fx.state, of: node, program: "btop")
        let engine = PaletteEngine(sources: [ProjectSource(), TabSource(), CommandSource()], context: fx.context, pathSource: nil)

        for query in ["homelab", "homelab>node-1", "node-1"] {
            let rows = engine.search(query).flatMap(\.items)
            #expect(!rows.isEmpty, "\(query)")
            #expect(!rows.contains { $0.id.hasPrefix("tab:") }, "\(query)")
        }
    }

    @Test
    func a_query_that_matches_nothing_lists_no_tab() throws {
        let fx = makeFixture()
        let api = TestModel.project(fx.state, name: "api", path: "/tmp/api")
        try firstTab(fx.state, of: api, program: "hx")
        #expect(fx.items("zzznope").isEmpty)
    }

    @Test
    func the_empty_palette_lists_no_tab() {
        let fx = makeFixture()
        TestModel.project(fx.state, name: "api", path: "/tmp/api")
        #expect(TabSource().emptyItems(context: fx.context) == nil)
    }

    // MARK: - Hidden projects

    @Test
    func a_pinned_tab_and_a_scratch_tab_are_listed_with_their_section_names() throws {
        let fx = makeFixture()
        let api = TestModel.project(fx.state, name: "api", path: "/tmp/api")
        let pinned = try addTab(fx.state, in: api, program: "pinnedprog")
        fx.state.pinTab(pinned.id, fromProject: api.id)
        let scratchID = try #require(fx.state.createScratchTab())
        let scratch = try #require(fx.state.model.tab(scratchID))
        try #require(scratch.splitRoot.allPanes().first).applyForeground(SessionForeground(comm: "scratchprog", command: "scratchprog"))

        let pinnedItem = try #require(fx.items("pinnedprog").first)
        #expect(pinnedItem.subtitle == PinnedTabs.newProject().displayName)
        #expect(pinnedItem.subtitlePath == nil)
        let scratchItem = try #require(fx.items("scratchprog").first)
        #expect(scratchItem.subtitle == ScratchTabs.newProject().displayName)
        #expect(scratchItem.subtitlePath == nil)
    }

    @Test
    func a_pinned_record_that_is_not_running_is_listed_by_the_name_of_its_row() throws {
        let fx = makeFixture()
        let record = PinnedTabRecord(
            id: UUID(),
            declaration: LayoutTab(name: "logs", layout: .pane(LayoutPane(cwd: "/tmp"))),
            originProjectID: nil
        )
        fx.state.ensurePinnedProject()
        fx.state.pinnedRecords = [record]

        let item = try #require(fx.items("logs").first)
        #expect(item.id == "tab:\(record.id.uuidString)")
        #expect(item.title == "logs")
    }

    @Test
    func the_tab_of_a_project_with_no_sidebar_is_not_listed() {
        let fx = makeFixture()
        var widget = Project(name: "widgetproj", path: "/tmp")
        widget.sidebar = MactermProtocol.ProjectSidebar.none
        widget.singleTab = true
        #expect(fx.state.writer.projectCreate(widget))
        let pane = Pane(projectPath: "/tmp", projectID: widget.id)
        pane.applyForeground(SessionForeground(comm: "hiddenprog", command: "hiddenprog"))
        #expect(fx.state.writer.tabCreate(in: widget.id, root: .pane(pane), focus: false) != nil)
        #expect(!fx.state.model.tabs(of: widget.id).isEmpty)

        #expect(fx.items("hiddenprog").isEmpty)
        #expect(fx.items("widgetproj").isEmpty)
    }

    // MARK: - Order and cap

    @Test
    func a_project_ranks_above_a_tab_of_its_name_and_a_tab_above_an_equal_command() throws {
        let fx = makeFixture()
        let api = TestModel.project(fx.state, name: "api", path: "/tmp/api")
        try firstTab(fx.state, of: api, program: "zsh")
        let engine = PaletteEngine(
            sources: [ProjectSource(), TabSource(), CommandSource()],
            context: fx.context,
            pathSource: nil
        )

        // A tab with the name of a project: same score and length, so the
        // project, which the engine lists first, is first.
        let named = try firstTab(fx.state, of: api)
        fx.state.setTabTitle(named, title: "api")
        let rows = engine.search("api").flatMap(\.items)
        let projectIndex = try #require(rows.firstIndex { $0.id == "project:\(api.id.uuidString)" })
        let tabIndex = try #require(rows.firstIndex { $0.id == "tab:\(named.id.uuidString)" })
        #expect(projectIndex < tabIndex)

        // A tab named as a command, so both match alike: the tab is first.
        let command = try #require(CommandSource().emptyItems(context: fx.context)?
            .first { $0.isEnabled && $0.category != AppCommand.Category.palettes.title })
        let tab = try firstTab(fx.state, of: api)
        fx.state.setTabTitle(tab, title: command.title)
        let tied = engine.search(command.title).flatMap(\.items)
        let tabRow = try #require(tied.firstIndex { $0.id == "tab:\(tab.id.uuidString)" })
        let commandRow = try #require(tied.firstIndex { $0.title == command.title && !$0.id.hasPrefix("tab:") })
        #expect(tabRow < commandRow)
    }

    @Test
    func a_tab_of_four_panes_shows_the_title_of_its_sidebar_row_and_is_found_by_its_panes() throws {
        let fx = makeFixture()
        let api = TestModel.project(fx.state, name: "api", path: "/tmp/api")
        let tab = try firstTab(fx.state, of: api, program: "hx")
        for program in ["btop", "lazygit", "logs"] {
            let target = try #require(tab.splitRoot.allPanes().first)
            let pane = Pane(projectPath: "/tmp/api", projectID: api.id)
            pane.applyForeground(SessionForeground(comm: program, command: program))
            #expect(fx.state.writer.paneSplit(tab: tab.id, target: target.id, new: pane, direction: .horizontal) != nil)
        }
        let live = try #require(fx.state.model.tab(tab.id))
        #expect(live.splitRoot.allPanes().count == 4)

        let item = try #require(fx.items("lazygit").first)
        #expect(item.title == live.sidebarRowTitle)
        #expect(item.title != live.autoTitle)
    }

    @Test
    func a_renamed_pinned_tab_is_found_by_the_program_title() throws {
        let fx = makeFixture()
        let api = TestModel.project(fx.state, name: "api", path: "/tmp/api")
        let tab = try addTab(fx.state, in: api, program: "pinnedprog")
        fx.state.setTabTitle(tab, title: "server")
        fx.state.pinTab(tab.id, fromProject: api.id)

        #expect(fx.items("pinnedprog").map(\.title) == ["server"])
    }

    @Test
    func one_query_lists_at_most_the_limit_of_tabs_the_best_first() throws {
        let fx = makeFixture()
        let api = TestModel.project(fx.state, name: "api", path: "/tmp/api")
        try firstTab(fx.state, of: api, program: "build")
        for index in 0 ..< TabSource.limit + 10 {
            try addTab(fx.state, in: api, program: "b-x-u-i-l-d-\(index)")
        }

        let items = fx.items("build")
        #expect(items.count == TabSource.limit)
        #expect(items.first?.title == "build", "the whole-word match is first")
    }

    @Test
    func five_hundred_tabs_filter_fast() throws {
        let fx = makeFixture()
        let projects = (0 ..< 25).map { TestModel.project(fx.state, name: "p\($0)", path: "/tmp/p\($0)", select: false) }
        for project in projects {
            for index in 0 ..< 19 {
                try addTab(fx.state, in: project, program: "prog\(index)")
            }
        }
        #expect(fx.state.model.projects.reduce(0) { $0 + fx.state.model.tabs(of: $1.id).count } >= 500)

        let clock = ContinuousClock()
        var items: [PaletteItem] = []
        let elapsed = clock.measure {
            for query in ["p", "pr", "pro", "prog", "prog1"] {
                items = fx.items(query)
            }
        }
        #expect(items.count == TabSource.limit)
        // Five keystrokes. A debug build of the test host; the palette's
        // other sources add their own time.
        #expect(elapsed < .milliseconds(500), "\(elapsed)")
    }

    // MARK: - Action

    @Test
    func return_shows_the_tab_in_the_key_window() throws {
        let fx = makeFixture()
        let api = TestModel.project(fx.state, name: "api", path: "/tmp/api")
        let target = try addTab(fx.state, in: api, program: "targetprog")
        let other = TestModel.project(fx.state, name: "other", path: "/tmp/other")
        let window = WindowState(activeProjectID: other.id)
        fx.state.registerWindow(window)
        fx.state.noteKeyWindow(window)
        fx.state.showProjectScreen(other, in: window)

        try #require(fx.items("targetprog").first).action()

        #expect(window.activeProjectID == api.id)
        #expect(!window.showsProjectScreen)
        #expect(fx.state.selectedTab(for: api.id, in: window) === target)
    }

    @Test
    func return_selects_a_tab_that_another_window_shows_in_the_key_window_too() throws {
        let fx = makeFixture()
        let api = TestModel.project(fx.state, name: "api", path: "/tmp/api")
        let target = try addTab(fx.state, in: api, program: "targetprog")
        let first = WindowState(activeProjectID: api.id)
        fx.state.registerWindow(first)
        fx.state.noteKeyWindow(first)
        fx.state.selectTab(target.id, projectID: api.id, in: first)
        let other = TestModel.project(fx.state, name: "other", path: "/tmp/other", select: false)
        let second = WindowState(activeProjectID: other.id)
        fx.state.registerWindow(second)
        fx.state.noteKeyWindow(second)

        try #require(fx.items("targetprog").first).action()

        #expect(second.activeProjectID == api.id)
        #expect(fx.state.selectedTab(for: api.id, in: second) === target)
        #expect(fx.state.selectedTab(for: api.id, in: first) === target, "the other window keeps the tab")
    }

    @Test
    func return_shows_a_scratch_tab() throws {
        let fx = makeFixture()
        let api = TestModel.project(fx.state, name: "api", path: "/tmp/api")
        let window = WindowState(activeProjectID: api.id)
        fx.state.registerWindow(window)
        fx.state.noteKeyWindow(window)
        let scratchID = try #require(fx.state.createScratchTab())
        let scratchProject = try #require(fx.state.scratchProjectID)
        try #require(fx.state.model.tab(scratchID)?.splitRoot.allPanes().first)
            .applyForeground(SessionForeground(comm: "scratchprog", command: "scratchprog"))
        fx.state.selectProject(api, in: window)

        try #require(fx.items("scratchprog").first).action()

        #expect(window.activeProjectID == scratchProject)
        #expect(fx.state.selectedTab(for: scratchProject, in: window)?.id == scratchID)
    }

    @Test
    func return_on_a_pinned_record_that_is_not_running_restores_it() throws {
        let fx = makeFixture()
        let window = WindowState(activeProjectID: nil)
        fx.state.registerWindow(window)
        fx.state.noteKeyWindow(window)
        let record = PinnedTabRecord(
            id: UUID(),
            declaration: LayoutTab(name: "logs", layout: .pane(LayoutPane(cwd: "/tmp"))),
            originProjectID: nil
        )
        let pinnedID = try #require(fx.state.ensurePinnedProject())
        fx.state.pinnedRecords = [record]

        try #require(fx.items("logs").first).action()

        #expect(fx.state.activeProjectID == pinnedID)
        #expect(fx.state.model.activeTabID(of: pinnedID) == record.id)
    }
}
