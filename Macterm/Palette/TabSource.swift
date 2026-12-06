import Foundation

/// Palette source for tabs (Ethan, feedback 2026-12-05). A tab row's title is
/// the name that the sidebar shows (`TerminalTab.sidebarTitle`), and its
/// subtitle is the project it is in: the path of names of a project of the
/// tree, drawn with a chevron ("homelab › node-1", `SidebarTree.pathName`),
/// else the name of the hidden project ("Pinned", "Scratch Tabs"). The
/// search reads the shown name, the automatic name (the program's title,
/// for a renamed tab) and the project, so `node-1 hx` finds the tab. A typed
/// `>` matches the separator (`Project.displayQuery`).
///
/// The tabs are the sidebar's rows, in its order: the pinned rows (a record
/// that is not running too, with the name its dimmed row shows), the tabs of
/// the projects of the tree, then the scratch rows. A project with
/// `sidebar: none` (the quick terminal, a desktop widget) has no row.
/// Return shows the tab in the palette's window (`AppState.showTab`).
///
/// No empty-state rows: the empty palette and Recent stay as they are.
@MainActor
struct TabSource: PaletteSource {
    /// The same boost as a project (`ProjectSource`): a tab wins a tie with
    /// a command. A tie with a project goes to the shorter title, then to the
    /// project, which the engine lists first. A tab matched only by its
    /// project is 2 fields down (`SearchIndex.fieldPenalty` each), so the
    /// project's own row ranks above it.
    private let tabBoost = 1

    /// The most tab rows that one query lists, the best first. A sidebar
    /// with hundreds of tabs and a one-letter query would otherwise bury
    /// the commands under rows that nobody scrolls to.
    static let limit = 20

    func items(query: String, context: PaletteContext) -> [PaletteItem] {
        let query = SearchQuery(Project.displayQuery(query))
        let matches = rows(context).compactMap { row -> PaletteItem? in
            guard let match = Search.match(query, fields: [row.title, row.autoTitle, row.subtitle]) else { return nil }
            return item(for: row, context: context).with(match, boost: tabBoost)
        }
        return Array(matches.rankedByScore().prefix(Self.limit))
    }

    func emptyItems(context _: PaletteContext) -> [PaletteItem]? {
        nil
    }

    private struct Row {
        let tabID: UUID
        let project: Project
        let title: String
        let autoTitle: String
        let subtitle: String
        let subtitlePath: [String]?
    }

    private func rows(_ context: PaletteContext) -> [Row] {
        let appState = context.appState
        let model = appState.model
        let store = context.projectStore
        var rows: [Row] = []

        for project in model.projects where project.sidebar == .top {
            for record in appState.pinnedRecords {
                let title = model.tabs(of: project.id).first { $0.id == record.id }.map(\.sidebarTitle) ?? record.displayTitle
                rows.append(Row(
                    tabID: record.id,
                    project: project,
                    title: title,
                    autoTitle: title,
                    subtitle: project.name,
                    subtitlePath: nil
                ))
            }
        }
        for project in store.projects {
            let names = SidebarTree.names(of: project, in: store)
            let path = SidebarTree.pathName(of: project, in: store)
            for tab in model.tabs(of: project.id) {
                rows.append(Row(
                    tabID: tab.id,
                    project: project,
                    title: tab.sidebarTitle,
                    autoTitle: tab.autoTitle,
                    subtitle: path,
                    subtitlePath: names
                ))
            }
        }
        for project in model.projects where project.sidebar == .bottom {
            for tab in model.tabs(of: project.id) {
                rows.append(Row(
                    tabID: tab.id,
                    project: project,
                    title: tab.sidebarTitle,
                    autoTitle: tab.autoTitle,
                    subtitle: project.name,
                    subtitlePath: nil
                ))
            }
        }
        return rows
    }

    private func item(for row: Row, context: PaletteContext) -> PaletteItem {
        PaletteItem(
            id: "tab:\(row.tabID.uuidString)",
            title: row.title,
            subtitle: row.subtitle,
            subtitlePath: row.subtitlePath,
            score: 0
        ) { [appState = context.appState, tabID = row.tabID, project = row.project] in
            guard let window = appState.keyWindow else { return }
            appState.showTab(tabID, of: project, in: window)
        }
    }
}
