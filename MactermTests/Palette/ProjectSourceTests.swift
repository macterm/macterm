import Foundation
@testable import Macterm
import Testing

@MainActor
struct ProjectSourceTests {
    // MARK: - Helpers

    /// A PaletteContext backed entirely by tempdirs (never the developer's real
    /// projects.json or ~/.config/macterm/projects/), with `projects` seeded.
    private func makeContext(_ projects: [Project]) -> (PaletteContext, AppState, ProjectStore) {
        let filesDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-ps-tests-projects-\(UUID().uuidString)", isDirectory: true)
        let state = TestModel.appState(
            projectFiles: ProjectFileStore(directoryURL: filesDir)
        )
        let store = TestModel.projectStore(state)
        store.onAdd = { [weak state] in state?.projectAdded($0) }
        for project in projects {
            store.add(project)
        }
        return (PaletteContext(appState: state, projectStore: store), state, store)
    }

    // MARK: - items(query:)

    @Test
    func items_match_by_name() {
        let (ctx, _, _) = makeContext([Project(name: "widgets", path: "/tmp/widgets")])
        let results = ProjectSource().items(query: "widg", context: ctx)
        #expect(results.count == 1)
        #expect(results.first?.title == "widgets")
    }

    @Test
    func items_match_by_path() {
        let (ctx, _, _) = makeContext([Project(name: "alpha", path: "/tmp/beta-dir")])
        // The needle matches the path but not the name.
        let results = ProjectSource().items(query: "beta", context: ctx)
        #expect(results.count == 1)
        #expect(results.first?.title == "alpha")
    }

    @Test
    func items_use_best_of_name_or_path_score() throws {
        // The name is a whole-word match, the path a later field's: the
        // name's score wins, and the project boost (1) comes off it.
        let (ctx, _, _) = makeContext([Project(name: "server", path: "/tmp/xyz/server")])
        let item = try #require(ProjectSource().items(query: "server", context: ctx).first)
        let name = try #require(Search.match("server", fields: ["server"]))
        #expect(item.score == -Int(name.score) - 1)
    }

    @Test
    func items_omit_nonmatching_projects() {
        let (ctx, _, _) = makeContext([Project(name: "alpha", path: "/tmp/alpha")])
        #expect(ProjectSource().items(query: "zzznope", context: ctx).isEmpty)
    }

    @Test
    func items_boost_ranks_project_below_command_only_when_worse() throws {
        // The boost puts a project just above a command matched equally well.
        let (ctx, _, _) = makeContext([Project(name: "status", path: "/tmp/status")])
        let item = try #require(ProjectSource().items(query: "status", context: ctx).first)
        #expect(item.score < 0) // boosted below a bare command's typical positive score
    }

    @Test
    func a_project_inside_another_shows_the_path_of_parent_names() throws {
        let work = Project(name: "Work", path: "/tmp/work")
        let api = Project(name: "api", path: "/tmp/api")
        let handlers = Project(name: "handlers", path: "/tmp/handlers")
        let (ctx, _, store) = makeContext([work, api, handlers])
        #expect(store.move(api.id, into: work.id))
        #expect(store.move(handlers.id, into: api.id))

        let deep = try #require(ProjectSource().items(query: "handlers", context: ctx).first)
        #expect(deep.subtitle == "Work \u{203A} api")
        // The row draws the names with a chevron between them.
        #expect(deep.subtitlePath == ["Work", "api"])
        let child = try #require(ProjectSource().items(query: "api", context: ctx).first { $0.title == "api" })
        #expect(child.subtitle == "Work")
        let top = try #require(ProjectSource().items(query: "Work", context: ctx).first { $0.title == "Work" })
        #expect(top.subtitle == "/tmp/work")
        #expect(top.subtitlePath == nil, "a folder is not a project path")
    }

    @Test
    func a_query_finds_a_project_by_the_names_above_it() {
        let work = Project(name: "Work", path: "/tmp/w")
        let api = Project(name: "api", path: "/tmp/a")
        let (ctx, _, store) = makeContext([work, api, Project(name: "app", path: "/tmp/b")])
        #expect(store.move(api.id, into: work.id))

        // The path is shown as "Work › api". A query typed with ">" or
        // "〉", with no spaces or with no separator finds it too (Ethan,
        // 2026-11-30, ui-review 0719).
        for query in ["work api", "work>api", "workapi", "Work > api", "work\u{3009}api", "Work \u{3009} api", "work\u{203A}api"] {
            #expect(ProjectSource().items(query: query, context: ctx).map(\.title) == ["api"], "\(query)")
        }
        // A parent is a row of its own, and its children match its name.
        #expect(Set(ProjectSource().items(query: "work", context: ctx).map(\.title)) == ["Work", "api"])
    }

    // MARK: - emptyItems

    @Test
    func emptyItems_excludes_the_active_project() {
        let active = Project(name: "active", path: "/tmp/active")
        let other = Project(name: "other", path: "/tmp/other")
        let (ctx, state, _) = makeContext([active, other])
        state.selectProject(active)
        let titles = ProjectSource().emptyItems(context: ctx)?.map(\.title) ?? []
        #expect(!titles.contains("active"))
        #expect(titles.contains("other"))
    }

    @Test
    func emptyItems_caps_at_five() {
        let projects = (0 ..< 8).map { Project(name: "p\($0)", path: "/tmp/p\($0)") }
        let (ctx, _, _) = makeContext(projects)
        let items = ProjectSource().emptyItems(context: ctx) ?? []
        #expect(items.count == 5)
    }

    @Test
    func emptyItems_nil_when_only_the_active_project_exists() {
        let only = Project(name: "solo", path: "/tmp/solo")
        let (ctx, state, _) = makeContext([only])
        state.selectProject(only)
        #expect(ProjectSource().emptyItems(context: ctx) == nil)
    }

    @Test
    func emptyItems_falls_back_to_store_when_recency_is_empty() {
        // No project selected → recency is empty → falls back to the store list.
        let (ctx, _, _) = makeContext([
            Project(name: "one", path: "/tmp/one"),
            Project(name: "two", path: "/tmp/two"),
        ])
        let titles = ProjectSource().emptyItems(context: ctx)?.map(\.title) ?? []
        #expect(Set(titles) == ["one", "two"])
    }
}
