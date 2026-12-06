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
    func a_tab_is_found_by_the_path_of_names_of_its_project() throws {
        let fx = makeFixture()
        let homelab = TestModel.project(fx.state, name: "homelab", path: "/tmp/homelab")
        let node = TestModel.project(fx.state, name: "node-1", path: "/tmp/node-1")
        #expect(fx.store.move(node.id, into: homelab.id))
        let tab = try firstTab(fx.state, of: node, program: "hx")

        let item = try #require(fx.items("node-1 hx").first)
        #expect(item.id == "tab:\(tab.id.uuidString)")
        #expect(item.subtitle == "homelab \u{203A} node-1")
        #expect(item.subtitlePath == ["homelab", "node-1"])
        // A typed `>` matches the separator, with or without spaces.
        for query in ["homelab>node-1 hx", "homelab > node-1 hx", "homelab\u{3009}node-1 hx"] {
            #expect(fx.items(query).map(\.id) == [item.id], "\(query)")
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
        #expect(pinnedItem.subtitle == PinnedTabs.displayName)
        #expect(pinnedItem.subtitlePath == nil)
        let scratchItem = try #require(fx.items("scratchprog").first)
        #expect(scratchItem.subtitle == ScratchTabs.displayName)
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
    func a_project_ranks_above_its_own_tab_and_a_tab_above_an_equal_command() throws {
        let fx = makeFixture()
        let api = TestModel.project(fx.state, name: "api", path: "/tmp/api")
        try firstTab(fx.state, of: api, program: "zsh")
        let engine = PaletteEngine(
            sources: [ProjectSource(), TabSource(), CommandSource()],
            context: fx.context,
            pathSource: nil
        )

        // The tab matches only by its project, 2 fields down.
        let rows = engine.search("api").flatMap(\.items)
        let projectIndex = try #require(rows.firstIndex { $0.id == "project:\(api.id.uuidString)" })
        let tabIndex = try #require(rows.firstIndex { $0.id.hasPrefix("tab:") })
        #expect(projectIndex < tabIndex)

        // The same match: a tab gets the boost of a project over a command.
        let tab = try #require(fx.items("zsh").first)
        let bare = try #require(Search.match("zsh", fields: ["zsh"]))
        #expect(tab.score == -Int(bare.score) - 1)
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
