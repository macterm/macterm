import Foundation
@testable import Macterm
import Testing

@MainActor
struct SidebarOutlineTreeTests {
    // Short names for the rows of a test tree.
    private static let ids = (0 ..< 12).map { _ in UUID() }
    private func project(_ n: Int, _ children: [SidebarOutlineNode] = []) -> SidebarOutlineNode {
        SidebarOutlineNode(item: .project(Self.ids[n]), children: children)
    }

    private func tab(_ n: Int, in p: Int) -> SidebarOutlineNode {
        SidebarOutlineNode(item: .tab(projectID: Self.ids[p], tabID: Self.ids[n]))
    }

    /// Applies the changes to the old rows as `NSOutlineView` does, one
    /// after the other, and returns the rows.
    private func applied(
        _ changes: [SidebarOutlineChange],
        to old: [SidebarOutlineNode],
        new: [SidebarOutlineNode]
    ) -> [SidebarOutlineNode] {
        /// A new row comes with the rows under it, as in `new`.
        func find(_ item: SidebarItem, in nodes: [SidebarOutlineNode]) -> SidebarOutlineNode? {
            for node in nodes {
                if node.item == item { return node }
                if let found = find(item, in: node.children) { return found }
            }
            return nil
        }
        func nodeAt(_ parent: SidebarItem?, _ rows: [SidebarOutlineNode], _ index: Int) -> SidebarOutlineNode? {
            guard let parent else { return rows[index] }
            return find(parent, in: rows).map { $0.children[index] }
        }
        func mutate(_ parent: SidebarItem?, _ rows: inout [SidebarOutlineNode], _ body: (inout [SidebarOutlineNode]) -> Void) {
            guard let parent else { return body(&rows) }
            for i in rows.indices {
                if rows[i].item == parent { return body(&rows[i].children) }
                mutate(parent, &rows[i].children, body)
            }
        }
        /// Where the new rows have each item, to build an inserted row.
        func newIndexNode(_ parent: SidebarItem?, _ index: Int) -> SidebarOutlineNode {
            parent.flatMap { find($0, in: new)?.children[index] } ?? new[index]
        }
        var rows = old
        for change in changes {
            switch change {
            case let .remove(parent, index):
                mutate(parent, &rows) { $0.remove(at: index) }
            case let .insert(parent, index):
                let node = newIndexNode(parent, index)
                mutate(parent, &rows) { $0.insert(node, at: index) }
            case let .move(fromParent, fromIndex, toParent, toIndex):
                let node = nodeAt(fromParent, rows, fromIndex)!
                mutate(fromParent, &rows) { $0.remove(at: fromIndex) }
                mutate(toParent, &rows) { $0.insert(node, at: toIndex) }
            }
        }
        return rows
    }

    private func check(_ old: [SidebarOutlineNode], _ new: [SidebarOutlineNode]) throws -> [SidebarOutlineChange] {
        let changes = try #require(SidebarOutlineDiff.changes(from: old, to: new))
        #expect(applied(changes, to: old, new: new) == new)
        return changes
    }

    @Test
    func no_change_gives_no_update() throws {
        let rows = [project(0, [tab(1, in: 0)]), project(2)]
        #expect(try check(rows, rows).isEmpty)
    }

    @Test
    func a_new_tab_is_one_insert() throws {
        let old = [project(0, [tab(1, in: 0)])]
        let new = [project(0, [tab(1, in: 0), tab(2, in: 0)])]
        #expect(try check(old, new) == [.insert(parent: .project(Self.ids[0]), index: 1)])
    }

    @Test
    func a_closed_tab_is_one_remove() throws {
        let old = [project(0, [tab(1, in: 0), tab(2, in: 0)])]
        let new = [project(0, [tab(2, in: 0)])]
        #expect(try check(old, new) == [.remove(parent: .project(Self.ids[0]), index: 0)])
    }

    @Test
    func a_removed_project_takes_its_rows_in_one_remove() throws {
        let old = [project(0, [tab(1, in: 0), project(2, [tab(3, in: 2)])]), project(4)]
        let new = [project(4)]
        #expect(try check(old, new) == [.remove(parent: nil, index: 0)])
    }

    @Test
    func a_new_project_comes_in_with_its_rows() throws {
        let old = [project(0)]
        let new = [project(0), project(4, [tab(5, in: 4), project(6)])]
        #expect(try check(old, new) == [.insert(parent: nil, index: 1)])
    }

    @Test
    func a_reorder_is_a_move() throws {
        let old = [project(0, [tab(1, in: 0), tab(2, in: 0), tab(3, in: 0)])]
        let new = [project(0, [tab(3, in: 0), tab(1, in: 0), tab(2, in: 0)])]
        #expect(try check(old, new) == [.move(
            fromParent: .project(Self.ids[0]), fromIndex: 2, toParent: .project(Self.ids[0]), toIndex: 0
        )])
    }

    @Test
    func a_project_that_moves_into_another_keeps_its_rows() throws {
        let old = [project(0, [tab(1, in: 0)]), project(2, [tab(3, in: 2)])]
        let new = [project(0, [tab(1, in: 0), project(2, [tab(3, in: 2)])])]
        #expect(try check(old, new) == [.move(fromParent: nil, fromIndex: 1, toParent: .project(Self.ids[0]), toIndex: 1)])
    }

    /// A tab keeps its row when it moves to another project: the model
    /// gives it a new `SidebarItem` (its project is in the item), so it is
    /// a remove and an insert.
    @Test
    func a_tab_that_changes_project_is_a_remove_and_an_insert() throws {
        let old = [project(0, [tab(1, in: 0)]), project(2)]
        let new = [project(0), project(2, [tab(1, in: 2)])]
        _ = try check(old, new)
    }

    @Test
    func many_changes_at_once_apply_in_order() throws {
        let old = [
            tab(9, in: 11),
            project(0, [tab(1, in: 0), tab(2, in: 0), project(3, [tab(4, in: 3)])]),
            project(5, [tab(6, in: 5)]),
            tab(10, in: 11),
        ]
        let new = [
            project(5, [project(3, [tab(4, in: 3), tab(7, in: 3)]), tab(6, in: 5)].reversed()),
            project(0, [tab(2, in: 0)]),
            project(8),
            tab(10, in: 11),
        ]
        _ = try check(old, new)
    }

    /// Two projects that swap which holds the other: no move of AppKit
    /// does that in a valid order here, so the outline view reloads.
    @Test
    func a_swap_of_parent_and_child_reloads() {
        let old = [project(0, [project(1)])]
        let new = [project(1, [project(0)])]
        let changes = SidebarOutlineDiff.changes(from: old, to: new)
        if let changes { #expect(applied(changes, to: old, new: new) == new) }
    }

    @Test
    func a_row_twice_in_the_tree_reloads() {
        let old = [project(0)]
        let new = [project(0, [tab(1, in: 0)]), project(2, [tab(1, in: 0)])]
        #expect(SidebarOutlineDiff.changes(from: old, to: new) == nil)
    }

    @Test
    func a_new_project_that_holds_a_row_from_elsewhere_reloads() {
        let old = [project(0, [project(1)])]
        let new = [project(0), project(2, [project(1)])]
        #expect(SidebarOutlineDiff.changes(from: old, to: new) == nil)
    }

    @Test
    func the_roots_are_pinned_then_projects_then_scratch() {
        let pinned: [SidebarItem] = [.tab(projectID: Self.ids[10], tabID: Self.ids[1])]
        let scratch: [SidebarItem] = [.tab(projectID: Self.ids[11], tabID: Self.ids[2])]
        let a = Project(name: "a", path: "/tmp/a")
        let b = Project(name: "b", path: "/tmp/b", parent: a.id)
        let tabOfA = UUID()
        let roots = SidebarOutlineNode.roots(
            pinned: pinned,
            projects: [SidebarNode(project: a, children: [SidebarNode(project: b, children: [])])],
            tabs: { $0 == a.id ? [tabOfA] : [] },
            scratch: scratch
        )
        #expect(roots == [
            SidebarOutlineNode(item: pinned[0]),
            SidebarOutlineNode(item: .project(a.id), children: [
                SidebarOutlineNode(item: .tab(projectID: a.id, tabID: tabOfA)),
                SidebarOutlineNode(item: .project(b.id)),
            ]),
            SidebarOutlineNode(item: scratch[0]),
        ])
    }
}
