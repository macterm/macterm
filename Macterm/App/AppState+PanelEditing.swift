import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "PanelEditing")

/// Edit Panels (design 018 §3): one window edits the panels of its project
/// screen. The edit is a draft of that window (`WindowState.panelEdit`).
/// Its end writes `panels.yaml`, and then every window shows the change.
///
/// One window edits at a time. The draft is the whole arrangement, so a
/// second draft would write over the first at its end. A start in another
/// window, and a Remove Panel outside edit mode, therefore end the edit
/// that goes on first, and start from what it wrote.
extension AppState {
    /// The project whose panels `window` shows now: its project screen, or a
    /// project of the tree with no tabs. nil while the window shows a tab.
    func projectWithPanels(in window: WindowState) -> Project? {
        guard let id = window.activeProjectID, let project = model.project(id), project.isTreeProject,
              selectedTab(for: id, in: window) == nil
        else { return nil }
        return project
    }

    /// Starts Edit Panels in `window`. A `panels.yaml` that does not read
    /// is not written over: the toast says so, and nothing starts.
    func beginEditingPanels(in window: WindowState) {
        guard window.panelEdit == nil, let project = projectWithPanels(in: window) else { return }
        endEveryPanelEdit()
        panelLayout.reloadIfChanged()
        guard !panelLayout.isInvalid else {
            presentToast(
                String(localized: "Cannot edit the panels"),
                subtitle: String(localized: "Correct the errors in \(PanelLayoutStore.filename) first.")
            )
            return
        }
        // The draft starts with the rows that the screen draws: a panel that
        // draws nothing covers no row (`PanelArrangement.closeEmptyRows`).
        let screen = ProjectPanelGrid.screen(for: project, appState: self)
        var editable = screen.editable
        editable.closeEmptyRows(counting: screen.shown)
        window.panelEdit = PanelEditDraft(projectID: project.id, arrangement: editable)
    }

    /// Ends Edit Panels in `window`: Done, Escape, or a switch to another
    /// project or tab. A changed arrangement goes to `panels.yaml`.
    func endEditingPanels(in window: WindowState) {
        guard let draft = window.panelEdit else { return }
        window.panelEdit = nil
        guard draft.hasChanges else { return }
        writePanels(draft.arrangement)
    }

    /// Ends the edit of every window: before another edit or a write starts,
    /// and at quit (`persistForTermination`).
    func endEveryPanelEdit() {
        for window in windowRegistry.windows where window.panelEdit != nil {
            endEditingPanels(in: window)
        }
    }

    /// Applies `change` to the draft of `window`.
    func editPanels(in window: WindowState, _ change: (inout PanelArrangement) -> Void) {
        guard var draft = window.panelEdit else { return }
        change(&draft.arrangement)
        window.panelEdit = draft
    }

    /// Remove Panel: from the draft while `window` edits, else at once to
    /// `panels.yaml`, from the arrangement that the screen of `project` shows.
    func removePanel(_ id: String, of project: Project, in window: WindowState) {
        if window.panelEdit != nil {
            let shown = ProjectPanelGrid.screen(for: project, appState: self, window: window).shown
            editPanels(in: window) { $0.removeFromScreen(id, shown: shown) }
            return
        }
        endEveryPanelEdit()
        panelLayout.reloadIfChanged()
        guard !panelLayout.isInvalid else {
            presentToast(
                String(localized: "Cannot remove the panel"),
                subtitle: String(localized: "Correct the errors in \(PanelLayoutStore.filename) first.")
            )
            return
        }
        let screen = ProjectPanelGrid.screen(for: project, appState: self)
        var arrangement = screen.editable
        arrangement.removeFromScreen(id, shown: screen.shown)
        writePanels(arrangement)
    }

    private func writePanels(_ arrangement: PanelArrangement) {
        do {
            try panelLayout.write(arrangement)
        } catch {
            logger
                .error("cannot write \(PanelLayoutStore.filename, privacy: .public): \(EnglishErrorText.describe(error), privacy: .public)")
            presentToast(String(localized: "Cannot save the panels"), subtitle: error.localizedDescription)
        }
    }
}

/// What the bottom right of a project screen shows (`PanelScreenBar`).
enum PanelScreenButtons: Equatable {
    /// Customize, which starts Edit Panels.
    case customize
    /// Add Panel and Done.
    case editing
}

extension AppState {
    /// The buttons of `project`'s screen in `window`: none when the window
    /// does not show that project screen, and no Customize while the screen
    /// has no panel ("No Panels" has its own Edit Panels button).
    func panelScreenButtons(for project: Project, in window: WindowState, hasPanels: Bool) -> PanelScreenButtons? {
        guard projectWithPanels(in: window)?.id == project.id else { return nil }
        if window.panelEdit?.projectID == project.id { return .editing }
        return hasPanels ? .customize : nil
    }
}
