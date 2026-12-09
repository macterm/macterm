import Foundation
@testable import Macterm
import Testing

/// The one rule of a drop on the sidebar's outline view. The tree: a pinned
/// row P0, then Outer (O0, Inner (I0, Deep (D0, D1))), Next (N0), and a
/// scratch row X0.
@MainActor
struct SidebarDropRuleTests {
    let pinned = UUID(), scratch = UUID()
    let outer = UUID(), inner = UUID(), deep = UUID(), next = UUID()
    let p0 = UUID(), o0 = UUID(), i0 = UUID(), d0 = UUID(), d1 = UUID(), n0 = UUID(), x0 = UUID()

    private func tab(_ project: UUID, _ id: UUID) -> SidebarOutlineNode {
        SidebarOutlineNode(item: .tab(projectID: project, tabID: id))
    }

    var tree: SidebarDropRule.Tree {
        let deepNode = SidebarOutlineNode(item: .project(deep), children: [tab(deep, d0), tab(deep, d1)])
        let innerNode = SidebarOutlineNode(item: .project(inner), children: [tab(inner, i0), deepNode])
        return SidebarDropRule.Tree(
            roots: [
                tab(pinned, p0),
                SidebarOutlineNode(item: .project(outer), children: [tab(outer, o0), innerNode]),
                SidebarOutlineNode(item: .project(next), children: [tab(next, n0)]),
                tab(scratch, x0),
            ],
            expanded: [outer, inner, deep, next],
            pinnedProject: pinned
        )
    }

    private func drop(_ payload: SidebarDragPayload, _ parent: SidebarItem?, _ index: Int, upper: Bool = false) -> SidebarDrop? {
        SidebarDropRule.drop(payload, parent: parent, index: index, upperHalf: upper, in: tree)
    }

    @Test
    func a_tab_goes_to_the_slot_among_the_tabs_and_its_project_shows_the_pill() {
        let result = drop(.tab(n0), .project(deep), 1)
        #expect(result == SidebarDrop(parent: .project(deep), index: 1, landing: .tabs(project: deep, before: d1), pill: deep))
        // At the end of Deep's tabs.
        #expect(drop(.tab(n0), .project(deep), 2)?.landing == .tabs(project: deep, before: nil))
    }

    @Test
    func a_tab_among_the_projects_inside_a_project_goes_after_its_tabs() {
        // Below Deep, at the indent of Deep's header: Inner, after I0.
        let result = drop(.tab(n0), .project(inner), 2)
        #expect(result == SidebarDrop(parent: .project(inner), index: 1, landing: .tabs(project: inner, before: nil), pill: inner))
        #expect(drop(.tab(n0), .project(outer), 2)?.parent == .project(outer))
        #expect(drop(.tab(n0), .project(outer), 2)?.index == 1)
    }

    @Test
    func a_tab_at_the_top_level_goes_to_the_end_of_the_open_project_above() {
        // Far left below D1: Outer's subtree ends in Deep.
        let result = drop(.tab(n0), nil, 2)
        #expect(result == SidebarDrop(parent: .project(deep), index: 2, landing: .tabs(project: deep, before: nil), pill: deep))
        // With no scratch rows, the slot below Next: N0's own place gives no
        // drop; another tab goes to the end of Next.
        let noScratch = SidebarDropRule.Tree(roots: Array(tree.roots.dropLast()), expanded: tree.expanded, pinnedProject: pinned)
        #expect(SidebarDropRule.drop(.tab(n0), parent: nil, index: 3, upperHalf: false, in: noScratch) == nil)
        #expect(SidebarDropRule.drop(.tab(o0), parent: nil, index: 3, upperHalf: false, in: noScratch)?.landing
            == .tabs(project: next, before: nil))
    }

    @Test
    func a_tab_at_the_top_level_below_a_closed_project_has_no_drop() {
        let closed = SidebarDropRule.Tree(roots: tree.roots, expanded: [inner, deep, next], pinnedProject: pinned)
        #expect(SidebarDropRule.drop(.tab(n0), parent: nil, index: 2, upperHalf: false, in: closed) == nil)
        // Inner open but Deep closed: the rows above the line are Deep's header.
        let deepClosed = SidebarDropRule.Tree(roots: tree.roots, expanded: [outer, inner, next], pinnedProject: pinned)
        #expect(SidebarDropRule.drop(.tab(n0), parent: nil, index: 2, upperHalf: false, in: deepClosed) == nil)
    }

    @Test
    func the_pinned_and_the_scratch_rows_are_slots_with_no_pill() {
        #expect(drop(.tab(o0), nil, 0) == SidebarDrop(parent: nil, index: 0, landing: .pinned(before: p0), pill: nil))
        #expect(drop(.tab(o0), nil, 1)?.landing == .pinned(before: nil))
        #expect(drop(.tab(o0), nil, 3) == SidebarDrop(parent: nil, index: 3, landing: .tabs(project: scratch, before: x0), pill: nil))
        #expect(drop(.tab(o0), nil, 4)?.landing == .tabs(project: scratch, before: nil))
        // A pane to a pinned slot.
        #expect(drop(.pane(UUID(), canSeparate: true), nil, 0)?.landing == .pinned(before: p0))
    }

    @Test
    func a_drop_on_a_tab_row_goes_beside_it() {
        #expect(drop(.tab(n0), .tab(projectID: deep, tabID: d0), -1, upper: true)?.index == 0)
        #expect(drop(.tab(n0), .tab(projectID: deep, tabID: d0), -1, upper: false)?.index == 1)
        #expect(drop(.tab(o0), .tab(projectID: pinned, tabID: p0), -1, upper: true)?.landing == .pinned(before: p0))
    }

    @Test
    func a_drop_on_a_header_goes_into_its_project() {
        #expect(drop(.tab(n0), .project(deep), -1) == SidebarDrop(
            parent: .project(deep),
            index: -1,
            landing: .tabs(project: deep, before: nil),
            pill: deep
        ))
        #expect(drop(.pane(UUID(), canSeparate: true), .project(outer), -1)?.landing == .tabs(project: outer, before: nil))
        #expect(drop(.project(next), .project(deep), -1)?.landing == .projects(parent: deep, before: nil))
    }

    @Test
    func a_drop_that_changes_nothing_has_no_drop() {
        // A tab next to its own row, or on its own project's header.
        #expect(drop(.tab(d0), .project(deep), 0) == nil)
        #expect(drop(.tab(d0), .project(deep), 1) == nil)
        #expect(drop(.tab(d0), .project(deep), 2) != nil)
        #expect(drop(.tab(d0), .project(deep), -1) == nil)
        #expect(drop(.tab(p0), nil, 0) == nil)
        #expect(drop(.tab(p0), nil, 1) == nil)
        // The only pane of a tab.
        #expect(drop(.pane(UUID(), canSeparate: false), .project(deep), -1) == nil)
        // A project on itself, on a project inside it, on its own parent, or
        // next to its own row.
        #expect(drop(.project(inner), .project(inner), -1) == nil)
        #expect(drop(.project(inner), .project(deep), -1) == nil)
        #expect(drop(.project(inner), .project(outer), -1) == nil)
        #expect(drop(.project(inner), .project(outer), 1) == nil)
        #expect(drop(.project(inner), .project(outer), 2) == nil)
        #expect(drop(.project(inner), .project(deep), 2) == nil)
        // The index -2 of a drag's exit.
        #expect(drop(.tab(n0), .project(deep), -2) == nil)
    }

    @Test
    func a_project_goes_to_the_nearest_project_slot() {
        // Among the pinned rows: before the first project.
        #expect(drop(.project(next), nil, 0) == SidebarDrop(
            parent: nil,
            index: 1,
            landing: .projects(parent: nil, before: outer),
            pill: nil
        ))
        // Among the scratch rows: after the last project.
        #expect(drop(.project(deep), nil, 4)?.landing == .projects(parent: nil, before: nil))
        #expect(drop(.project(deep), nil, 4)?.index == 3)
        // On the tabs of Deep: after its tabs, inside Deep.
        #expect(drop(.project(next), .project(deep), 1) == SidebarDrop(
            parent: .project(deep),
            index: 2,
            landing: .projects(parent: deep, before: nil),
            pill: deep
        ))
        // Among the projects inside Inner: that slot.
        #expect(drop(.project(next), .project(inner), 1)?.landing == .projects(parent: inner, before: deep))
    }

    @Test
    func a_project_on_a_long_tab_list_takes_the_nearer_slot() {
        let tabs = (0 ..< 6).map { _ in UUID() }
        let long = SidebarDropRule.Tree(
            roots: [
                SidebarOutlineNode(item: .project(outer), children: tabs.map { tab(outer, $0) }),
                SidebarOutlineNode(item: .project(next)),
            ],
            expanded: [outer],
            pinnedProject: nil
        )
        func at(_ index: Int) -> SidebarDrop? {
            SidebarDropRule.drop(.project(next), parent: .project(outer), index: index, upperHalf: false, in: long)
        }
        // The first tab row: after the tabs. Near the header: before Outer.
        #expect(at(1)?.landing == .projects(parent: outer, before: nil))
        #expect(at(2)?.landing == .projects(parent: nil, before: outer))
        #expect(at(4)?.landing == .projects(parent: outer, before: nil))
    }

    /// The drop at the place that the rule gives is the same drop: the
    /// validation and the drop agree.
    @Test
    func every_drop_gives_itself_again() {
        let items: [SidebarItem?] = [nil] + [outer, inner, deep, next].map { .project($0) }
        let payloads: [SidebarDragPayload] = [
            .tab(n0),
            .tab(d1),
            .tab(p0),
            .tab(x0),
            .project(next),
            .project(deep),
            .project(outer),
            .pane(UUID(), canSeparate: true),
        ]
        for payload in payloads {
            for parent in items {
                for index in -1 ... 6 {
                    guard let first = drop(payload, parent, index) else { continue }
                    #expect(drop(payload, first.parent, first.index) == first, "\(payload) \(String(describing: parent)) \(index)")
                    // A pill only for a drop into a project of the tree.
                    switch first.landing {
                    case .pinned: #expect(first.pill == nil)
                    case let .tabs(project, _): #expect(first.pill == (project == scratch ? nil : project))
                    case let .projects(parent, _): #expect(first.pill == parent)
                    }
                }
            }
        }
    }
}
