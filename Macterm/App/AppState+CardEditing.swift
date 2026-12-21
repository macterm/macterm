import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "CardEditing")

/// Edit Cards (design 018 §3, §4): one window edits the cards of its project
/// screen and of its Project Insights panel. The edit is a draft of that
/// window (`WindowState.cardEdit`).
/// Its end writes `cards.yaml`, and then every window shows the change.
///
/// One window edits at a time. The draft is the whole arrangement, so a
/// second draft would write over the first at its end. A start in another
/// window, and a Remove Card outside edit mode, therefore end the edit
/// that goes on first, and start from what it wrote.
extension AppState {
    /// The project whose cards `window` shows now: its project screen, or a
    /// project of the tree with no tabs. nil while the window shows a tab.
    func projectWithCards(in window: WindowState) -> Project? {
        guard let id = window.activeProjectID, let project = model.project(id), project.isTreeProject,
              selectedTab(for: id, in: window) == nil
        else { return nil }
        return project
    }

    /// The project whose cards `window` can edit: the project of its
    /// project screen (`projectWithCards(in:)`), else the project of its
    /// Project Insights panel. nil when the window shows neither.
    func projectWithEditableCards(in window: WindowState) -> Project? {
        if let project = projectWithCards(in: window) { return project }
        guard showsInsights(window), let id = window.activeProjectID, let project = model.project(id),
              ProjectMemory.covers(project)
        else { return nil }
        return project
    }

    /// Starts Edit Cards in `window`. A `cards.yaml` that does not read
    /// is not written over: the toast says so, and nothing starts.
    func beginEditingCards(in window: WindowState) {
        guard window.cardEdit == nil, let project = projectWithEditableCards(in: window) else { return }
        endEveryCardEdit()
        cardLayout.reloadIfChanged()
        guard !cardLayout.isInvalid else {
            presentToast(
                String(localized: "Cannot edit the cards"),
                subtitle: String(localized: "Correct the errors in \(CardLayoutStore.filename) first.")
            )
            return
        }
        // The draft starts with the rows that the screen draws: a card that
        // draws nothing covers no row (`CardArrangement.closeEmptyRows`).
        // Only while the window shows the screen: an edit of Insights alone
        // must not move the screen's cards.
        let screen = ProjectCardGrid.screen(for: project, appState: self)
        var editable = screen.editable
        if projectWithCards(in: window)?.id == project.id {
            editable.closeEmptyRows(counting: screen.shown)
        }
        window.cardEdit = CardEditDraft(projectID: project.id, arrangement: editable)
    }

    /// Ends Edit Cards in `window`: Done, Escape, or a switch to another
    /// project or tab. A changed arrangement goes to `cards.yaml`.
    func endEditingCards(in window: WindowState) {
        guard let draft = window.cardEdit else { return }
        window.cardEdit = nil
        guard draft.hasChanges else { return }
        writeCards(draft.arrangement)
    }

    /// Ends the edit of `window` when the window shows neither the project
    /// screen nor the Project Insights panel of the edited project: the
    /// panel closed, or the window went to another project.
    func endEditingCardsIfHidden(in window: WindowState) {
        guard let draft = window.cardEdit, projectWithEditableCards(in: window)?.id != draft.projectID else { return }
        endEditingCards(in: window)
    }

    /// Ends the edit of every window: before another edit or a write starts,
    /// and at quit (`persistForTermination`).
    func endEveryCardEdit() {
        for window in windowRegistry.windows where window.cardEdit != nil {
            endEditingCards(in: window)
        }
    }

    /// Applies `change` to the draft of `window`.
    func editCards(in window: WindowState, _ change: (inout CardArrangement) -> Void) {
        guard var draft = window.cardEdit else { return }
        change(&draft.arrangement)
        window.cardEdit = draft
    }

    /// Remove Card: from the draft while `window` edits, else at once to
    /// `cards.yaml`, from the arrangement that the screen of `project` shows.
    /// `place` is the project screen or Project Insights.
    func removeCard(_ id: String, from place: CardPlace = .screen, of project: Project, in window: WindowState) {
        if window.cardEdit != nil {
            let shown = ProjectCardGrid.screen(for: project, appState: self, window: window).shown
            editCards(in: window) { $0.remove(id, from: place, shown: shown) }
            return
        }
        endEveryCardEdit()
        cardLayout.reloadIfChanged()
        guard !cardLayout.isInvalid else {
            presentToast(
                String(localized: "Cannot remove the card"),
                subtitle: String(localized: "Correct the errors in \(CardLayoutStore.filename) first.")
            )
            return
        }
        let screen = ProjectCardGrid.screen(for: project, appState: self)
        var arrangement = screen.editable
        arrangement.remove(id, from: place, shown: screen.shown)
        writeCards(arrangement)
    }

    private func writeCards(_ arrangement: CardArrangement) {
        do {
            try cardLayout.write(arrangement)
        } catch {
            logger
                .error("cannot write \(CardLayoutStore.filename, privacy: .public): \(EnglishErrorText.describe(error), privacy: .public)")
            presentToast(String(localized: "Cannot save the cards"), subtitle: error.localizedDescription)
        }
    }
}

/// What the bottom right of a project screen shows (`CardScreenBar`).
enum CardScreenButtons: Equatable {
    /// Customize, which starts Edit Cards.
    case customize
    /// Add Card and Done.
    case editing
}

extension AppState {
    /// The buttons of `project`'s screen in `window`: none when the window
    /// does not show that project screen, and no Customize while the screen
    /// has no card ("No Cards" has its own Edit Cards button).
    func cardScreenButtons(for project: Project, in window: WindowState, hasCards: Bool) -> CardScreenButtons? {
        guard projectWithCards(in: window)?.id == project.id else { return nil }
        if window.cardEdit?.projectID == project.id { return .editing }
        return hasCards ? .customize : nil
    }
}
