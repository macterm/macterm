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

    /// Move to Project: move `item`, a project or a tab, to `target`, and
    /// open `target` and the projects above it in `window`. Returns false
    /// when the move cannot happen (a project into itself or into a project
    /// inside it, a tab into its own project).
    @discardableResult
    func moveItem(_ item: SidebarItem, to target: Project, store: ProjectStore, in window: WindowState?) -> Bool {
        switch item {
        case let .project(id):
            return moveProject(id, into: target.id, store: store, in: window)
        case let .tab(projectID, tabID):
            guard projectID != target.id else { return false }
            moveTab(tabID, from: projectID, to: target.id, destPath: target.path)
            window?.expandedRows.formUnion([target.id] + SidebarTree.parentsToOpen(for: target.id, in: store))
            return true
        }
    }

    /// The items that a command acts on (design 013 §2.1): Remove, and Move
    /// to Project for one item. While the palette is up, the items that it
    /// recorded when it opened (`WindowState.paletteTarget`): the palette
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

    /// The tabs that Close Tab closes: the target when it holds tabs only.
    func closeTabTarget(store: ProjectStore) -> [SidebarItem] {
        let items = commandTarget(store: store)
        return items.allSatisfy(\.isTab) ? items : []
    }

    /// The projects that Remove Project removes: the target when it holds
    /// projects only. For one tab, its project, as Remove Current Project
    /// did from a tab. A mixed set is neither command's: the sidebar's bulk
    /// menu removes it.
    func removeProjectTarget(store: ProjectStore) -> [SidebarItem] {
        let items = commandTarget(store: store)
        if !items.contains(where: \.isTab) { return items }
        if items.count == 1, case let .tab(projectID, _) = items[0], itemExists(.project(projectID), store: store) {
            return [.project(projectID)]
        }
        return []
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

    /// The item that Move to Project moves from the palette and the menu
    /// bar: the target (`commandTarget(store:)`) when it is one item. A move
    /// of more than one item is issue B of design 013.
    func moveToProjectItem(store: ProjectStore) -> SidebarItem? {
        let items = commandTarget(store: store)
        return items.count == 1 ? items.first : nil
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
