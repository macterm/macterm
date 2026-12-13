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

    /// A pointer above the scratch zone, unless `below` puts it there.
    private func drop(
        _ payload: SidebarDragPayload,
        _ parent: SidebarItem?,
        _ index: Int,
        upper: Bool = false,
        below: CGFloat = -1,
        in tree: SidebarDropRule.Tree? = nil
    ) -> SidebarDrop? {
        SidebarDropRule.drop(payload, .init(parent: parent, index: index, upperHalf: upper, belowProjects: below), in: tree ?? self.tree)
    }

    /// Below the last row, AppKit proposes the top level at the child index
    /// 0. The rule reads it as the empty space below the rows (issue 0979):
    /// a project goes to the end of the top level, not to the first slot.
    @Test
    func a_proposal_below_the_last_row_is_the_end_of_the_top_level() {
        let below = SidebarDropRule.Proposal(parent: nil, index: 0, belowRows: true)
        #expect(SidebarDropRule.drop(.project(deep), below, in: tree) == SidebarDrop(
            parent: nil,
            index: 3,
            landing: .projects(parent: nil, before: nil),
            pill: nil
        ))
        // The same proposal with the pointer on the rows is the first slot.
        #expect(drop(.project(deep), nil, 0)?.landing == .projects(parent: nil, before: outer))
        // A tab below the rows goes to the end of the scratch rows.
        let deepBelow = SidebarDropRule.Proposal(parent: nil, index: 0, belowProjects: 3, belowRows: true)
        #expect(SidebarDropRule.drop(.tab(d0), deepBelow, in: tree)?.landing == .scratch(before: nil))
        // The gap after the last row of an open project stays in the project.
        let inNext = SidebarDropRule.Proposal(parent: .project(next), index: 1, belowRows: true)
        #expect(SidebarDropRule.drop(.project(deep), inNext, in: tree)?.landing == .projects(parent: next, before: nil))
        // AppKit's exit of a drag stays no drop.
        #expect(SidebarDropRule.drop(.project(deep), .init(parent: nil, index: -2, belowRows: true), in: tree) == nil)
    }

    @Test
    func a_tab_goes_to_the_slot_among_the_tabs_and_its_project_shows_the_pill() {
        let result = drop(.tab(n0), .project(deep), 1)
        #expect(result == SidebarDrop(parent: .project(deep), index: 1, landing: .tabs(project: deep, before: d1), pill: deep))
        // At the end of Deep's tabs.
        #expect(drop(.tab(n0), .project(deep), 2)?.landing == .tabs(project: deep, before: nil))
    }

    /// A pinned tab or a scratch tab that goes into a project becomes a tab
    /// of that project (issue 0933): the counterpart of the pin and the
    /// scratch images. The drop is the same as for a tab of a project.
    @Test
    func a_pinned_or_scratch_tab_into_a_project_shows_the_project_tab() {
        for (tab, fromPinned) in [(p0, true), (x0, false)] {
            let conversion = SidebarDragConversion.projectTab(fromPinned: fromPinned)
            // A slot among the tabs of a project.
            #expect(drop(.tab(tab), .project(deep), 1) == SidebarDrop(
                parent: .project(deep),
                index: 1,
                landing: .tabs(project: deep, before: d1),
                pill: deep,
                conversion: conversion
            ))
            // A project row.
            #expect(drop(.tab(tab), .project(next), -1) == SidebarDrop(
                parent: .project(next),
                index: -1,
                landing: .tabs(project: next, before: nil),
                pill: next,
                conversion: conversion
            ))
            // Below a project: the end of the last project.
            #expect(drop(.tab(tab), nil, 3)?.conversion == conversion)
        }
        // The pinned rows and the scratch rows: the conversion of that place.
        #expect(drop(.tab(x0), nil, 0)?.conversion == .pinned)
        #expect(drop(.tab(p0), nil, 3, below: 2)?.conversion == .scratch)
        // A move in its own place: no conversion.
        #expect(drop(.tab(n0), .project(deep), 1)?.conversion == nil)
        #expect(drop(.tab(n0), .project(outer), -1)?.conversion == nil)
        // A pane is not a tab of another place.
        #expect(drop(.pane(UUID(), canSeparate: true), .project(deep), 1)?.conversion == nil)
        #expect(drop(.pane(UUID(), canSeparate: true), .project(next), -1)?.conversion == nil)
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
        #expect(drop(.tab(n0), nil, 3, in: noScratch) == nil)
        #expect(drop(.tab(o0), nil, 3, in: noScratch)?.landing == .tabs(project: next, before: nil))
    }

    @Test
    func a_tab_at_the_top_level_below_a_closed_project_has_no_drop() {
        let closed = SidebarDropRule.Tree(roots: tree.roots, expanded: [inner, deep, next], pinnedProject: pinned)
        #expect(drop(.tab(n0), nil, 2, in: closed) == nil)
        // Inner open but Deep closed: the rows above the line are Deep's header.
        let deepClosed = SidebarDropRule.Tree(roots: tree.roots, expanded: [outer, inner, next], pinnedProject: pinned)
        #expect(drop(.tab(n0), nil, 2, in: deepClosed) == nil)
    }

    @Test
    func the_pinned_and_the_scratch_rows_are_slots_with_no_pill() {
        #expect(drop(.tab(o0), nil, 0) == SidebarDrop(parent: nil, index: 0, landing: .pinned(before: p0), pill: nil, conversion: .pinned))
        #expect(drop(.tab(o0), nil, 1)?.landing == .pinned(before: nil))
        #expect(drop(.tab(o0), nil, 3, below: 0.5) == SidebarDrop(
            parent: nil,
            index: 3,
            landing: .scratch(before: x0),
            pill: nil,
            conversion: .scratch
        ))
        #expect(drop(.tab(o0), nil, 4, below: 1.5)?.landing == .scratch(before: nil))
        // A pane to a pinned slot.
        #expect(drop(.pane(UUID(), canSeparate: true), nil, 0)?.landing == .pinned(before: p0))
    }

    /// The pin zone (issue 0732): every slot above the first project. A tab
    /// of a project or a pane there becomes a pinned tab; a pinned tab only
    /// moves.
    @Test
    func above_the_first_project_a_tab_or_a_pane_is_pinned() {
        #expect(drop(.tab(o0), nil, 1)?.conversion == .pinned)
        #expect(drop(.tab(x0), nil, 1)?.conversion == .pinned)
        #expect(drop(.pane(UUID(), canSeparate: true), nil, 1)?.conversion == .pinned)
        #expect(drop(.tab(o0), .tab(projectID: pinned, tabID: p0), -1, upper: false)?.conversion == .pinned)
        let p1 = UUID()
        let two = SidebarDropRule.Tree(roots: [tab(pinned, p1)] + tree.roots, expanded: tree.expanded, pinnedProject: pinned)
        #expect(drop(.tab(p1), nil, 2, in: two) == SidebarDrop(parent: nil, index: 2, landing: .pinned(before: nil), pill: nil))
    }

    @Test
    func with_no_pinned_rows_the_slot_before_the_first_row_pins() {
        let noPinned = SidebarDropRule.Tree(roots: Array(tree.roots.dropFirst()), expanded: tree.expanded, pinnedProject: pinned)
        let expected = SidebarDrop(parent: nil, index: 0, landing: .pinned(before: nil), pill: nil, conversion: .pinned)
        #expect(drop(.tab(o0), nil, 0, in: noPinned) == expected)
        #expect(drop(.pane(UUID(), canSeparate: true), nil, 0, in: noPinned) == expected)
        // A project there goes before the first project.
        #expect(drop(.project(next), nil, 0, in: noPinned)?.landing == .projects(parent: nil, before: outer))
    }

    /// Above the first row (the strip at the top of the sidebar), whatever
    /// AppKit proposes: the first pinned slot. A project has no drop there.
    @Test
    func above_the_rows_a_tab_goes_to_the_first_pinned_slot() {
        func above(_ payload: SidebarDragPayload, _ parent: SidebarItem?, _ index: Int) -> SidebarDrop? {
            SidebarDropRule.drop(payload, .init(parent: parent, index: index, pinZone: .aboveRows), in: tree)
        }
        let expected = SidebarDrop(parent: nil, index: 0, landing: .pinned(before: p0), pill: nil, conversion: .pinned)
        #expect(above(.tab(o0), nil, -1) == expected)
        #expect(above(.tab(o0), nil, 4) == expected)
        #expect(above(.tab(o0), .project(outer), -1) == expected)
        #expect(above(.pane(UUID(), canSeparate: true), nil, 0) == expected)
        #expect(above(.pane(UUID(), canSeparate: false), nil, 0) == nil)
        // The first pinned tab there changes nothing.
        #expect(above(.tab(p0), nil, 0) == nil)
        #expect(above(.project(next), nil, 0) == nil)
    }

    /// On the pinned rows, whatever AppKit proposes: a pinned slot. A
    /// pinned tab only moves, with its own image.
    @Test
    func on_the_pinned_rows_a_tab_goes_to_a_pinned_slot() {
        let p1 = UUID()
        let two = SidebarDropRule.Tree(roots: [tab(pinned, p1)] + tree.roots, expanded: tree.expanded, pinnedProject: pinned)
        func on(_ payload: SidebarDragPayload, _ parent: SidebarItem?, _ index: Int, upper: Bool = false) -> SidebarDrop? {
            SidebarDropRule.drop(payload, .init(parent: parent, index: index, upperHalf: upper, pinZone: .pinnedRows), in: two)
        }
        #expect(on(.tab(o0), nil, 1) == SidebarDrop(parent: nil, index: 1, landing: .pinned(before: p0), pill: nil, conversion: .pinned))
        // A proposal past the pinned rows: their end.
        #expect(on(.tab(o0), nil, 4)?.landing == .pinned(before: nil))
        #expect(on(.tab(o0), .project(outer), -1)?.landing == .pinned(before: p1))
        #expect(on(.tab(o0), .tab(projectID: pinned, tabID: p0), -1, upper: false)?.landing == .pinned(before: nil))
        #expect(on(.tab(p1), nil, 2) == SidebarDrop(parent: nil, index: 2, landing: .pinned(before: nil), pill: nil))
        #expect(on(.tab(p1), nil, 1) == nil)
        #expect(on(.pane(UUID(), canSeparate: true), nil, 0)?.conversion == .pinned)
        // A project keeps its own rule: before the first project.
        #expect(on(.project(next), nil, 0)?.landing == .projects(parent: nil, before: outer))
    }

    /// The zone: everything above the first row after the pinned rows, up
    /// to the top of the sidebar. y grows down; the first row starts at 10,
    /// the pinned rows end at 74.
    @Test
    func the_pin_zone_is_the_space_above_the_first_project() {
        func place(_ y: CGFloat, pinnedRowsBottom: CGFloat = 74) -> SidebarPinZone.Place {
            SidebarPinZone.place(y: y, firstRowTop: 10, pinnedRowsBottom: pinnedRowsBottom)
        }
        #expect(place(-200) == .aboveRows)
        #expect(place(9) == .aboveRows)
        #expect(place(10) == .pinnedRows)
        #expect(place(73) == .pinnedRows)
        #expect(place(74) == .outside)
        #expect(place(400) == .outside)
        // With no pinned rows, only the space above the first row.
        #expect(place(9, pinnedRowsBottom: 10) == .aboveRows)
        #expect(place(10, pinnedRowsBottom: 10) == .outside)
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
            drop(.project(next), .project(outer), index, in: long)
        }
        // The first tab row: after the tabs. Near the header: before Outer.
        #expect(at(1)?.landing == .projects(parent: outer, before: nil))
        #expect(at(2)?.landing == .projects(parent: nil, before: outer))
        #expect(at(4)?.landing == .projects(parent: outer, before: nil))
    }

    @Test
    func the_scratch_zone_starts_half_a_row_below_the_projects() {
        /// y grows down; the rows of the projects end at 100, a row is 28.
        func depth(_ y: CGFloat) -> CGFloat {
            SidebarScratchZone.depth(y: y, below: 100, rowHeight: 28)
        }
        // Above the bottom of the projects, and in the half row below it.
        #expect(!SidebarScratchZone.contains(depth(80)))
        #expect(!SidebarScratchZone.contains(depth(113)))
        // At the line and below it.
        #expect(SidebarScratchZone.contains(depth(114)))
        #expect(SidebarScratchZone.contains(depth(400)))
        // The same at another row height: the rule counts rows.
        #expect(SidebarScratchZone.depth(y: 120, below: 100, rowHeight: 40) == 0.5)
        #expect(SidebarScratchZone.depth(y: 50, below: 100, rowHeight: 0) == -.infinity)
    }

    @Test
    func above_the_zone_a_tab_goes_to_the_last_project() {
        // AppKit's slot among the scratch rows, the empty space below the
        // rows, and a drop on a scratch row: all go to the end of Next.
        #expect(drop(.tab(o0), nil, 3, below: 0.25)?.landing == .tabs(project: next, before: nil))
        #expect(drop(.tab(o0), nil, 4, below: 0.25)?.landing == .tabs(project: next, before: nil))
        #expect(drop(.tab(o0), nil, -1, below: 0.25)?.landing == .tabs(project: next, before: nil))
        #expect(drop(.tab(o0), .tab(projectID: scratch, tabID: x0), -1, upper: true, below: 0.25)?.landing
            == .tabs(project: next, before: nil))
        // A scratch tab there leaves the scratch rows.
        #expect(drop(.tab(x0), nil, 3, below: 0.25)?.landing == .tabs(project: next, before: nil))
    }

    @Test
    func in_the_zone_a_tab_or_a_pane_goes_to_the_scratch_rows() {
        // Whatever level AppKit proposes below the rows.
        let noScratch = SidebarDropRule.Tree(roots: Array(tree.roots.dropLast()), expanded: tree.expanded, pinnedProject: pinned)
        let expected = SidebarDrop(parent: nil, index: 3, landing: .scratch(before: nil), pill: nil, conversion: .scratch)
        #expect(drop(.tab(o0), nil, 3, below: 0.5, in: noScratch) == expected)
        #expect(drop(.tab(o0), .project(next), 1, below: 2, in: noScratch) == expected)
        #expect(drop(.tab(o0), .project(deep), 2, below: 2, in: noScratch) == expected)
        #expect(drop(.tab(o0), nil, -1, below: 2, in: noScratch) == expected)
        #expect(drop(.tab(p0), nil, 3, below: 2, in: noScratch)?.landing == .scratch(before: nil))
        #expect(drop(.pane(UUID(), canSeparate: true), nil, 3, below: 2, in: noScratch)?.conversion == .scratch)
        #expect(drop(.pane(UUID(), canSeparate: false), nil, 3, below: 2, in: noScratch) == nil)
        // The tab of the last project too: it leaves its project.
        #expect(drop(.tab(n0), nil, 3, below: 2, in: noScratch)?.landing == .scratch(before: nil))
        // With scratch rows: the first half row of the zone is the slot
        // before X0, then AppKit's slots, and a drop on X0 beside it.
        #expect(drop(.tab(o0), nil, 4, below: 0.75)?.landing == .scratch(before: x0))
        #expect(drop(.tab(o0), nil, 4, below: 1.25)?.landing == .scratch(before: nil))
        #expect(drop(.tab(o0), .tab(projectID: scratch, tabID: x0), -1, upper: false, below: 1.25)?.landing == .scratch(before: nil))
        // A project ignores the zone.
        #expect(drop(.project(deep), nil, 4, below: 2)?.landing == .projects(parent: nil, before: nil))
    }

    @Test
    func a_scratch_tab_in_the_zone_is_a_move_and_converts_nothing() {
        let x1 = UUID()
        let two = SidebarDropRule.Tree(roots: tree.roots + [tab(scratch, x1)], expanded: tree.expanded, pinnedProject: pinned)
        #expect(drop(.tab(x1), nil, 3, below: 0.75, in: two) == SidebarDrop(
            parent: nil,
            index: 3,
            landing: .scratch(before: x0),
            pill: nil,
            conversion: nil
        ))
        // Next to its own row: no drop.
        #expect(drop(.tab(x1), nil, 5, below: 2.5, in: two) == nil)
        #expect(drop(.tab(x0), nil, 3, below: 0.75, in: two) == nil)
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
                    for below: CGFloat in [-1, 0.25, 0.75, 2] {
                        guard let first = drop(payload, parent, index, below: below) else { continue }
                        #expect(
                            drop(payload, first.parent, first.index, below: below) == first,
                            "\(payload) \(String(describing: parent)) \(index) \(below)"
                        )
                        // A pill only for a drop into a project of the tree.
                        switch first.landing {
                        case .pinned,
                             .scratch: #expect(first.pill == nil)
                        case let .tabs(project, _): #expect(first.pill == project)
                        case let .projects(parent, _): #expect(first.pill == parent)
                        }
                    }
                }
            }
        }
    }
}
