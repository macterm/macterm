import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "CardEditing")

/// Edit Cards (design 018 §3): one window edits the cards of its project
/// screen. The edit is a draft of that window (`WindowState.cardEdit`).
/// Its end writes `cards.yaml`, and then every window shows the change.
///
/// One window edits at a time. The draft is the whole arrangement, so a
/// second draft would write over the first at its end. A start in another
/// window, and a change from a card's menu outside edit mode
/// (`changeCards`), therefore end the edit that goes on first, and start
/// from what it wrote.
extension AppState {
    /// The project whose cards `window` shows now: its project screen, or a
    /// project of the tree with no tabs. nil while the window shows a tab.
    func projectWithCards(in window: WindowState) -> Project? {
        guard let id = window.activeProjectID, let project = model.project(id), project.isTreeProject,
              selectedTab(for: id, in: window) == nil
        else { return nil }
        return project
    }

    /// Starts Edit Cards in `window`. A `cards.yaml` that does not read
    /// is not written over: the toast says so, and nothing starts.
    func beginEditingCards(in window: WindowState) {
        guard window.cardEdit == nil, let project = projectWithCards(in: window) else { return }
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
        let screen = ProjectCardGrid.screen(for: project, appState: self)
        var editable = screen.editable
        editable.closeEmptyRows(counting: screen.shown)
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

    /// A change of the context menu of a card: a size, a move or Remove
    /// Card. While `window` edits, it changes the draft. Else it writes
    /// `cards.yaml` at once, from the arrangement that the screen of
    /// `project` shows, and starts no edit (Ethan, issue 1364). An edit in
    /// another window ends first and writes what it changed. `change` gets
    /// the cards that the screen draws. A change that changes nothing
    /// writes no file. A `cards.yaml` that does not read is not written
    /// over: the toast with `failure` says so.
    func changeCards(
        of project: Project,
        in window: WindowState,
        failure: String,
        _ change: (inout CardArrangement, _ shown: Set<String>) -> Void
    ) {
        if window.cardEdit != nil {
            let shown = ProjectCardGrid.screen(for: project, appState: self, window: window).shown
            editCards(in: window) { change(&$0, shown) }
            return
        }
        endEveryCardEdit()
        cardLayout.reloadIfChanged()
        guard !cardLayout.isInvalid else {
            presentToast(failure, subtitle: String(localized: "Correct the errors in \(CardLayoutStore.filename) first."))
            return
        }
        let screen = ProjectCardGrid.screen(for: project, appState: self)
        var arrangement = screen.editable
        change(&arrangement, screen.shown)
        guard arrangement != screen.editable else { return }
        writeCards(arrangement)
    }

    /// Remove Card (`changeCards`).
    func removeCard(_ id: String, of project: Project, in window: WindowState) {
        changeCards(of: project, in: window, failure: String(localized: "Cannot remove the card")) {
            $0.removeFromScreen(id, shown: $1)
        }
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
