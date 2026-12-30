import Foundation

/// One row of a sidebar context menu (design 013 §2.6). The view
/// draws it and runs its action on `items`.
struct SidebarMenuRow: Equatable {
    enum Kind: Equatable {
        /// An action of `AppCommand`, drawn with the command's title.
        case command(AppCommand)
        /// Move Tab to Project or Move into Project: a submenu of
        /// these destinations, each by its path of names. With none, a
        /// disabled item (a context menu drops `.disabled` on a submenu).
        case move(AppCommand, destinations: [UUID])
        /// Close Tab, Remove Project, or the count of a set.
        case remove
        /// A tab out of its project, into Scratch Tabs (#665). It has no
        /// command: the palette has no Move to Scratch Tabs.
        case moveToScratchTabs
        case color
        /// Select Folder…, for a project with no folder. A row that a dev
        /// build made can have none (design 013 §1): its shells start in
        /// the home folder until the user selects one.
        case selectFolder
        /// Install Server on Host…, for a host name where the user declined
        /// the server: its panes are plain ssh shells until then (0057).
        case installServer(destination: String)
        case divider
    }

    var kind: Kind
    /// The words of the row, as the menu shows them. Empty for a divider
    /// and for the rows whose view draws its own words.
    var title: String
    /// The rows of the sidebar that the action acts on.
    var items: [SidebarItem]
    var isEnabled = true
    /// The keybind that the row shows at the right edge, or nil.
    var hotkey: HotkeyAction?

    static let divider = SidebarMenuRow(kind: .divider, title: "", items: [])
}

/// The rows of the sidebar's context menus: the menu of a tab, of a
/// project, and of a set of rows. The menus of a tab and of a project are
/// groups with a divider between them (Ethan, issue 1253). Remove ("Close
/// Tab" or "Remove Project") is a group of its own at the end. A tab's menu has no project
/// actions (Ethan, ui-review 0697). A set has only the move to a project
/// and Remove (design 013 §2.6), each with the count of the selected rows
/// ("Move 2 Items to Project", "Remove 2 Items"). The words and the
/// targets come from the engine of the palette (`AppCommand.title(for:)`,
/// `AppState.canMove`), so that the menu and the palette say the same
/// words.
@MainActor
enum SidebarMenu {
    /// The rows for `items`, in the order of the sidebar rows. No rows for
    /// no items: the view draws the menu of the empty space.
    /// `declinedHosts` is the set of ssh destinations where the user declined
    /// the server.
    static func rows(
        for items: [SidebarItem],
        appState: AppState,
        store: ProjectStore,
        declinedHosts: Set<String> = RemoteHosts.shared.declined
    ) -> [SidebarMenuRow] {
        let rows: [SidebarMenuRow] = if items.count > 1 {
            setRows(items, appState: appState, store: store)
        } else {
            switch items.first {
            case let .tab(projectID, tabID): tabRows(tabID, in: projectID, appState: appState, store: store)
            case let .project(id): projectRows(id, appState: appState, store: store, declinedHosts: declinedHosts)
            case nil: []
            }
        }
        let tabTarget = appState.tabTarget(store: store)
        let projectTarget = appState.projectTarget(store: store)
        return rows.map { row in
            var row = row
            row.hotkey = hotkey(for: row, tabTarget: tabTarget, projectTarget: projectTarget)
            return row
        }
    }

    /// The keybind of the row's action, only when the key acts on the rows
    /// that the menu acts on. The menu acts on the clicked rows; the key acts
    /// on the command target (`AppState.tabTarget`, `AppState.projectTarget`).
    /// On a row that is not the target, the key would act on another row, so
    /// the row shows no key.
    static func hotkey(for row: SidebarMenuRow, tabTarget: [SidebarItem], projectTarget: [SidebarItem]) -> HotkeyAction? {
        guard !row.items.isEmpty else { return nil }
        let tabs = row.items.allSatisfy(\.isTab)
        let action: HotkeyAction? = switch row.kind {
        case let .command(command): command.hotkeyAction
        case .remove: tabs ? .closeTab : row.items.contains(where: \.isTab) ? nil : .removeProject
        case .move,
             .moveToScratchTabs,
             .color,
             .selectFolder,
             .installServer,
             .divider: nil
        }
        guard let action else { return nil }
        return Set(row.items) == Set(tabs ? tabTarget : projectTarget) ? action : nil
    }

    /// A set of rows: the move to a project, a divider, Remove. A set that
    /// holds a tab is Move Tab to Project, a set of projects Move Project
    /// into Project; both count the selected rows. A set with a row that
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
        var name: [SidebarMenuRow] = []
        if tab != nil { name.append(command(.renameTab, [item])) }
        name.append(command(pinned ? .unpinTab : .pinTab, [item]))
        var moves = moveRows(up: .moveTabUp, down: .moveTabDown, items: [item], appState: appState, store: store)
        if tab != nil { moves.append(moveRow(.moveToProject, items: [item], store: store)) }
        if !pinned, appState.model.project(projectID)?.sidebar != .bottom {
            moves.append(SidebarMenuRow(kind: .moveToScratchTabs, title: String(localized: "Move to Scratch Tabs"), items: [item]))
        }
        let isSplit = (tab?.splitRoot.allPanes().count ?? 0) > 1
        return grouped([
            name,
            moves,
            isSplit ? [command(.separateAllPanes, [item])] : [],
            tab != nil ? [removeRow([item])] : [],
        ])
    }

    private static func projectRows(
        _ id: UUID,
        appState: AppState,
        store: ProjectStore,
        declinedHosts: Set<String>
    ) -> [SidebarMenuRow] {
        guard let project = store.row(id) else { return [] }
        let item = [SidebarItem.project(id)]
        var moves = moveRows(up: .moveProjectUp, down: .moveProjectDown, items: item, appState: appState, store: store)
        moves.append(moveRow(.moveProjectToProject, items: item, store: store))
        if project.parent != nil { moves.append(command(.moveOutOfProject, item)) }
        var looks = [command(.renameProject, item), SidebarMenuRow(kind: .color, title: "", items: item)]
        if !project.hasFolder {
            looks.append(SidebarMenuRow(kind: .selectFolder, title: String(localized: "Select Folder…"), items: item))
        }
        // A layout file matches a project by its folder.
        var apply = command(.applyLayout, item)
        apply.isEnabled = appState.canApplyLayout(to: project)
        var save = command(.saveLayout, item)
        save.isEnabled = project.hasFolder
        var server: [SidebarMenuRow] = []
        if case let .remote(user, host, _) = ProjectPath.remote(from: project.path) {
            let destination = HostCommands.destination(user: user, host: host)
            if declinedHosts.contains(destination) {
                server.append(SidebarMenuRow(
                    kind: .installServer(destination: destination),
                    title: String(localized: "Install Server on Host…"),
                    items: item
                ))
            }
        }
        return grouped([
            [command(.newTab, item), command(.newProjectInside, item)],
            looks,
            moves,
            [apply, save],
            server,
            [removeRow(item)],
        ])
    }

    /// The groups of a menu with a divider between them. A group with no
    /// rows adds no divider.
    private static func grouped(_ groups: [[SidebarMenuRow]]) -> [SidebarMenuRow] {
        Array(groups.filter { !$0.isEmpty }.joined(separator: [.divider]))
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
            title: command.title(for: items),
            items: items,
            isEnabled: !destinations.isEmpty
        )
    }

    private static func removeRow(_ items: [SidebarItem]) -> SidebarMenuRow {
        SidebarMenuRow(kind: .remove, title: AppCommand.removeTitle(for: items), items: items)
    }
}
