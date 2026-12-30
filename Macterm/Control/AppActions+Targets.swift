import Foundation

/// The selectors of a pane that an action carries, as the CLI got them from
/// the user: a project, a tab and a pane by name, index from 1 or UUID, or a
/// session name. The CLI finds the model's targets itself (`panes.zig`). The
/// actions that make panes (`pane.new`, `grid`) and the layout actions get
/// the user's words, because the app has the titles of the tabs.
struct PaneSelectors {
    var project: String?
    var tab: String?
    var pane: String?
    var session: String?
}

/// The tabs of one project, as the selectors read them: a live view of the
/// mirror (`ModelMirror`), never a store or a copy. An action that changes
/// the model and then reads it reads the change.
@MainActor
struct ProjectTabs {
    let id: UUID
    let model: ModelMirror

    var tabs: [TerminalTab] { model.tabs(of: id) }
    var activeTabID: UUID? { model.activeTabID(of: id) }

    var activeTab: TerminalTab? {
        guard let activeTabID else { return nil }
        return tabs.first { $0.id == activeTabID }
    }
}

extension AppActions {
    /// The project of the selectors and its tabs. No project selector is the
    /// active project (an empty one too), except with a session selector: a session names one
    /// pane wherever it is, so it resolves in the project that holds it. A
    /// script in a background pane then still reaches its own pane while the
    /// user looks at another project.
    func resolveProjectTabs(_ selectors: PaneSelectors) throws -> (Project, ProjectTabs) {
        if (selectors.project ?? "").isEmpty, let session = selectors.session, !session.isEmpty {
            return try projectTabs(holding: session)
        }
        let project = try resolveProject(selectors.project)
        return (project, ProjectTabs(id: project.id, model: appState.model))
    }

    /// The project that has a pane on `session`. The active project is asked
    /// first, then every project of the model, the hidden ones too
    /// (design/010 §11: `--session` reaches any pane).
    private func projectTabs(holding session: String) throws -> (Project, ProjectTabs) {
        let model = appState.model
        let candidates = [appState.activeProjectID].compactMap(\.self) + model.projects.map(\.id)
        for projectID in candidates {
            guard let project = model.project(projectID),
                  model.tabs(of: projectID).contains(where: { tab in
                      tab.splitRoot.allPanes().contains { $0.sessionName == session }
                  })
            else { continue }
            return (project, ProjectTabs(id: project.id, model: model))
        }
        throw Failure(
            code: "not_found",
            message: "no pane runs session \"\(session)\"",
            hint: "run `macterm session list` for live sessions"
        )
    }

    /// A project of the tree that a new project can go in (`project create
    /// --parent`). The pinned, the scratch and the quick terminal's projects
    /// are hidden, so they are refused, as the list of Move to Project leaves
    /// them out (design 013 §2.3).
    func resolveParent(_ selector: String) throws -> Project {
        let project = try resolveProject(selector)
        guard project.isTreeProject else {
            throw Failure(
                code: "invalid_args",
                message: "\(pathName(project)) is not a project of the tree, so it cannot be the parent",
                hint: "pin a tab or move it to Scratch Tabs in the app"
            )
        }
        return project
    }

    /// A project by its selector: a UUID, an alias (`pinned`, `scratch`,
    /// `quick`), or a project of the tree by name, path of names (`Work>api`
    /// or `Work > api`, `SidebarTree.projects(atPath:in:)`) or index from 1
    /// (design/010 §11, §3). No selector is the active project.
    func resolveProject(_ selector: String?) throws -> Project {
        let model = appState.model
        guard let selector, !selector.isEmpty else {
            guard let active = appState.activeProjectID.flatMap(model.project) else {
                throw Failure(code: "not_found", message: "no active project", hint: "pass --project or select one in the app")
            }
            return active
        }
        // An alias, or the display name of the pinned or the scratch tabs,
        // before the names: every naming path refuses or changes these names
        // (`Project.nameRefusal`), so only a project named before that rule
        // can have one, and it is still reachable by UUID or index.
        let folded = selector.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let byAlias = model.project(alias: folded) { return byAlias }
        if PinnedTabs.reservesName(selector) {
            if let id = appState.ensurePinnedProject(), let pinned = model.project(id) { return pinned }
        }
        if ScratchTabs.reservesName(selector) {
            // The scratch project exists on demand (#665): `tab new --project
            // scratch` is how a script makes the first scratch tab.
            if let id = appState.ensureScratchProject(), let scratch = model.project(id) { return scratch }
        }
        if let id = UUID(uuidString: selector), let match = model.project(id) {
            return match
        }
        let projects = projectStore.projects
        if let index = Self.parseIndex(selector, prefix: "project"), projects.indices.contains(index - 1) {
            return projects[index - 1]
        }
        let byName = SidebarTree.projects(atPath: selector, in: projectStore)
        switch byName.count {
        case 1: return byName[0]
        case 0:
            throw Failure(code: "not_found", message: "no project matches \"\(selector)\"", hint: "run `macterm project list`")
        default:
            throw Failure(
                code: "invalid_args",
                message: "\(byName.count) projects are named \"\(selector)\"",
                hint: "target by UUID from `macterm project list --json`"
            )
        }
    }

    /// A tab by its selector (an index from 1, a `tab:N` ref, a UUID or the
    /// exact sidebar title) in a project. No selector is the active tab.
    func resolveTab(_ selector: String?, in projectTabs: ProjectTabs) throws -> TerminalTab {
        guard let selector, !selector.isEmpty else {
            guard let active = projectTabs.activeTab else {
                throw Failure(code: "not_found", message: "the project has no active tab")
            }
            return active
        }
        if let id = UUID(uuidString: selector), let tab = projectTabs.tabs.first(where: { $0.id == id }) {
            return tab
        }
        if let index = Self.parseIndex(selector, prefix: "tab"), projectTabs.tabs.indices.contains(index - 1) {
            return projectTabs.tabs[index - 1]
        }
        let byTitle = projectTabs.tabs.filter { $0.sidebarTitle == selector }
        switch byTitle.count {
        case 1: return byTitle[0]
        case 0:
            throw Failure(code: "not_found", message: "no tab matches \"\(selector)\"", hint: "run `macterm tab list`")
        default:
            throw Failure(
                code: "invalid_args",
                message: "\(byTitle.count) tabs are titled \"\(selector)\"",
                hint: "target by index or UUID from `macterm tab list --json`"
            )
        }
    }

    /// The pane of the selectors: a session (searched in the whole
    /// project), a pane (a UUID anywhere, or `pane:N` in the tab), else the
    /// focused pane of the tab. A session and a pane together are an error,
    /// never a silent winner.
    func resolvePane(_ selectors: PaneSelectors, in projectTabs: ProjectTabs) throws -> (tab: TerminalTab, pane: Pane) {
        if selectors.session != nil, selectors.pane != nil {
            throw Failure(code: "invalid_args", message: "pass either --session or --pane, not both")
        }
        if let session = selectors.session, !session.isEmpty {
            for tab in projectTabs.tabs {
                if let pane = tab.splitRoot.allPanes().first(where: { $0.sessionName == session }) {
                    return (tab, pane)
                }
            }
            throw Failure(
                code: "not_found",
                message: "no pane in this project runs session \"\(session)\"",
                hint: "run `macterm pane list` for live panes"
            )
        }
        if let selector = selectors.pane, !selector.isEmpty {
            if let id = UUID(uuidString: selector) {
                for tab in projectTabs.tabs {
                    if let pane = tab.splitRoot.findPane(id: id) {
                        return (tab, pane)
                    }
                }
                throw Failure(code: "not_found", message: "no pane with id \(selector)")
            }
            let tab = try resolveTab(selectors.tab, in: projectTabs)
            let panes = tab.splitRoot.allPanes()
            guard let index = Self.parseIndex(selector, prefix: "pane"), panes.indices.contains(index - 1) else {
                throw Failure(
                    code: "not_found",
                    message: "no pane \(selector) in that tab",
                    hint: "run `macterm pane list` for indexes"
                )
            }
            return (tab, panes[index - 1])
        }
        let tab = try resolveTab(selectors.tab, in: projectTabs)
        guard let focusedID = tab.focusedPaneID, let pane = tab.splitRoot.findPane(id: focusedID) else {
            throw Failure(code: "not_found", message: "the tab has no focused pane")
        }
        return (tab, pane)
    }

    /// `--window` as a window, or nil for the key window.
    func resolveWindow(_ selector: String?) throws -> WindowState? {
        guard let selector, !selector.isEmpty else { return nil }
        let windows = appState.windows
        if let index = Self.parseIndex(selector, prefix: "window"), index <= windows.count {
            return windows[index - 1]
        }
        if let match = windows.first(where: { $0.id.uuidString == selector }) { return match }
        throw Failure(code: "not_found", message: "no window \"\(selector)\"", hint: "run `macterm window list` for open windows")
    }

    /// A desktop widget by its UUID or its index from 1.
    func resolveWidget(_ selector: String) throws -> (index: Int, widget: DesktopWidget) {
        guard !selector.isEmpty else {
            throw Failure(code: "invalid_args", message: "a widget selector is required", hint: "run `macterm widget list`")
        }
        let widgets = appState.desktopWidgets
        if let id = UUID(uuidString: selector), let index = widgets.firstIndex(where: { $0.id == id }) {
            return (index + 1, widgets[index])
        }
        if let index = Self.parseIndex(selector, prefix: "widget"), widgets.indices.contains(index - 1) {
            return (index, widgets[index - 1])
        }
        throw Failure(code: "not_found", message: "no widget matches \"\(selector)\"", hint: "run `macterm widget list`")
    }

    /// The project as the CLI prints it: its path of names with `>`
    /// (`Work > api`, `SidebarTree.typedPathName`), the form that a user
    /// types back.
    func pathName(_ project: Project) -> String {
        SidebarTree.typedPathName(of: project, in: projectStore)
    }

    /// `3` or `prefix:3` (the ref form that the CLI prints).
    static func parseIndex(_ selector: String, prefix: String) -> Int? {
        var text = Substring(selector)
        if text.hasPrefix("\(prefix):") {
            text = text.dropFirst(prefix.count + 1)
        }
        guard let value = Int(text), value >= 1 else { return nil }
        return value
    }
}
