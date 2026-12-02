import Foundation

/// The palette's Move to Project screen (design 013 §2.3): one screen for
/// a set of nodes of the tree, projects and tabs (Ethan, ui-review 0601).
/// It lists the projects that every node of the set can move to
/// (`SidebarTree.moveDestinations`), each by its path of names (`Work › api`,
/// drawn with a chevron) with its folder under it. Typed text filters the list by name, path of
/// names or folder. Return on a row moves the set to that project
/// (`AppState.moveNodes`).
///
/// The rows are only existing projects (Ethan, ui-review 0592): no action
/// row for the typed text and no notice. A query that matches no project
/// gives the palette's no-matches text.
@MainActor
final class MoveToProjectPaletteScope: PaletteScope {
    /// The selected rows. The move takes the nodes that move (`AppState.moveNodes`).
    let items: [SidebarItem]

    let placeholder = String(localized: "Search projects by name or path...")

    init(items: [SidebarItem]) {
        self.items = items
    }

    func sections(for query: PaletteQuery, context: PaletteContext) -> [PaletteSection] {
        let store = context.projectStore
        let search = SearchQuery(Project.displayQuery(query.trimmed))
        let rows = SidebarTree.moveDestinations(for: items, in: store).compactMap { target -> PaletteItem? in
            let path = SidebarTree.pathName(of: target, in: store)
            // The name is the last part of the path of names, so that field
            // also finds a project by its name. The folder is the second
            // field, as on the root palette (`ProjectSource`). A typed `>`
            // matches the separator (`Project.displayQuery`).
            guard let match = Search.match(search, fields: [path, target.path]) else { return nil }
            return item(for: target, path: path, context: context).with(match)
        }
        // An empty query keeps the order of the project list.
        let ranked = search.isEmpty ? rows : rows.rankedByScore()
        return ranked.isEmpty ? [] : [PaletteSection(header: nil, items: ranked)]
    }

    private func item(for target: Project, path: String, context: PaletteContext) -> PaletteItem {
        PaletteItem(
            id: "move-to-project:\(target.id.uuidString)",
            title: path,
            subtitle: target.path,
            titlePath: SidebarTree.names(of: target, in: context.projectStore),
            score: 0
        ) { [items, appState = context.appState, store = context.projectStore] in
            appState.moveNodes(items, to: target.id, store: store, in: appState.keyWindow)
        }
    }
}
