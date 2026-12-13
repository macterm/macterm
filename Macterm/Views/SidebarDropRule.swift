import Foundation

/// What a drag over the sidebar's outline view carries.
enum SidebarDragPayload: Equatable {
    /// A tab row of a project, a pinned row or a scratch row.
    case tab(UUID)
    /// A project row.
    case project(UUID)
    /// A pane from the tab area. `canSeparate` is false for the only pane
    /// of its tab: a drop of it changes nothing (`AppState.separatePane`).
    case pane(UUID, canSeparate: Bool)
}

/// Where a drop puts the dragged row. Each place names the row that comes
/// after it (nil: the end), not an index: a model change in a held drag
/// does not move the place.
enum SidebarDropLanding: Equatable {
    /// Among the pinned rows.
    case pinned(before: UUID?)
    /// Among the tabs of a project of the tree.
    case tabs(project: UUID, before: UUID?)
    /// Among the scratch rows: the tabs of the hidden scratch project, which
    /// the drop makes when it does not exist yet.
    case scratch(before: UUID?)
    /// Among the projects inside `parent` (nil: the top level).
    case projects(parent: UUID?, before: UUID?)
}

/// One drop as the outline view shows it and as the sidebar performs it.
struct SidebarDrop: Equatable {
    /// The item and the child index that the outline view gets
    /// (`setDropItem`): the gap at `index` in `parent`, or the drop pill on
    /// `parent` for the index -1.
    let parent: SidebarItem?
    let index: Int
    let landing: SidebarDropLanding
    /// The project whose row shows the drop pill: the project that takes
    /// the drop. Nil for the pinned and the scratch rows, which have no row
    /// of their project.
    let pill: UUID?
    /// What the drop makes of a tab or a pane of another place: a pinned
    /// tab, a scratch tab, or a tab of a project. The dragged image then
    /// shows it (`SidebarRowDragImage`). Nil for a move in its own place.
    var conversion: SidebarDragConversion?
}

/// What a drop on the sidebar's outline view makes of a tab of another
/// place (Ethan, issues 0731, 0732 and 0933).
enum SidebarDragConversion: Equatable {
    case pinned
    case scratch
    /// A pinned tab or a scratch tab that goes into a project: the
    /// counterpart of `pinned` and `scratch`.
    case projectTab(fromPinned: Bool)

    /// The conversion of a tab at `moving` that goes into a project. Only
    /// the pinned and the scratch tabs are at the top level. Nil for a tab
    /// of a project and for a pane.
    static func intoProject(moving: (parent: SidebarItem?, index: Int)?, in tree: SidebarDropRule.Tree) -> Self? {
        guard let moving, moving.parent == nil else { return nil }
        return .projectTab(fromPinned: moving.index < tree.pinnedCount)
    }
}

/// The pin zone (Ethan, issue 0732): a tab or a pane that the pointer drags
/// above the first project row goes to the pinned rows. That is the pinned
/// rows, the space above the first row, and the strip at the top of the
/// sidebar up to its top edge (`SidebarOutlineScrollView`). The top edge of
/// the first project row is AppKit's slot before that project, which is
/// the last pinned slot too. The zone needs no distance, as the scratch
/// zone does: the top level takes no tab, so no place above the first
/// project has another meaning.
enum SidebarPinZone {
    enum Place: Equatable {
        /// Above the first row: the first pinned slot.
        case aboveRows
        /// On the pinned rows: AppKit's slot among them.
        case pinnedRows
        /// From the top of the first row after the pinned rows down.
        case outside
    }

    /// Where `y` is. The y axis goes down, as in the outline view.
    /// `firstRowTop` is the top of the first row, and `pinnedRowsBottom`
    /// the top of the first row after the pinned rows.
    static func place(y: CGFloat, firstRowTop: CGFloat, pinnedRowsBottom: CGFloat) -> Place {
        if y < firstRowTop { return .aboveRows }
        if y < pinnedRowsBottom { return .pinnedRows }
        return .outside
    }
}

/// The scratch zone (Ethan, issue 0731): a tab or a pane that the pointer
/// drags below the rows of the projects by more than `start` rows goes to
/// the scratch rows. Above that line it goes to the end of the last
/// project. The rule counts rows, not points or a part of the window, so
/// it is the same at every window size.
///
/// Half a row: the slot after the last row of the projects is AppKit's
/// nearest gap, so it already takes the pointer from the middle of that
/// row to half a row below it. The zone starts where that slot ends. With
/// scratch rows, the zone starts at the middle of the first scratch row.
enum SidebarScratchZone {
    /// Where the zone starts, in rows below the bottom of the rows of the
    /// projects.
    static let start: CGFloat = 0.5
    /// Where the first slot of the zone ends: the slot before the first
    /// scratch row. AppKit gives that slot's own gap to the last project.
    static let firstSlotEnd: CGFloat = 1

    /// How far `y` is below `bottom`, in rows of `rowHeight`. The y axis
    /// goes down, as in the outline view. Negative above `bottom`.
    static func depth(y: CGFloat, below bottom: CGFloat, rowHeight: CGFloat) -> CGFloat {
        guard rowHeight > 0 else { return -.infinity }
        return (y - bottom) / rowHeight
    }

    /// True for a pointer `depth` rows below the rows of the projects that
    /// is in the zone.
    static func contains(_ depth: CGFloat) -> Bool {
        depth >= start
    }
}

/// The one rule of a drop on the sidebar's outline view (design 016 §2).
/// The validation and the drop both call it, so the gap, the pill and the
/// landing come from one proposal. It returns nil for a drop that would
/// change nothing: then there is no gap, no pill and no drop.
///
/// The rule takes the proposal of AppKit (the item and the child index
/// under the pointer) and moves it to the nearest place that the dragged
/// row can take. A drop at the place that it returns gives the same place
/// again.
enum SidebarDropRule {
    /// The rows of the outline view as it shows them.
    struct Tree {
        let roots: [SidebarOutlineNode]
        let expanded: Set<UUID>
        /// The project of the pinned rows. The top-level tab rows of this
        /// project are the pinned rows; the others are the scratch rows.
        let pinnedProject: UUID?

        fileprivate var top: [SidebarItem] { roots.map(\.item) }

        /// The rows under `item` (nil: the top level).
        fileprivate func children(of item: SidebarItem?) -> [SidebarItem] {
            guard let item else { return top }
            return node(item)?.children.map(\.item) ?? []
        }

        fileprivate func node(_ item: SidebarItem) -> SidebarOutlineNode? {
            func find(_ nodes: [SidebarOutlineNode]) -> SidebarOutlineNode? {
                for node in nodes {
                    if node.item == item { return node }
                    if let found = find(node.children) { return found }
                }
                return nil
            }
            return find(roots)
        }

        /// The parent of `item` (nil inside: the top level) and its index
        /// there. Nil when the rows do not have `item`.
        fileprivate func place(of item: SidebarItem) -> (parent: SidebarItem?, index: Int)? {
            if let index = top.firstIndex(of: item) { return (nil, index) }
            func find(_ nodes: [SidebarOutlineNode]) -> (SidebarItem?, Int)? {
                for node in nodes {
                    if let index = node.children.firstIndex(where: { $0.item == item }) { return (node.item, index) }
                    if let found = find(node.children) { return found }
                }
                return nil
            }
            return find(roots)
        }

        fileprivate func tabs(of project: UUID) -> [UUID] {
            children(of: .project(project)).compactMap { if case let .tab(_, tab) = $0 { tab } else { nil } }
        }

        fileprivate func projects(in parent: UUID?) -> [UUID] {
            children(of: parent.map { .project($0) }).compactMap { if case let .project(id) = $0 { id } else { nil } }
        }

        fileprivate var pinnedCount: Int {
            top.prefix { if case let .tab(project, _) = $0 { project == pinnedProject } else { false } }.count
        }

        fileprivate var projectCount: Int {
            top.count(where: { if case .project = $0 { true } else { false } })
        }

        /// The index of the first scratch row at the top level: the rows
        /// after the pinned rows and the projects.
        fileprivate var scratchStart: Int {
            pinnedCount + projectCount
        }

        /// True when `inner` is `outer` or a project inside it.
        fileprivate func isWithin(_ inner: UUID, _ outer: UUID) -> Bool {
            var current: SidebarItem? = .project(inner)
            while let item = current {
                if item == .project(outer) { return true }
                current = place(of: item)?.parent
            }
            return false
        }
    }

    /// AppKit's proposal and the place of the pointer.
    struct Proposal {
        /// The item and the child index as `validateDrop` gets them.
        let parent: SidebarItem?
        let index: Int
        /// True when the pointer is on the upper half of the row of `parent`.
        var upperHalf = false
        /// How far the pointer is below the rows of the projects, in rows
        /// (`SidebarScratchZone.depth`).
        var belowProjects: CGFloat = -1
        /// Where the pointer is for the pin zone (`SidebarPinZone.place`).
        var pinZone: SidebarPinZone.Place = .outside
        /// True when the pointer is below the last row. AppKit then
        /// proposes the top level at the child index 0, the first slot, and
        /// a project went to the top of the projects (issue 0979). The rule
        /// reads it as the empty space below the rows: the end.
        var belowRows = false
    }

    /// The drop for AppKit's proposal.
    static func drop(_ payload: SidebarDragPayload, _ proposal: Proposal, in tree: Tree) -> SidebarDrop? {
        var proposal = proposal
        if proposal.belowRows, proposal.index >= 0 {
            proposal = Proposal(parent: nil, index: -1, belowProjects: proposal.belowProjects, pinZone: proposal.pinZone)
        }
        let parent = proposal.parent, index = proposal.index, upperHalf = proposal.upperHalf
        // AppKit's exit of a drag (design 015).
        guard index >= -1 else { return nil }
        if SidebarScratchZone.contains(proposal.belowProjects) {
            switch payload {
            case let .tab(tab):
                return scratchSlot(tab: tab, proposal, in: tree)
            case let .pane(_, canSeparate):
                guard canSeparate else { return nil }
                return scratchSlot(tab: nil, proposal, in: tree)
            case .project:
                break
            }
        }
        if proposal.pinZone != .outside {
            switch payload {
            case let .tab(tab):
                return pinnedSlot(tab: tab, proposal, in: tree)
            case let .pane(_, canSeparate):
                guard canSeparate else { return nil }
                return pinnedSlot(tab: nil, proposal, in: tree)
            case .project:
                // A project has no slot above the first project.
                if proposal.pinZone == .aboveRows { return nil }
            }
        }
        if index == -1 {
            switch parent {
            case nil:
                // On the empty space below the rows: the end of the top level.
                return slot(payload, parent: nil, index: tree.top.count, in: tree)
            case .tab?:
                // On a tab row: the slot beside it, on the side of the pointer.
                guard let parent, let place = tree.place(of: parent) else { return nil }
                return slot(payload, parent: place.parent, index: place.index + (upperHalf ? 0 : 1), in: tree)
            case let .project(id)?:
                return onto(payload, project: id, in: tree)
            }
        }
        return slot(payload, parent: parent, index: index, in: tree)
    }

    // MARK: A drop in the pin zone

    /// A tab (nil: a pane) in the pin zone: a slot among the pinned rows,
    /// whatever AppKit proposes. Above the first row, the first slot.
    private static func pinnedSlot(tab: UUID?, _ proposal: Proposal, in tree: Tree) -> SidebarDrop? {
        let pinned = tree.pinnedCount
        var slot = 0
        if proposal.pinZone == .pinnedRows {
            switch proposal.parent {
            case nil where proposal.index >= 0:
                slot = min(proposal.index, pinned)
            case let .tab(_, id)? where proposal.index == -1:
                if let place = tree.place(of: tabItem(id, in: tree)), place.parent == nil {
                    slot = min(place.index + (proposal.upperHalf ? 0 : 1), pinned)
                }
            default:
                break
            }
        }
        var conversion: SidebarDragConversion? = .pinned
        if let tab, let place = tree.place(of: tabItem(tab, in: tree)), place.parent == nil, place.index < pinned {
            // A pinned row: a drop next to its own row changes nothing.
            if slot == place.index || slot == place.index + 1 { return nil }
            conversion = nil
        }
        return SidebarDrop(
            parent: nil,
            index: slot,
            landing: .pinned(before: tabID(tree.top, slot, below: pinned)),
            pill: nil,
            conversion: conversion
        )
    }

    // MARK: A drop in the scratch zone

    /// A tab (nil: a pane) in the scratch zone: a slot among the scratch
    /// rows, whatever level AppKit proposes. In the first half row of the
    /// zone, the slot before the first scratch row: AppKit gives that slot's
    /// gap to the last project, and without this no drop could take it.
    private static func scratchSlot(tab: UUID?, _ proposal: Proposal, in tree: Tree) -> SidebarDrop? {
        let top = tree.top
        let start = tree.scratchStart
        var slot = top.count
        switch proposal.parent {
        case nil where proposal.index >= 0:
            slot = proposal.index
        case let .tab(_, id)? where proposal.index == -1:
            if let place = tree.place(of: tabItem(id, in: tree)), place.parent == nil {
                slot = place.index + (proposal.upperHalf ? 0 : 1)
            }
        default:
            break
        }
        slot = proposal.belowProjects < SidebarScratchZone.firstSlotEnd ? start : min(max(slot, start), top.count)
        var conversion: SidebarDragConversion? = .scratch
        if let tab, let place = tree.place(of: tabItem(tab, in: tree)), place.parent == nil, place.index >= start {
            // A scratch row: a drop next to its own row changes nothing.
            if slot == place.index || slot == place.index + 1 { return nil }
            conversion = nil
        }
        return SidebarDrop(
            parent: nil,
            index: slot,
            landing: .scratch(before: tabID(top, slot, below: top.count)),
            pill: nil,
            conversion: conversion
        )
    }

    // MARK: A drop on a project row

    private static func onto(_ payload: SidebarDragPayload, project: UUID, in tree: Tree) -> SidebarDrop? {
        let landing: SidebarDropLanding
        var conversion: SidebarDragConversion?
        switch payload {
        case let .tab(tab):
            // A tab of this project stays where it is.
            guard tree.place(of: .tab(projectID: project, tabID: tab)) == nil else { return nil }
            landing = .tabs(project: project, before: nil)
            conversion = SidebarDragConversion.intoProject(moving: tree.place(of: tabItem(tab, in: tree)), in: tree)
        case let .pane(_, canSeparate):
            guard canSeparate else { return nil }
            landing = .tabs(project: project, before: nil)
        case let .project(dragged):
            // Not into itself or a project inside it, and not into its parent
            // again (`SidebarTree.accepts`).
            guard !tree.isWithin(project, dragged),
                  tree.place(of: .project(dragged))?.parent != .project(project)
            else { return nil }
            landing = .projects(parent: project, before: nil)
        }
        return SidebarDrop(parent: .project(project), index: -1, landing: landing, pill: project, conversion: conversion)
    }

    // MARK: A drop between rows

    private static func slot(_ payload: SidebarDragPayload, parent: SidebarItem?, index: Int, in tree: Tree) -> SidebarDrop? {
        switch payload {
        case let .tab(tab):
            tabSlot(moving: tree.place(of: tabItem(tab, in: tree)), parent: parent, index: index, in: tree)
        case let .pane(_, canSeparate):
            canSeparate ? tabSlot(moving: nil, parent: parent, index: index, in: tree) : nil
        case let .project(project):
            projectSlot(project, parent: parent, index: index, in: tree)
        }
    }

    /// The row of the tab `tab`, with the project that the rows give it.
    private static func tabItem(_ tab: UUID, in tree: Tree) -> SidebarItem {
        func find(_ nodes: [SidebarOutlineNode]) -> SidebarItem? {
            for node in nodes {
                if case let .tab(_, id) = node.item, id == tab { return node.item }
                if let found = find(node.children) { return found }
            }
            return nil
        }
        return find(tree.roots) ?? .tab(projectID: UUID(), tabID: tab)
    }

    /// A tab or a pane between rows. `moving` is the place of the dragged
    /// row; a drop next to it changes nothing.
    private static func tabSlot(
        moving: (parent: SidebarItem?, index: Int)?,
        parent: SidebarItem?,
        index: Int,
        in tree: Tree
    ) -> SidebarDrop? {
        let result: SidebarDrop
        switch parent {
        case let .project(id)?:
            // A tab goes before the projects inside its project.
            let tabs = tree.tabs(of: id)
            let slot = min(index, tabs.count)
            result = SidebarDrop(
                parent: .project(id),
                index: slot,
                landing: .tabs(project: id, before: slot < tabs.count ? tabs[slot] : nil),
                pill: id,
                conversion: SidebarDragConversion.intoProject(moving: moving, in: tree)
            )
        case .tab?:
            return nil
        case nil:
            let top = tree.top
            let pinned = tree.pinnedCount
            if index <= pinned {
                // The top edge of the first project is the last pinned slot
                // (`SidebarPinZone`). With no pinned rows, that is the slot
                // before the first row.
                let isPinned = moving.map { $0.parent == nil && $0.index < pinned } ?? false
                result = SidebarDrop(
                    parent: nil,
                    index: index,
                    landing: .pinned(before: tabID(top, index, below: pinned)),
                    pill: nil,
                    conversion: isPinned ? nil : .pinned
                )
            } else {
                // The top level takes no tab. Below a project, the tab goes to
                // the end of the last open project at the bottom of its rows:
                // the rows just above the gap. Above the scratch zone, a slot
                // among the scratch rows is the slot after the last project.
                let index = min(index, tree.scratchStart)
                guard index > pinned, index - 1 < top.count, case var .project(last) = top[index - 1] else { return nil }
                guard tree.expanded.contains(last) else { return nil }
                while let inner = tree.projects(in: last).last, tree.expanded.contains(inner) {
                    last = inner
                }
                guard tree.projects(in: last).isEmpty else { return nil }
                return tabSlot(moving: moving, parent: .project(last), index: tree.tabs(of: last).count, in: tree)
            }
        }
        if let moving, moving.parent == result.parent, result.index == moving.index || result.index == moving.index + 1 {
            return nil
        }
        return result
    }

    /// The tab id of the top-level row at `index`, or nil at `end`.
    private static func tabID(_ top: [SidebarItem], _ index: Int, below end: Int) -> UUID? {
        guard index < end, case let .tab(_, id) = top[index] else { return nil }
        return id
    }

    /// A project between rows: always at a slot among projects.
    private static func projectSlot(_ project: UUID, parent: SidebarItem?, index: Int, in tree: Tree) -> SidebarDrop? {
        guard let place = tree.place(of: .project(project)) else { return nil }
        let result: SidebarDrop
        switch parent {
        case let .project(id)?:
            let tabCount = tree.tabs(of: id).count
            if index < tabCount, index > 1 {
                // On the tabs of a project: the nearer of the slot before the
                // project and the slot after its tabs. On the first tab row,
                // always the slot after the tabs.
                let toHeader = index + 1
                let toEnd = tabCount - index
                if toHeader < toEnd, let before = tree.place(of: .project(id)) {
                    return projectSlot(project, parent: before.parent, index: before.index, in: tree)
                }
            }
            guard !tree.isWithin(id, project) else { return nil }
            let slot = max(index, tabCount)
            let children = tree.projects(in: id)
            let position = slot - tabCount
            result = SidebarDrop(
                parent: .project(id),
                index: slot,
                landing: .projects(parent: id, before: position < children.count ? children[position] : nil),
                pill: id
            )
        case .tab?:
            return nil
        case nil:
            // No slot among the pinned rows or the scratch rows.
            let pinned = tree.pinnedCount
            let projects = tree.projects(in: nil)
            let slot = min(max(index, pinned), pinned + projects.count)
            let position = slot - pinned
            result = SidebarDrop(
                parent: nil,
                index: slot,
                landing: .projects(parent: nil, before: position < projects.count ? projects[position] : nil),
                pill: nil
            )
        }
        if place.parent == result.parent, result.index == place.index || result.index == place.index + 1 {
            return nil
        }
        return result
    }
}
