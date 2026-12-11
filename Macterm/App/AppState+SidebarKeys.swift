import AppKit

/// The actions of the sidebar's rows on one window: rename one row and
/// remove rows. The row menu, a double-click and the keys of the sidebar
/// (`SidebarKeyResponder`) use them.
extension AppState {
    /// Opens the rename field of a project row in the sidebar of `window`.
    func requestProjectRename(_ projectID: UUID, in window: WindowState) {
        window.sidebarVisible = true
        DispatchQueue.main.async { [weak self] in self?.renamingProjectID = projectID }
    }

    /// Opens the rename field of a tab row in the sidebar of `window`.
    func requestTabRename(_ tabID: UUID, in window: WindowState) {
        window.sidebarVisible = true
        DispatchQueue.main.async { [weak self] in self?.renamingTabID = tabID }
    }

    /// Removes sidebar rows of `window`, one row or a set, in the order of
    /// the rows: the one engine of Remove (`requestRemove`). It asks one
    /// question only when a process runs, and clears the removed rows from
    /// the selection. Right before the rows go, the sidebar selects and
    /// shows the row after them (`SidebarTree.rowAfterRemoval`), so that the
    /// model does not pick another tab and the sidebar keeps the keys.
    func requestRemove(_ items: Set<SidebarItem>, in window: WindowState, store: ProjectStore) {
        let order = window.sidebar.orderedItems
        let rows = items.sorted { (order.firstIndex(of: $0) ?? .max) < (order.firstIndex(of: $1) ?? .max) }
        requestRemove(rows, store: store) { [weak self, weak window] in
            guard let self, let window else { return }
            let projects = rows.compactMap { row -> UUID? in
                if case let .project(id) = row { return id }
                return nil
            }
            let removed = Set(projectsRemoved(with: projects, store: store))
            let selected = Set(rows)
            // A pinned tab only closes: its row stays.
            let next = SidebarTree.rowAfterRemoval(of: selected, in: window.sidebar.orderedItems) { row in
                switch row {
                case let .project(id): removed.contains(id)
                case let .tab(projectID, _):
                    projectID != pinnedProjectID && (selected.contains(row) || removed.contains(projectID))
                }
            }
            guard let next else { return }
            select(next, in: window, store: store)
        }
    }

    /// Selects `row` in the sidebar of `window` and shows it, as a click on
    /// the row does.
    private func select(_ row: SidebarItem, in window: WindowState, store: ProjectStore) {
        window.sidebar.selection = [row]
        switch row {
        case let .project(id):
            if let project = store.projects.first(where: { $0.id == id }) { showProjectScreen(project, in: window) }
        case let .tab(projectID, tabID):
            holdSidebarKeys(onTab: tabID, of: projectID, in: window)
            if let project = model.project(projectID) { showTab(tabID, of: project, in: window) }
        }
    }

    /// A tab that the user selects in the sidebar does not take the keys
    /// from it (issue 0820). Its pane shows, and the arrows, Return and
    /// Cmd-Delete still act on the rows (`FocusRestoration.keepSidebarKeys`).
    /// A tab that the window shows already holds nothing: the selection
    /// only follows the window (a new tab, Cmd-1), and its pane takes the
    /// keys.
    func holdSidebarKeys(onTab tabID: UUID, of projectID: UUID, in window: WindowState) {
        let shown = window.activeProjectID == projectID && !window.showsProjectScreen
            && selectedTab(for: projectID, in: window)?.id == tabID
        guard !shown, let paneID = model.tab(tabID)?.focusedPaneID, let nsWindow = nsWindow(for: window) else { return }
        FocusRestoration.keepSidebarKeys(over: paneID, in: nsWindow)
    }

    /// Ends the hold of `window`, unless it is on the pane of the one tab in
    /// `selection`.
    func endSidebarHold(unlessOn selection: Set<SidebarItem>, in window: WindowState) {
        guard let nsWindow = nsWindow(for: window) else { return }
        if selection.count == 1, case let .tab(_, tabID)? = selection.first,
           let paneID = model.tab(tabID)?.focusedPaneID,
           FocusRestoration.sidebarKeepsKeys(over: paneID, in: nsWindow)
        {
            return
        }
        FocusRestoration.terminalTookKeys(in: nsWindow)
    }

    /// Does what a key of the sidebar (`SidebarKey`) does to the selection
    /// of `window`.
    func perform(_ action: SidebarKey.Action, in window: WindowState, store: ProjectStore) {
        switch action {
        case let .rename(.project(id)): requestProjectRename(id, in: window)
        case let .rename(.tab(_, tabID)): requestTabRename(tabID, in: window)
        case let .remove(rows): requestRemove(rows, in: window, store: store)
        }
    }
}
