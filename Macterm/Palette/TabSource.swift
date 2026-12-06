import Foundation

/// Palette source for tabs (Ethan, feedback 2026-12-05). The title of a row
/// is the title of the tab's sidebar row (`TerminalTab.sidebarRowTitle`).
/// The subtitle is the project of the tab: the path of names of a project
/// of the tree, drawn with a chevron (`SidebarTree.pathName`), else the
/// name of the hidden project ("Pinned", "Scratch Tabs"). The search reads
/// the title, the automatic name (`TerminalTab.autoTitle`: the program's
/// title of a renamed tab, each pane of a large split) and the project, so
/// `node-1 hx` finds the tab. A typed `>` matches the separator
/// (`Project.displayQuery`).
///
/// The rows are the rows of the sidebar, in its order: the pinned rows
/// (also a record whose tab does not run, with the title of its dimmed
/// row), the tabs of the tree, and the scratch tabs. A project with
/// `sidebar: none` (the quick terminal, a desktop widget) has no rows. The
/// empty palette has no tab rows.
@MainActor
struct TabSource: PaletteSource {
    /// The boost of a project (`ProjectSource`): a tab is above a command
    /// with the same score. A tab that matches only by its project is two
    /// fields lower (`SearchIndex.fieldPenalty`), so the project is above it.
    private let tabBoost = 1

    /// The maximum number of tab rows for one query, the best first. With
    /// hundreds of tabs, a short query matches most of them.
    static let limit = 20

    func items(query: String, context: PaletteContext) -> [PaletteItem] {
        let query = SearchQuery(Project.displayQuery(query))
        let matches = rows(context).compactMap { row -> PaletteItem? in
            guard let match = Search.match(query, fields: [row.title, row.autoTitle, row.subtitle]) else { return nil }
            return PaletteItem(
                id: "tab:\(row.tabID.uuidString)",
                title: row.title,
                subtitle: row.subtitle,
                subtitlePath: row.subtitlePath,
                score: 0
            ) { [appState = context.appState] in
                guard let window = appState.keyWindow else { return }
                appState.showTab(row.tabID, of: row.project, in: window)
            }
            .with(match, boost: tabBoost)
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
        let model = context.appState.model
        let store = context.projectStore
        let pinned = model.projects.filter { $0.sidebar == .top }
        let scratch = model.projects.filter { $0.sidebar == .bottom }
        return (pinned + store.projects + scratch).flatMap { project -> [Row] in
            let isTree = project.isTreeProject
            let subtitle = isTree ? SidebarTree.pathName(of: project, in: store) : project.name
            let subtitlePath = isTree ? SidebarTree.names(of: project, in: store) : nil
            @MainActor
            func row(_ id: UUID, _ tab: TerminalTab?, fallback: String = "") -> Row {
                Row(
                    tabID: id,
                    project: project,
                    title: tab?.sidebarRowTitle ?? fallback,
                    autoTitle: tab?.autoTitle ?? fallback,
                    subtitle: subtitle,
                    subtitlePath: subtitlePath
                )
            }
            let tabs = model.tabs(of: project.id)
            // The pinned rows are the records, also a record whose tab does
            // not run (`AppState+PinnedTabs`).
            guard project.sidebar == .top else { return tabs.map { row($0.id, $0) } }
            return context.appState.pinnedRecords.map { record in
                row(record.id, tabs.first { $0.id == record.id }, fallback: record.displayTitle)
            }
        }
    }
}
