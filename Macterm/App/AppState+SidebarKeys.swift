import AppKit

/// The actions of the sidebar's rows on one window: rename one row and
/// remove rows. The row menu, a double-click and the keys of the sidebar
/// (`SidebarKeyResponder`) use them.
extension AppState {
    /// Opens the rename field of a project row in the sidebar of `window`.
    func requestProjectRename(_ projectID: UUID, in window: WindowState) {
        if let parent = model.project(projectID)?.parent { openRows(toShowInside: parent, in: window) }
        requestRename(.project(projectID), in: window)
    }

    /// Opens the rename field of a tab row in the sidebar of `window`.
    func requestTabRename(_ tabID: UUID, in window: WindowState) {
        if let owner = model.projectID(ofTab: tabID) { openRows(toShowInside: owner, in: window) }
        requestRename(.tab(tabID), in: window)
    }

    /// Shows the sidebar and asks the row to open its field. The field comes
    /// some frames later, so a terminal gives up the keys now: what the user
    /// types must never reach the shell (issue 1472). The field gets it when
    /// it opens (`RenameKeyHold`). The window becomes key,
    /// because a right click in a window that is not key can leave the keys
    /// in another one. When no field opens, the pane gets the keys back.
    private func requestRename(_ target: SidebarRenameTarget, in window: WindowState) {
        window.sidebarVisible = true
        let nsWindow = nsWindow(for: window)
        if let nsWindow {
            renameKeys.begin(target, of: window.sidebar, in: nsWindow)
            FocusRestoration.keepKeysForRename(of: window.sidebar, in: nsWindow)
            if !nsWindow.isKeyWindow { nsWindow.makeKey() }
            if nsWindow.firstResponder is GhosttyTerminalNSView { nsWindow.makeFirstResponder(nil) }
        }
        window.sidebar.requestRename(target) { [weak self, weak window, weak nsWindow] in
            guard let self, let window, let nsWindow, nsWindow.firstResponder === nsWindow,
                  let projectID = window.activeProjectID,
                  let tab = selectedTab(for: projectID, in: window), let paneID = tab.focusedPaneID
            else { return }
            FocusRestoration.restoreFocus(to: paneID, in: tab.splitRoot, window: nsWindow)
        }
    }

    /// Removes sidebar rows of `window`, one row or a set, in the order of
    /// the rows: the one engine of Remove (`requestRemove`). It asks one
    /// question only when a process runs, and clears the removed rows from
    /// the selection. When the row that the window shows goes, the sidebar
    /// selects and shows the row after the removed rows right before they go
    /// (`SidebarTree.rowAfterRemoval`), so that the model does not pick
    /// another tab and the sidebar keeps the keys. When it stays, the window
    /// keeps what it shows (issue 1362: a close from the menu of a row that
    /// the window does not show).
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
            let gone: (SidebarItem) -> Bool = { [pinnedProjectID] row in
                switch row {
                case let .project(id): removed.contains(id)
                case let .tab(projectID, _):
                    projectID != pinnedProjectID && (selected.contains(row) || removed.contains(projectID))
                }
            }
            if let shown = shownRow(in: window), !goes(shown, selected: selected, removed: removed) {
                // The row that the window shows has the highlight again when
                // no row of the selection stays selected (issue 1377: the
                // shown tab was Cmd-clicked out of the selection that goes).
                // The rows of the remove leave the selection, also a pinned
                // tab, whose row stays.
                let staying = window.sidebar.selection.filter { !gone($0) && !selected.contains($0) }
                window.sidebar.selection = staying.isEmpty ? [shown] : staying
                return
            }
            guard let next = SidebarTree.rowAfterRemoval(of: selected, in: window.sidebar.orderedItems, gone: gone) else { return }
            select(next, in: window, store: store)
        }
    }

    /// The row of what `window` shows: its project screen, or its tab. Nil
    /// with no project.
    private func shownRow(in window: WindowState) -> SidebarItem? {
        guard let projectID = window.activeProjectID else { return nil }
        if window.showsProjectScreen { return .project(projectID) }
        return selectedTab(for: projectID, in: window).map { .tab(projectID: projectID, tabID: $0.id) }
    }

    /// Whether the shown `row` goes with the removed rows. A pinned tab that
    /// the window shows goes too: its close ends what the window shows,
    /// though its row stays.
    private func goes(_ row: SidebarItem, selected: Set<SidebarItem>, removed: Set<UUID>) -> Bool {
        switch row {
        case let .project(id): removed.contains(id)
        case let .tab(projectID, _): selected.contains(row) || removed.contains(projectID)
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
