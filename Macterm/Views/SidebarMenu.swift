import Foundation

/// One row of a sidebar context menu (design 013 §2.2, §2.6). The view
/// draws it and runs its action on `items`.
struct SidebarMenuRow: Equatable {
    enum Kind: Equatable {
        /// An action of `AppCommand`, drawn with the command's title.
        case command(AppCommand)
        /// Move Tab to Project or Move Project into Project: a submenu of
        /// these destinations, each by its path of names. With none, a
        /// disabled item (a context menu drops `.disabled` on a submenu).
        case move(AppCommand, destinations: [UUID])
        /// Close Tab, Remove Project, or the count of a set.
        case remove
        /// A tab out of its project, into Scratch Tabs (#665). It has no
        /// command: the palette has no Move to Scratch Tabs.
        case moveToScratchTabs
        /// The project's other git worktrees. The view reads them when the
        /// menu opens.
        case worktrees
        case copyPath
        case color
        case divider
    }

    var kind: Kind
    /// The words of the row, as the menu shows them. Empty for a divider
    /// and for the rows whose view draws its own words.
    var title: String
    /// The rows of the sidebar that the action acts on.
    var items: [SidebarItem]
    var isEnabled = true

    static let divider = SidebarMenuRow(kind: .divider, title: "", items: [])
}

/// The rows of the sidebar's context menus: the menu of a tab, of a
/// project, and of a set of rows. The menu of a tab and of a project have
/// one shape (design 013 §2.2): Rename, Move Up, Move Down, the move to a
/// project, the items of the kind, a divider, then Remove ("Close Tab" or
/// "Remove Project"). A tab of a project of the tree also offers the
/// actions of its project, after its own (Ethan, ui-review 0673). A set
/// has only the move to a project and Remove (§2.6). The words and the
/// targets come from the engine of the palette (`AppCommand.title(for:store:)`,
/// `AppState.projectNodes`, `AppState.canMove`), so that the menu and the
/// palette agree.
@MainActor
enum SidebarMenu {
    /// The rows for `items`, in the order of the sidebar rows. No rows for
    /// no items: the view draws the menu of the empty space.
    static func rows(for items: [SidebarItem], appState: AppState, store: ProjectStore) -> [SidebarMenuRow] {
        if items.count > 1 { return setRows(items, appState: appState, store: store) }
        switch items.first {
        case let .tab(projectID, tabID): return tabRows(tabID, in: projectID, appState: appState, store: store)
        case let .project(id): return projectRows(id, appState: appState, store: store)
        case nil: return []
        }
    }

    /// A set of rows: the move to a project, a divider, Remove. A set that
    /// holds a tab is Move Tab to Project, a set of projects Move Project
    /// into Project; both count the nodes that move. A set with a row that
    /// has no tab (an unloaded pinned record) has no move: only Remove.
    private static func setRows(_ items: [SidebarItem], appState: AppState, store: ProjectStore) -> [SidebarMenuRow] {
        let live = items.allSatisfy { item in
            switch item {
            case let .tab(projectID, tabID): appState.model.tabs(of: projectID).contains { $0.id == tabID }
            case let .project(id): store.row(id) != nil
            }
        }
        guard live else { return [removeRow(items)] }
        let command: AppCommand = items.contains(where: \.isTab) ? .moveToProject : .moveProjectToProject
        return [
            moveRow(command, items: items, store: store),
            .divider,
            removeRow(items),
        ]
    }

    private static func tabRows(_ tabID: UUID, in projectID: UUID, appState: AppState, store: ProjectStore) -> [SidebarMenuRow] {
        let item = SidebarItem.tab(projectID: projectID, tabID: tabID)
        let pinned = appState.pinnedRecord(tabID) != nil
        // An unloaded pinned row is a record with no tab: it can move among
        // the pinned rows and unpin, and nothing else.
        let tab = appState.model.tabs(of: projectID).first { $0.id == tabID }
        var rows: [SidebarMenuRow] = []
        if tab != nil { rows.append(command(.renameTab, [item])) }
        rows += moveRows(up: .moveTabUp, down: .moveTabDown, items: [item], appState: appState, store: store)
        if tab != nil { rows.append(moveRow(.moveToProject, items: [item], store: store)) }
        if pinned {
            rows.append(command(.unpinTab, [item]))
        } else {
            if appState.model.project(projectID)?.sidebar != .bottom {
                rows.append(SidebarMenuRow(kind: .moveToScratchTabs, title: String(localized: "Move to Scratch Tabs"), items: [item]))
            }
            rows.append(command(.pinTab, [item]))
        }
        if let tab, tab.splitRoot.allPanes().count > 1 {
            rows.append(command(.separateAllPanes, [item]))
        }
        let project = appState.projectNodes(of: [item], store: store)
        if !project.isEmpty {
            rows.append(.divider)
            rows.append(command(.renameProject, project))
            rows += moveRows(up: .moveProjectUp, down: .moveProjectDown, items: project, appState: appState, store: store)
            rows.append(moveRow(.moveProjectToProject, items: project, store: store))
            if case let .project(id)? = project.first, store.row(id)?.parent != nil {
                rows.append(command(.moveOutOfProject, project))
            }
        }
        if tab != nil {
            rows.append(.divider)
            rows.append(removeRow([item]))
        }
        return rows
    }

    private static func projectRows(_ id: UUID, appState: AppState, store: ProjectStore) -> [SidebarMenuRow] {
        guard let project = store.row(id) else { return [] }
        let item = [SidebarItem.project(id)]
        var rows: [SidebarMenuRow] = [command(.renameProject, item)]
        rows += moveRows(up: .moveProjectUp, down: .moveProjectDown, items: item, appState: appState, store: store)
        rows.append(moveRow(.moveProjectToProject, items: item, store: store))
        if project.parent != nil { rows.append(command(.moveOutOfProject, item)) }
        rows.append(command(.newTab, item))
        rows.append(command(.newProjectInside, item))
        rows.append(SidebarMenuRow(kind: .worktrees, title: "", items: item))
        if project.hasFolder { rows.append(SidebarMenuRow(kind: .copyPath, title: "", items: item)) }
        rows.append(SidebarMenuRow(kind: .color, title: "", items: item))
        rows.append(.divider)
        rows.append(removeRow(item))
        return rows
    }

    private static func command(_ command: AppCommand, _ items: [SidebarItem]) -> SidebarMenuRow {
        SidebarMenuRow(kind: .command(command), title: command.title, items: items)
    }

    /// Move Up and Move Down, disabled at the end that they move to.
    private static func moveRows(
        up: AppCommand,
        down: AppCommand,
        items: [SidebarItem],
        appState: AppState,
        store: ProjectStore
    ) -> [SidebarMenuRow] {
        [
            SidebarMenuRow(kind: .command(up), title: up.title, items: items, isEnabled: appState.canMove(items, step: -1, store: store)),
            SidebarMenuRow(
                kind: .command(down),
                title: down.title,
                items: items,
                isEnabled: appState.canMove(items, step: 1, store: store)
            ),
        ]
    }

    private static func moveRow(_ command: AppCommand, items: [SidebarItem], store: ProjectStore) -> SidebarMenuRow {
        let destinations = SidebarTree.moveDestinations(for: items, in: store).map(\.id)
        return SidebarMenuRow(
            kind: .move(command, destinations: destinations),
            title: command.title(for: items, store: store),
            items: items,
            isEnabled: !destinations.isEmpty
        )
    }

    private static func removeRow(_ items: [SidebarItem]) -> SidebarMenuRow {
        SidebarMenuRow(kind: .remove, title: AppCommand.removeTitle(for: items), items: items)
    }
}
