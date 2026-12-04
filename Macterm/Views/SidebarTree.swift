import Foundation

/// One project of the sidebar's project tree (design 013): its row, and
/// the projects inside it. The row's disclosure shows its tabs first, then
/// these children, each again a disclosure.
struct SidebarNode: Identifiable, Equatable {
    let project: Project
    let children: [SidebarNode]

    var id: UUID { project.id }
}

/// The rules of the sidebar's project tree that do not need a view. The
/// tree is derived from `ProjectStore` at each read; nothing stores it.
@MainActor
enum SidebarTree {
    /// The projects under `parent` (nil: the top level), each with the
    /// projects inside it.
    static func nodes(in store: ProjectStore, under parent: UUID? = nil) -> [SidebarNode] {
        store.children(of: parent).map { SidebarNode(project: $0, children: nodes(in: store, under: $0.id)) }
    }

    /// Every row that a shift-click can select, in visual order: each
    /// project whose parents are all open, and then, while it is open, its
    /// tabs and the projects inside it.
    static func selectableItems(
        _ nodes: [SidebarNode],
        expanded: Set<UUID>,
        tabs: (UUID) -> [UUID]
    ) -> [SidebarItem] {
        nodes.flatMap { node -> [SidebarItem] in
            let id = node.project.id
            guard expanded.contains(id) else { return [.project(id)] }
            return [.project(id)]
                + tabs(id).map { .tab(projectID: id, tabID: $0) }
                + selectableItems(node.children, expanded: expanded, tabs: tabs)
        }
    }

    /// The project that a drop at a slot of the sidebar's rows goes into,
    /// for the path of the slot's item (`OutlineDropGuard.projectPath`): the
    /// first index picks a top-level project, and each next index a child
    /// row of the project before it. A project's rows are its tabs first
    /// (`tabCount`), then the projects inside it. Nil when an index does not
    /// name a project, for example for a moment after a change of the rows.
    static func project(atPath path: [Int], in store: ProjectStore, tabCount: (UUID) -> Int) -> Project? {
        guard let first = path.first else { return nil }
        let top = store.children(of: nil)
        guard top.indices.contains(first) else { return nil }
        var project = top[first]
        for index in path.dropFirst() {
            let children = store.children(of: project.id)
            let child = index - tabCount(project.id)
            guard children.indices.contains(child) else { return nil }
            project = children[child]
        }
        return project
    }

    /// The projects to open so that the row of `projectID` shows: every
    /// project above it. A selected project inside a closed parent stays
    /// selected, and its parents open.
    static func parentsToOpen(for projectID: UUID, in store: ProjectStore) -> [UUID] {
        store.ancestors(of: projectID)
    }

    /// A project dragged onto the header of `target` goes inside `target`,
    /// at the end (Ethan, design 013: "A"). Move Up and Move Down change the
    /// order. Returns false when the store refuses the move (a project into
    /// itself or into a project inside it).
    @discardableResult
    static func drop(_ id: UUID, onto target: Project, in store: ProjectStore) -> Bool {
        guard id != target.id else { return false }
        return store.move(id, into: target.id)
    }

    /// True when a drop of the project `id` on the header of `target` moves
    /// it: `target` is not the project, not a project inside it, and not its
    /// parent already. The header shows its drop highlight only then.
    static func accepts(_ id: UUID, onto target: Project, in store: ProjectStore) -> Bool {
        id != target.id && store.row(id)?.parent != target.id && !store.ancestors(of: target.id).contains(id)
    }

    /// The projects that `id` can move into with Move to Project: every
    /// project except its own parent, itself, and the projects inside it.
    static func moveTargets(for id: UUID, in store: ProjectStore) -> [Project] {
        let parent = store.row(id)?.parent
        return store.projects.filter { target in
            target.id != parent && target.id != id && !store.ancestors(of: target.id).contains(id)
        }
    }

    /// The projects that `item` can move to with Move to Project: for a
    /// project, `moveTargets`; for a tab, every project but its own.
    static func moveDestinations(for item: SidebarItem, in store: ProjectStore) -> [Project] {
        switch item {
        case let .project(id): moveTargets(for: id, in: store)
        case let .tab(projectID, _): store.projects.filter { $0.id != projectID }
        }
    }

    /// The nodes of `items` that Move to Project moves (design 013 §2.3):
    /// a project with a selected project above it, and a tab of a selected
    /// project or of a project inside one, move with that project, so they
    /// do not move alone. The order of `items` stays.
    static func movingNodes(_ items: [SidebarItem], in store: ProjectStore) -> [SidebarItem] {
        let projects = Set(items.compactMap { if case let .project(id) = $0 { id } else { nil } })
        return items.filter { item in
            switch item {
            case let .project(id):
                store.ancestors(of: id).allSatisfy { !projects.contains($0) }
            case let .tab(projectID, _):
                !projects.contains(projectID) && store.ancestors(of: projectID).allSatisfy { !projects.contains($0) }
            }
        }
    }

    /// The projects that every node of `items` that moves can move to, in
    /// the order of the project list: no moving project, no project inside
    /// one, no parent of a moving project, no project of a moving tab. Empty
    /// for an empty set.
    static func moveDestinations(for items: [SidebarItem], in store: ProjectStore) -> [Project] {
        let moving = movingNodes(items, in: store)
        guard let first = moving.first else { return [] }
        var allowed = Set(moveDestinations(for: first, in: store).map(\.id))
        for item in moving.dropFirst() {
            allowed.formIntersection(moveDestinations(for: item, in: store).map(\.id))
        }
        return store.projects.filter { allowed.contains($0.id) }
    }

    /// The path of names of a project as a plain GUI string shows it
    /// (`Work › api`, `Project.displayPathText`): an alert, a menu item, a
    /// VoiceOver label, Spotlight and Shortcuts. A view draws `names(of:in:)`
    /// with `ProjectPathText`, which draws the separator dim.
    static func pathName(of project: Project, in store: ProjectStore) -> String {
        Project.displayPathText(names(of: project, in: store))
    }

    /// The path of names of a project as a user types it (`Work > api`,
    /// `Project.pathText`). The CLI prints it. A project name has no `>`
    /// (`Project.nameRefusal`), so the path reads one way.
    static func typedPathName(of project: Project, in store: ProjectStore) -> String {
        Project.pathText(names(of: project, in: store))
    }

    /// The projects that a typed path names (`Project.pathNames`): with
    /// one name, every project of that name at any depth; with more, the
    /// project whose names from the top level are those names. Each name
    /// is matched exactly.
    static func projects(atPath text: String, in store: ProjectStore) -> [Project] {
        let wanted = Project.pathNames(in: text)
        guard let last = wanted.last else { return [] }
        return store.projects.filter { project in
            guard project.name == last else { return false }
            return wanted.count == 1 || names(of: project, in: store) == wanted
        }
    }

    /// The names of `project` and the projects above it, top first.
    static func names(of project: Project, in store: ProjectStore) -> [String] {
        store.ancestors(of: project.id).reversed().compactMap { store.row($0)?.name } + [project.name]
    }
}
