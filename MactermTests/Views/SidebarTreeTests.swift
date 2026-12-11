import AppKit
import Foundation
@testable import Macterm
import Testing
import UniformTypeIdentifiers

@MainActor
struct SidebarTreeTests {
    private func makeStore() -> ProjectStore {
        let store = ProjectStore(writer: ModelWriter(connection: TestModel.connection()))
        store.autoAssignsColors = { false }
        return store
    }

    /// Top level: `a`, `g` (holds `b` and `inner`, which holds `c`), `d`.
    /// `g` and `inner` have no folder, as a dev build's old group rows; the
    /// tree treats them as every other project.
    private struct Fixture {
        let store: ProjectStore
        let a: Project
        let g: Project
        let b: Project
        let inner: Project
        let c: Project
        let d: Project
    }

    private func makeFixture() -> Fixture {
        let store = makeStore()
        func stored(_ project: Project?) -> Project {
            guard let project else { preconditionFailure("the test server refused the project") }
            return project
        }
        let a = stored(store.create(name: "a", path: "/tmp/a"))
        let g = stored(store.add(Project(name: "g", path: "")))
        let b = stored(store.add(Project(name: "b", path: "/tmp/b", parent: g.id)))
        let inner = stored(store.add(Project(name: "inner", path: "/tmp/inner", parent: g.id)))
        let c = stored(store.add(Project(name: "c", path: "/tmp/c", parent: inner.id)))
        let d = stored(store.create(name: "d", path: "/tmp/d"))
        return Fixture(store: store, a: a, g: g, b: b, inner: inner, c: c, d: d)
    }

    private func names(_ nodes: [SidebarNode]) -> [String] {
        nodes.map { node in
            node.children.isEmpty
                ? node.project.name
                : "\(node.project.name)(\(names(node.children).joined(separator: ",")))"
        }
    }

    @Test
    func nodes_nest_projects_in_store_order() {
        let f = makeFixture()
        #expect(names(SidebarTree.nodes(in: f.store)) == ["a", "g(b,inner(c))", "d"])
    }

    @Test
    func a_project_with_a_folder_holds_its_children() {
        let f = makeFixture()
        _ = f.store.add(Project(name: "child", path: "/tmp/child", parent: f.a.id))
        #expect(names(SidebarTree.nodes(in: f.store)) == ["a(child)", "g(b,inner(c))", "d"])
    }

    @Test
    func selectable_items_list_tabs_then_children_of_open_projects() {
        let f = makeFixture()
        let nodes = SidebarTree.nodes(in: f.store)
        let gTab = UUID()
        let bTab = UUID()
        let tabs: (UUID) -> [UUID] = { id in
            switch id {
            case f.g.id: [gTab]
            case f.b.id: [bTab]
            default: []
            }
        }

        let closed = SidebarTree.selectableItems(nodes, expanded: [], tabs: tabs)
        #expect(closed == [.project(f.a.id), .project(f.g.id), .project(f.d.id)])

        let open = SidebarTree.selectableItems(nodes, expanded: [f.g.id, f.b.id], tabs: tabs)
        #expect(open == [
            .project(f.a.id),
            .project(f.g.id), .tab(projectID: f.g.id, tabID: gTab),
            .project(f.b.id), .tab(projectID: f.b.id, tabID: bTab),
            .project(f.inner.id),
            .project(f.d.id),
        ], "a parent's tabs come before its children, and the closed inner hides c")

        let hidden = SidebarTree.selectableItems(nodes, expanded: [f.b.id, f.inner.id], tabs: tabs)
        #expect(hidden == [.project(f.a.id), .project(f.g.id), .project(f.d.id)], "a closed parent hides every row inside it")
    }

    @Test
    func parents_to_open_are_every_project_above() {
        let f = makeFixture()
        #expect(Set(SidebarTree.parentsToOpen(for: f.c.id, in: f.store)) == [f.g.id, f.inner.id])
        #expect(SidebarTree.parentsToOpen(for: f.a.id, in: f.store).isEmpty)
    }

    @Test
    func drop_on_a_project_header_moves_the_project_inside() {
        let f = makeFixture()
        #expect(SidebarTree.drop(f.a.id, onto: f.inner, in: f.store))
        #expect(f.store.row(f.a.id)?.parent == f.inner.id)
        #expect(f.store.children(of: f.inner.id).map(\.name) == ["c", "a"])

        #expect(SidebarTree.drop(f.d.id, onto: f.b, in: f.store), "a project with a folder takes a project too")
        #expect(f.store.row(f.d.id)?.parent == f.b.id)
    }

    @Test
    func drop_of_a_project_into_itself_is_refused() {
        let f = makeFixture()
        #expect(!SidebarTree.drop(f.g.id, onto: f.inner, in: f.store))
        #expect(!SidebarTree.drop(f.g.id, onto: f.g, in: f.store))
        #expect(!SidebarTree.drop(f.g.id, onto: f.c, in: f.store))
        #expect(f.store.row(f.g.id)?.parent == nil)
    }

    @Test
    func move_targets_leave_out_the_parent_itself_and_the_projects_inside() {
        let f = makeFixture()
        #expect(SidebarTree.moveTargets(for: f.b.id, in: f.store).map(\.id) == [f.a.id, f.inner.id, f.c.id, f.d.id])
        #expect(SidebarTree.moveTargets(for: f.g.id, in: f.store).map(\.id) == [f.a.id, f.d.id])
        #expect(SidebarTree.moveTargets(for: f.c.id, in: f.store).map(\.id) == [f.a.id, f.g.id, f.b.id, f.d.id])
    }

    @Test
    func path_name_joins_the_projects_above() {
        let f = makeFixture()
        #expect(SidebarTree.pathName(of: f.c, in: f.store) == "g \u{203A} inner \u{203A} c")
        #expect(SidebarTree.pathName(of: f.g, in: f.store) == "g")
        // The CLI prints the typed form, with `>`.
        #expect(SidebarTree.typedPathName(of: f.c, in: f.store) == "g > inner > c")
    }

    @Test
    func a_typed_path_finds_the_project_with_or_without_spaces() {
        let f = makeFixture()
        for text in ["g>inner>c", "g > inner > c", " g >inner> c "] {
            #expect(SidebarTree.projects(atPath: text, in: f.store).map(\.id) == [f.c.id], "\(text)")
        }
        // One name finds the project at any depth, as it is typed.
        #expect(SidebarTree.projects(atPath: "c", in: f.store).map(\.id) == [f.c.id])
        #expect(SidebarTree.projects(atPath: " c", in: f.store).isEmpty)
        // Each name of a path matches exactly, from the top level.
        #expect(SidebarTree.projects(atPath: "inner>c", in: f.store).isEmpty)
        #expect(SidebarTree.projects(atPath: "g>c", in: f.store).isEmpty)
    }

    @Test
    func a_typed_path_splits_at_each_separator_and_trims_each_name() {
        #expect(Project.pathText(["Work", "api", "lib"]) == "Work > api > lib")
        #expect(Project.displayPathText(["Work", "api", "lib"]) == "Work \u{203A} api \u{203A} lib")
        #expect(Project.displayQuery("work>api") == "work\u{203A}api")
        #expect(Project.displayQuery("work\u{3009}api") == "work\u{203A}api")
        #expect(Project.pathNames(in: "Work>api") == ["Work", "api"])
        #expect(Project.pathNames(in: " Work > api ") == ["Work", "api"])
        #expect(Project.pathNames(in: " api ") == [" api "], "one name is kept as typed")
        #expect(Project.pathNames(in: "api >") == ["api", ""], "an empty name matches no project")
        #expect(Project.pathNames(in: "client/server") == ["client/server"])
    }

    @Test
    func a_name_with_a_slash_is_one_name_of_a_path() throws {
        let f = makeFixture()
        let slashed = try #require(f.store.create(name: "client/server", path: "/tmp/cs", parent: f.g.id))
        #expect(SidebarTree.pathName(of: slashed, in: f.store) == "g \u{203A} client/server")
        #expect(SidebarTree.projects(atPath: "g>client/server", in: f.store).map(\.id) == [slashed.id])
        #expect(SidebarTree.projects(atPath: "client/server", in: f.store).map(\.id) == [slashed.id])
    }

    @Test
    func a_header_accepts_a_project_that_the_drop_moves() {
        let f = makeFixture()
        // Into another project, also one inside another project.
        #expect(SidebarTree.accepts(f.a.id, onto: f.d, in: f.store))
        #expect(SidebarTree.accepts(f.a.id, onto: f.c, in: f.store))
        #expect(SidebarTree.accepts(f.b.id, onto: f.inner, in: f.store))
        // Not onto itself, not into a project inside it, not into its parent.
        #expect(!SidebarTree.accepts(f.a.id, onto: f.a, in: f.store))
        #expect(!SidebarTree.accepts(f.g.id, onto: f.c, in: f.store))
        #expect(!SidebarTree.accepts(f.b.id, onto: f.g, in: f.store))
    }

    @Test
    func the_header_highlight_follows_what_the_drop_does() throws {
        let f = makeFixture()
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("macterm-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let projectType = NSPasteboard.PasteboardType(UTType.mactermProject.identifier)
        // A project drag: the pasteboard has the type. The header reads the
        // project whose drag began, not the data, which SwiftUI writes late.
        pasteboard.clearContents()
        pasteboard.setData(Data(), forType: projectType)
        func highlights(_ dragged: Project?, onto target: Project) -> Bool {
            SidebarDropTarget.highlights(pasteboard, onto: target, in: f.store, dragged: dragged?.id)
        }
        #expect(highlights(f.a, onto: f.d))
        #expect(!highlights(f.a, onto: f.a))
        #expect(!highlights(f.g, onto: f.inner))
        #expect(!highlights(f.b, onto: f.g))
        // No drag began here: no highlight.
        #expect(!highlights(nil, onto: f.d))

        // A tab or a pane always goes into the project.
        pasteboard.clearContents()
        try pasteboard.setData(
            JSONEncoder().encode(MovableTab(tabID: UUID(), sourceProjectID: f.a.id)),
            forType: NSPasteboard.PasteboardType(UTType.mactermTab.identifier)
        )
        #expect(highlights(nil, onto: f.a))
        pasteboard.clearContents()
        pasteboard.setData(MovablePane.payload(for: UUID()), forType: .mactermPaneID)
        #expect(highlights(nil, onto: f.d))

        // Text: no highlight.
        pasteboard.clearContents()
        pasteboard.setString("/tmp", forType: .string)
        #expect(!highlights(f.a, onto: f.d))
    }

    /// A closed project opens under a drag unless the drop refuses it: a
    /// project into itself or into a project inside it.
    @Test
    func a_header_opens_under_a_drag_that_it_does_not_refuse() {
        let f = makeFixture()
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("macterm-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType(UTType.mactermProject.identifier))
        func refuses(_ dragged: Project?, onto target: Project) -> Bool {
            SidebarDropTarget.refuses(pasteboard, onto: target, in: f.store, dragged: dragged?.id)
        }
        #expect(!refuses(f.a, onto: f.d))
        #expect(refuses(f.a, onto: f.a))
        #expect(refuses(f.g, onto: f.inner))
        #expect(!refuses(nil, onto: f.d))

        // A tab opens every closed project, also before its data is written.
        pasteboard.clearContents()
        pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType(UTType.mactermTab.identifier))
        #expect(!refuses(f.a, onto: f.a))
    }

    @Test
    func a_project_drag_records_the_project_when_it_begins() {
        let id = UUID()
        #expect(MovableProject.beginDrag(id).projectID == id)
        #expect(MovableProject.lastDragged == id)
    }

    /// The row after a removal: the first row after the removed rows that
    /// stays, else the last row before them.
    @Test
    func the_row_after_a_removal_is_the_next_row_that_stays() {
        let p = UUID(), q = UUID()
        let t = (0 ..< 4).map { _ in UUID() }
        let order: [SidebarItem] = [.project(p)] + t.map { .tab(projectID: p, tabID: $0) } + [.project(q)]
        func next(_ selected: [SidebarItem], gone extra: Set<SidebarItem> = []) -> SidebarItem? {
            let set = Set(selected)
            return SidebarTree.rowAfterRemoval(of: set, in: order) { set.contains($0) || extra.contains($0) }
        }
        #expect(next([.tab(projectID: p, tabID: t[0])]) == .tab(projectID: p, tabID: t[1]))
        #expect(next([.tab(projectID: p, tabID: t[0]), .tab(projectID: p, tabID: t[2])]) == .tab(projectID: p, tabID: t[3]))
        #expect(next([.tab(projectID: p, tabID: t[3]), .project(q)]) == .tab(projectID: p, tabID: t[2]))
        let tabsOfP = Set(t.map { SidebarItem.tab(projectID: p, tabID: $0) })
        #expect(next([.project(p)], gone: tabsOfP) == .project(q), "the tabs of a removed project go with it")
        #expect(next(order) == nil)
        #expect(SidebarTree.rowAfterRemoval(of: [.project(p)], in: order) { _ in false } == nil, "no row goes")
    }
}
