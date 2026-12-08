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
    /// the selection.
    func requestRemove(_ items: Set<SidebarItem>, in window: WindowState, store: ProjectStore) {
        let order = window.sidebar.orderedItems
        let rows = items.sorted { (order.firstIndex(of: $0) ?? .max) < (order.firstIndex(of: $1) ?? .max) }
        requestRemove(rows, store: store)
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
