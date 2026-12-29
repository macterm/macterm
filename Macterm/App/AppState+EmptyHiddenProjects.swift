import Foundation

/// A window never stays on a hidden project (Pinned, Scratch Tabs) with no
/// tab (issue 1362). Only a project of the tree has a project screen, so
/// such a window would show a screen that the user never asked for. When
/// the last tab goes, the window goes back to what it showed before.
extension AppState {
    /// Whether a window can show `project` now: a project of the tree
    /// always (a tab, else its project screen), a hidden project only
    /// while it has a tab. With `atLaunch`, the pinned project with rows
    /// counts too while the launch did not start its tabs yet.
    func windowCanShow(_ project: Project, atLaunch: Bool = false) -> Bool {
        guard project.isSelectable else { return false }
        if project.isTreeProject || !model.tabs(of: project.id).isEmpty { return true }
        return atLaunch && project.sidebar == .top && !pinnedRecords.isEmpty
    }

    /// Sends each window that shows a hidden project with no tab back to
    /// what it showed before: the latest place that it recorded in another
    /// project (`WindowState.earlierPlaces`), else the latest project of the
    /// recency, else the first project of the sidebar, else no project.
    /// The model's hook calls it when a project lost its last tab, by any
    /// client (`ModelMirror.onProjectsEmptied`), and the restore calls it
    /// with `atLaunch`.
    func leaveEmptyHiddenProjects(atLaunch: Bool = false) {
        for window in windowsThatShowEmptyHiddenProjects(atLaunch: atLaunch) {
            guard let leaving = window.activeProjectID else { continue }
            returnToEarlierPlace(window, leaving: leaving, atLaunch: atLaunch)
        }
    }

    private func windowsThatShowEmptyHiddenProjects(atLaunch: Bool) -> [WindowState] {
        renderingWindows.filter { window in
            guard let id = window.activeProjectID, let project = model.project(id) else { return false }
            return !windowCanShow(project, atLaunch: atLaunch)
        }
    }

    private func returnToEarlierPlace(_ window: WindowState, leaving: UUID, atLaunch: Bool) {
        for place in window.earlierPlaces where place.projectID != leaving {
            guard let project = model.project(place.projectID), windowCanShow(project, atLaunch: atLaunch) else { continue }
            show(place, of: project, in: window)
            return
        }
        let shown = model.projects.filter { $0.id != leaving && windowCanShow($0, atLaunch: atLaunch) }
        if let recent = recentProjects(from: shown, limit: 1).first {
            selectProject(recent, in: window)
        } else if let first = model.treeProjects.first(where: { $0.parent == nil }) {
            selectProject(first, in: window)
        } else {
            selectProject(nil, in: window)
        }
    }

    /// Shows `place` in `window`: its project screen, else its tab, else
    /// what the window selects in the project.
    private func show(_ place: WindowState.Place, of project: Project, in window: WindowState) {
        if place.showsProjectScreen, project.isTreeProject {
            showProjectScreen(project, in: window)
        } else if let tabID = place.tabID, hasWindowTabSelection(project.id),
                  model.tabs(of: project.id).contains(where: { $0.id == tabID })
        {
            showTab(tabID, of: project, in: window)
        } else {
            // The pinned project has one selection for every window: its
            // active tab.
            selectProject(project, in: window)
        }
    }
}
