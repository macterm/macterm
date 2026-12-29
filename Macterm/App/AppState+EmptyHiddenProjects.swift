import Foundation

/// A window never stays on a hidden project (Pinned, Scratch Tabs) with no
/// tab (issue 1362). Only a project of the tree has a project screen, so
/// such a window would show a screen that the user never asked for. When
/// the last tab goes, the window goes back to what it showed before.
extension AppState {
    /// Whether a window can show `project` now: a project of the tree
    /// always (a tab, else its project screen), a hidden project only
    /// while it has a tab. Until the launch starts the pinned tabs, the
    /// pinned project with rows counts too, because the start gives it its
    /// tabs (`hasFinishedStartingPinnedTabs`).
    func windowCanShow(_ project: Project) -> Bool {
        guard project.isSelectable else { return false }
        if project.isTreeProject || !model.tabs(of: project.id).isEmpty { return true }
        return project.sidebar == .top && !pinnedRecords.isEmpty && !hasFinishedStartingPinnedTabs
    }

    /// Sends each window that shows a hidden project with no tab back to
    /// what it showed before: the latest place that it recorded in another
    /// project (`WindowState.earlierPlaces`), else the latest project of the
    /// recency, else the first project of the sidebar, else no project.
    /// The model's hook calls it when a project lost its last tab, by any
    /// client (`ModelMirror.onProjectsEmptied`), and so do the install of
    /// the model, the restore and a failed request for a new tab.
    func leaveEmptyHiddenProjects() {
        for window in renderingWindows {
            // A window that an earlier return moved is checked again.
            guard let leaving = window.activeProjectID, let project = model.project(leaving),
                  !windowCanShow(project)
            else { continue }
            returnToEarlierPlace(window, leaving: leaving)
        }
    }

    private func returnToEarlierPlace(_ window: WindowState, leaving: UUID) {
        for place in window.earlierPlaces where place.projectID != leaving {
            guard let project = model.project(place.projectID), windowCanShow(project) else { continue }
            show(place, of: project, in: window)
            return
        }
        let shown = model.projects.filter { $0.id != leaving && windowCanShow($0) }
        if let recent = recentProjects(from: shown, limit: 1).first {
            selectProject(recent, in: window)
        } else if let first = firstProjectOfSidebar {
            selectProject(first, in: window)
        } else {
            selectProject(nil, in: window)
        }
    }

    /// The first project of the top level, in the order of the sidebar
    /// (`ProjectStore.children(of:)`).
    private var firstProjectOfSidebar: Project? {
        model.treeProjects.filter { $0.parent == nil }.min { $0.sortOrder < $1.sortOrder }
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
            // The recorded tab is gone, or the project is Pinned, which has
            // one selection for every window: the window shows the tab that
            // it selects in the project.
            selectProject(project, in: window)
        }
    }
}
