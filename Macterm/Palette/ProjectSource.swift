import AppKit

/// Palette source for projects. Active search matches the name, then the
/// folder, then the path of names (`Search`), and gives
/// projects a small score boost over commands; empty state shows up to 5
/// recently-visited projects (falling back to the store if recency is empty).
/// The subtitle of a project in another project is the path of names of its
/// parent ("Work › api" under "lib", drawn with a chevron), so the row
/// reads as the full path with no name twice. The subtitle of a project at
/// the top level is its folder (design 013). The search reads the full path,
/// and a typed `>` matches the separator (`Project.displayQuery`).
@MainActor
struct ProjectSource: PaletteSource {
    /// Wins a tie with a command: a project matched as well as a command is
    /// the one listed first. A stronger command match still beats it.
    private let projectBoost = 1

    func items(query: String, context: PaletteContext) -> [PaletteItem] {
        let query = SearchQuery(Project.displayQuery(query))
        return context.projectStore.projects.compactMap { project in
            let path = SidebarTree.pathName(of: project, in: context.projectStore)
            guard let match = Search.match(query, fields: [project.name, project.path, path]) else { return nil }
            return makeItem(
                project: project,
                context: context,
                category: String(localized: "Project"),
                score: 0
            ).with(match, boost: projectBoost)
        }
    }

    func emptyItems(context: PaletteContext) -> [PaletteItem]? {
        let recent = context.appState.recentProjects(
            from: context.projectStore.projects,
            limit: 10
        ).filter { $0.id != context.appState.activeProjectID }

        let pool = recent.isEmpty
            ? context.projectStore.projects.filter { $0.id != context.appState.activeProjectID }
            : recent

        let category = String(localized: "Recent", comment: "Command palette: the section of recently visited projects")
        let items = pool.prefix(5).map {
            makeItem(
                project: $0,
                context: context,
                category: category,
                score: 0
            )
        }
        return items.isEmpty ? nil : Array(items)
    }

    private func makeItem(
        project: Project,
        context: PaletteContext,
        category: String,
        score: Int
    ) -> PaletteItem {
        let store = context.projectStore
        let parent = project.parent.flatMap(store.row)
        return PaletteItem(
            id: "project:\(project.id.uuidString)",
            title: project.name,
            subtitle: parent.map { SidebarTree.pathName(of: $0, in: store) } ?? project.path,
            subtitlePath: parent.map { SidebarTree.names(of: $0, in: store) },
            category: category,
            score: score
        ) { [appState = context.appState] in
            appState.showLastTab(of: project)
        }
    }
}
