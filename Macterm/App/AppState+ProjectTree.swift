import Foundation

/// Moves in the tree of projects and tabs (design 013) that the sidebar
/// menu and the commands both make. `ProjectStore` holds the tree; this adds
/// what a window shows: the rows that open so that the moved project shows.
extension AppState {
    /// Move the project `id` into `target`, and open `target` and the
    /// projects above it in `window`. Returns false when the store refuses
    /// the move (a project into itself or into a project inside it).
    @discardableResult
    func moveProject(_ id: UUID, into target: UUID, store: ProjectStore, in window: WindowState?) -> Bool {
        guard store.move(id, into: target) else { return false }
        window?.expandedRows.formUnion([target] + SidebarTree.parentsToOpen(for: target, in: store))
        return true
    }

    /// The one move of a node (design 013 §2.3): move `item`, a project or
    /// a tab, to the project `destination`, and open `destination` and the
    /// projects above it in `window`. The node goes to the end of the
    /// children of `destination`. Move to Project, Pin Tab and Move to
    /// Scratch Tabs all call it: a pin is a tab move to the hidden Pinned
    /// project (`moveTab` keeps its record), a move to Scratch Tabs a tab
    /// move to that hidden project. Only a tab moves to a hidden project.
    /// Returns false when the move cannot happen (a project into itself or
    /// into a project inside it, a tab into its own project).
    @discardableResult
    func moveNode(_ item: SidebarItem, to destination: UUID, store: ProjectStore, in window: WindowState?) -> Bool {
        switch item {
        case let .project(id):
            guard store.row(destination) != nil else { return false }
            return moveProject(id, into: destination, store: store, in: window)
        case let .tab(projectID, tabID):
            guard projectID != destination else { return false }
            moveTab(tabID, from: projectID, to: destination)
            if store.row(destination) != nil {
                window?.expandedRows.formUnion([destination] + SidebarTree.parentsToOpen(for: destination, in: store))
            }
            return true
        }
    }

    /// Move to Project for a set of nodes (design 013 §2.3): the nodes that
    /// move (`SidebarTree.movingNodes`, so a node inside a moving project
    /// goes with it) each go to the end of `destination`, in the order of
    /// the sidebar rows. Returns false when no node moved.
    @discardableResult
    func moveNodes(_ items: [SidebarItem], to destination: UUID, store: ProjectStore, in window: WindowState?) -> Bool {
        var moved = false
        for item in SidebarTree.movingNodes(items, in: store) {
            moved = moveNode(item, to: destination, store: store, in: window) || moved
        }
        return moved
    }

    /// The items that a command acts on (design 013 §2.1): Remove, Move to
    /// Project, Rename, Move Up and Move Down. While the palette is up, the
    /// items that it recorded when it opened (`WindowState.paletteTarget`): the palette
    /// takes the focus from the sidebar, so the focus at that moment cannot
    /// choose. Otherwise the items that the key window gives now
    /// (`liveCommandTarget(in:)`). Only items that still exist, in the
    /// order of the sidebar rows. The rows of Pinned and Scratch Tabs are
    /// not items.
    func commandTarget(store: ProjectStore) -> [SidebarItem] {
        let items = if let window = keyWindow {
            window.isCommandPaletteVisible
                ? window.paletteTarget ?? liveCommandTarget(in: window)
                : liveCommandTarget(in: window)
        } else {
            shownItem(in: nil).map { [$0] } ?? []
        }
        return items.filter { itemExists($0, store: store) }
    }

    /// The rows of `window` now: the rows of its sidebar selection that the
    /// sidebar shows, when they are more than one and the sidebar shows,
    /// else the row that the window shows. A key or a click in a pane
    /// collapses a selection of more rows to the shown row
    /// (`collapseSidebarSelection(in:)`), so the rows that the sidebar
    /// highlights are the rows that a command acts on.
    func liveCommandTarget(in window: WindowState) -> [SidebarItem] {
        let order = window.sidebar.orderedItems
        let rows = order.filter(window.sidebar.selection.contains)
        if rows.count > 1, window.sidebarVisible { return rows }
        return shownItem(in: window).map { [$0] } ?? []
    }

    /// The user typed or clicked in a pane of `window`: a selection of more
    /// sidebar rows is no longer the command target, so it collapses to the
    /// row that the window shows. A focus that code gives back (after the
    /// palette or a dialog closes) keeps the selection.
    func collapseSidebarSelection(in window: WindowState) {
        guard window.sidebar.selection.count > 1 else { return }
        window.sidebar.selection = shownItem(in: window).map { [$0] } ?? []
    }

    /// The item that `window` shows: the tab that it selects
    /// (`selectedTab(for:in:)`), else the active project, on its project
    /// screen (a click on its sidebar row) or with no tab.
    private func shownItem(in window: WindowState?) -> SidebarItem? {
        guard let projectID = activeProjectID else { return nil }
        let tab = window.map { selectedTab(for: projectID, in: $0) } ?? model.activeTab(of: projectID)
        if let tab { return .tab(projectID: projectID, tabID: tab.id) }
        return .project(projectID)
    }

    /// A tab that is open in its project (an unloaded pinned row has
    /// nothing to close), or a project row of the tree (Pinned and Scratch
    /// Tabs are not removable).
    private func itemExists(_ item: SidebarItem, store: ProjectStore) -> Bool {
        switch item {
        case let .project(id): store.row(id) != nil && model.project(id).map { $0.removable && $0.isTreeProject } == true
        case let .tab(projectID, tabID): model.tabs(of: projectID).contains { $0.id == tabID }
        }
    }

    /// The name of `item` as its sidebar row says it: the tab's title, or
    /// the project's path of names (`SidebarTree.pathName`).
    func displayName(of item: SidebarItem, store: ProjectStore) -> String? {
        switch item {
        case let .project(id):
            store.row(id).map { SidebarTree.pathName(of: $0, in: store) }
        case let .tab(projectID, tabID):
            model.tabs(of: projectID).first { $0.id == tabID }?.sidebarTitle
        }
    }

    // MARK: - The actions of each kind of node

    /// The tabs that the tab actions act on (Close Tab, Rename Tab, Move Tab
    /// Up, Move Tab Down): the target when it holds tabs only (Ethan,
    /// ui-review 0673).
    func tabTarget(store: ProjectStore) -> [SidebarItem] {
        let items = commandTarget(store: store)
        return items.allSatisfy(\.isTab) ? items : []
    }

    /// The projects that the project actions act on (Remove Project, Rename
    /// Project, Move Project Up, Move Project Down, Move Project into
    /// Project): the target when it holds projects only, or the project of a
    /// target of one tab (Ethan, ui-review 0673: a tab offers its project's
    /// actions too). A tab of Pinned or Scratch Tabs has no project of the
    /// tree, so none. A mixed set has neither kind: the sidebar's bulk menu
    /// removes it, and Move Tab to Project moves it.
    func projectTarget(store: ProjectStore) -> [SidebarItem] {
        projectNodes(of: commandTarget(store: store), store: store)
    }

    /// The projects that the project actions act on for `items`: `items`
    /// when it holds projects only, or the project of one tab when that
    /// project is a row of the tree. The palette gives it the command
    /// target (`projectTarget`), the sidebar's menu the rows it opens on
    /// (`SidebarMenu`).
    func projectNodes(of items: [SidebarItem], store: ProjectStore) -> [SidebarItem] {
        if !items.contains(where: \.isTab) { return items }
        if items.count == 1, case let .tab(projectID, _) = items[0], itemExists(.project(projectID), store: store) {
            return [.project(projectID)]
        }
        return []
    }

    /// The nodes that Move Tab to Project moves: the target when it holds a
    /// tab (a set of tabs, or a set of tabs and projects, design 013 §2.6)
    /// and some project can take all of it (`SidebarTree.moveDestinations`).
    /// Otherwise none, and the command hides.
    func moveToProjectTarget(store: ProjectStore) -> [SidebarItem] {
        let items = commandTarget(store: store)
        guard items.contains(where: \.isTab) else { return [] }
        return SidebarTree.moveDestinations(for: items, in: store).isEmpty ? [] : items
    }

    /// The projects that Move Project into Project moves (`projectTarget`),
    /// when some project can take all of them.
    func moveProjectToProjectTarget(store: ProjectStore) -> [SidebarItem] {
        let items = projectTarget(store: store)
        return SidebarTree.moveDestinations(for: items, in: store).isEmpty ? [] : items
    }

    /// The one node of the target, or nil when the target holds more than
    /// one node or none. Pin Tab and the other actions of one node act on
    /// it (design 013 §2.6).
    func singleTarget(store: ProjectStore) -> SidebarItem? {
        let items = commandTarget(store: store)
        return items.count == 1 ? items.first : nil
    }

    // MARK: - Move Up and Move Down

    /// The ids in the order of the list that the nodes of `items` move in,
    /// when Move Up and Move Down can move them: the nodes are of one kind
    /// and have one parent (design 013 §2). Tabs of Pinned move among the
    /// pinned records, as the sidebar shows them.
    private func siblingOrder(of items: [SidebarItem], store: ProjectStore) -> (ids: [UUID], moving: [UUID])? {
        guard let first = items.first else { return nil }
        switch first {
        case let .tab(projectID, _):
            var moving: [UUID] = []
            for item in items {
                guard case let .tab(owner, tabID) = item, owner == projectID else { return nil }
                moving.append(tabID)
            }
            let pinned = moving.allSatisfy { pinnedRecord($0) != nil }
            let ids = pinned ? pinnedRecords.map(\.id) : model.tabs(of: projectID).map(\.id)
            return (ids, moving)
        case let .project(id):
            guard let parent = store.row(id).map(\.parent) else { return nil }
            var moving: [UUID] = []
            for item in items {
                guard case let .project(other) = item, store.row(other)?.parent == parent else { return nil }
                moving.append(other)
            }
            return (store.children(of: parent).map(\.id), moving)
        }
    }

    /// True when Move Up (`step` -1) or Move Down (+1) can move `items`
    /// (`tabTarget` or `projectTarget`): they share a list, and none is at
    /// the end it moves to. The palette hides the command and the menu
    /// disables it otherwise.
    func canMove(_ items: [SidebarItem], step: Int, store: ProjectStore) -> Bool {
        guard let order = siblingOrder(of: items, store: store) else { return false }
        let indices = order.moving.compactMap { order.ids.firstIndex(of: $0) }
        guard indices.count == order.moving.count, let first = indices.min(), let last = indices.max() else { return false }
        return step < 0 ? first > 0 : last < order.ids.count - 1
    }

    /// Move Up (`step` -1) or Move Down (+1): each node of `items` moves one
    /// place among its siblings. The node nearest to the end it moves to
    /// goes first, so that nodes next to each other keep their order.
    /// Selection and sessions stay. Nothing moves when one node is at that
    /// end already.
    func move(_ items: [SidebarItem], step: Int, store: ProjectStore) {
        guard canMove(items, step: step, store: store), let order = siblingOrder(of: items, store: store) else { return }
        let tabsProject: UUID? = if case let .tab(projectID, _) = items.first { projectID } else { nil }
        let moving = order.moving.sorted { a, b in
            let ia = order.ids.firstIndex(of: a) ?? 0, ib = order.ids.firstIndex(of: b) ?? 0
            return step < 0 ? ia < ib : ia > ib
        }
        for id in moving {
            if let tabsProject {
                moveTab(id, inProject: tabsProject, step: step)
            } else {
                store.moveAmongSiblings(id, by: step)
            }
        }
    }

    /// Move the tab `tabID` one place up or down in its list: the pinned
    /// records for a pinned tab, else the tabs of its project.
    private func moveTab(_ tabID: UUID, inProject projectID: UUID, step: Int) {
        let pinned = pinnedRecord(tabID) != nil
        let ids = pinned ? pinnedRecords.map(\.id) : model.tabs(of: projectID).map(\.id)
        guard let from = ids.firstIndex(of: tabID), ids.indices.contains(from + step) else { return }
        // A drop offset is in pre-removal space: one past the target slot
        // when the tab moves toward the end.
        let offset = step > 0 ? from + step + 1 : from + step
        if pinned {
            reorderPinnedTab(tabID, toIndex: offset)
        } else {
            reorderTab(tabID, inProject: projectID, toIndex: offset)
        }
    }

    /// New Project Inside: the folder panel, starting in the folder of
    /// `parent`. The new project is a child of `parent`. The new row,
    /// `parent` and the projects above it open in `window`, so that the new
    /// row shows.
    @discardableResult
    func newProject(inside parent: Project, store: ProjectStore, in window: WindowState?) -> Project? {
        guard let project = newProjectFromFolderPanel(store: store, inside: parent) else { return nil }
        window?.expandedRows.formUnion([project.id, parent.id] + SidebarTree.parentsToOpen(for: parent.id, in: store))
        return project
    }
}
