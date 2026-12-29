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
        let screen = ProjectCardGrid.screen(for: project, appState: self)
        window.cardEdit = CardEditDraft(projectID: project.id, arrangement: screen.forEdit)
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
    /// `cards.yaml` at once and starts no edit (Ethan, issue 1364). An edit
    /// in another window ends first and writes what it changed, and the
    /// change starts from the arrangement that the screen of `project` shows
    /// after it (`ProjectCardGrid.Screen.forEdit`), as an edit does.
    /// `change` gets the cards that the screen draws, and where each draws
    /// in a window of `columns` columns, read after that end: the place of
    /// the menu's draw can be old. A change that changes nothing writes no
    /// file. A `cards.yaml` that does not read is not written over: the
    /// toast with `failure` says so.
    func changeCards(
        of project: Project,
        in window: WindowState,
        columns: Int? = nil,
        failure: String,
        _ change: (inout CardArrangement, CardChange) -> Void
    ) {
        if window.cardEdit != nil {
            let screen = ProjectCardGrid.screen(for: project, appState: self, window: window)
            let context = CardChange(screen: screen, columns: columns)
            editCards(in: window) { change(&$0, context) }
            return
        }
        endEveryCardEdit()
        cardLayout.reloadIfChanged()
        guard !cardLayout.isInvalid else {
            presentToast(failure, subtitle: String(localized: "Correct the errors in \(CardLayoutStore.filename) first."))
            return
        }
        let screen = ProjectCardGrid.screen(for: project, appState: self)
        let start = screen.forEdit
        var arrangement = start
        change(&arrangement, CardChange(screen: screen, columns: columns))
        guard arrangement != start else { return }
        writeCards(arrangement)
    }

    /// Remove Card (`changeCards`).
    func removeCard(_ id: String, of project: Project, in window: WindowState) {
        changeCards(of: project, in: window, failure: String(localized: "Cannot remove the card")) {
            $0.removeFromScreen(id, shown: $1.shown)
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

/// What a change of the menu of a card reads from the screen
/// (`AppState.changeCards`).
struct CardChange {
    /// The cards that the screen draws.
    let shown: Set<String>
    /// Where each card draws in the window, for a size and a move. Empty
    /// with no number of columns (Remove Card).
    let drawn: [String: CardLattice.Area]

    init(screen: ProjectCardGrid.Screen, columns: Int?) {
        shown = screen.shown
        drawn = columns.map { screen.drawn(columns: $0) } ?? [:]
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
