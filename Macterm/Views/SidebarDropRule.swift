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
    /// Among the tabs of a project: a project of the tree, or the project of
    /// the scratch rows.
    case tabs(project: UUID, before: UUID?)
    /// Among the projects inside `parent` (nil: the top level).
    case projects(parent: UUID?, before: UUID?)
}

/// One drop as the outline view shows it and as the sidebar performs it.
struct SidebarDrop: Equatable {
    /// The item and the child index that the outline view gets
    /// (`setDropItem`): a line at `index` in `parent`, or the drop pill on
    /// `parent` for the index -1.
    let parent: SidebarItem?
    let index: Int
    let landing: SidebarDropLanding
    /// The project whose row shows the drop pill: the project that takes
    /// the drop. Nil for the pinned and the scratch rows, which have no row
    /// of their project.
    let pill: UUID?
}

/// The one rule of a drop on the sidebar's outline view (design 016 §2).
/// The validation and the drop both call it, so the line, the pill and the
/// landing come from one proposal. It returns nil for a drop that would
/// change nothing: then there is no line, no pill and no drop.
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

    /// The drop for AppKit's proposal: `parent` and `index` as
    /// `validateDrop` gets them, and `upperHalf` true when the pointer is
    /// on the upper half of the row of `parent`.
    static func drop(
        _ payload: SidebarDragPayload,
        parent: SidebarItem?,
        index: Int,
        upperHalf: Bool,
        in tree: Tree
    ) -> SidebarDrop? {
        // AppKit's exit of a drag (design 015).
        guard index >= -1 else { return nil }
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

    // MARK: A drop on a project row

    private static func onto(_ payload: SidebarDragPayload, project: UUID, in tree: Tree) -> SidebarDrop? {
        let landing: SidebarDropLanding
        switch payload {
        case let .tab(tab):
            // A tab of this project stays where it is.
            guard tree.place(of: .tab(projectID: project, tabID: tab)) == nil else { return nil }
            landing = .tabs(project: project, before: nil)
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
        return SidebarDrop(parent: .project(project), index: -1, landing: landing, pill: project)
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
                pill: id
            )
        case .tab?:
            return nil
        case nil:
            let top = tree.top
            let pinned = tree.pinnedCount
            let projects = tree.projectCount
            let scratchStart = pinned + projects
            if pinned > 0, index <= pinned {
                result = SidebarDrop(parent: nil, index: index, landing: .pinned(before: tabID(top, index, below: pinned)), pill: nil)
            } else if scratchStart < top.count, index >= scratchStart, case let .tab(scratch, _) = top[scratchStart] {
                result = SidebarDrop(
                    parent: nil,
                    index: index,
                    landing: .tabs(project: scratch, before: tabID(top, index, below: top.count)),
                    pill: nil
                )
            } else {
                // The top level takes no tab. Below a project, the tab goes to
                // the end of the last open project at the bottom of its rows:
                // the rows just above the line.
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
