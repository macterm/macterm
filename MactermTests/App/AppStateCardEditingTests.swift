import Foundation
@testable import Macterm
import Testing

/// Edit Cards in a window (`AppState+CardEditing`): when an edit starts,
/// when its end writes `cards.yaml`, and that one window edits at a time.
@MainActor
struct AppStateCardEditingTests {
    /// A window on the project screen of a new project.
    private func screen() -> (AppState, Project, WindowState) {
        let state = TestModel.appState()
        let project = TestModel.project(state)
        let window = WindowState(activeProjectID: project.id)
        state.registerWindow(window)
        state.noteKeyWindow(window)
        state.showProjectScreen(project, in: window)
        return (state, project, window)
    }

    private func stored(_ state: AppState) -> CardArrangement? {
        guard case let .file(arrangement, _) = state.cardLayout.store.read() else { return nil }
        return arrangement
    }

    @Test
    func an_edit_starts_on_the_project_screen_only() {
        let (state, project, window) = screen()
        #expect(state.projectWithCards(in: window)?.id == project.id)
        state.beginEditingCards(in: window)
        #expect(window.cardEdit?.projectID == project.id)

        let other = WindowState(activeProjectID: project.id)
        state.registerWindow(other)
        // The window shows the project's tab, not its screen.
        #expect(state.projectWithCards(in: other) == nil)
        state.beginEditingCards(in: other)
        #expect(other.cardEdit == nil)
    }

    @Test
    func an_edit_with_no_change_writes_no_file() {
        let (state, _, window) = screen()
        state.beginEditingCards(in: window)
        state.endEditingCards(in: window)
        #expect(window.cardEdit == nil)
        #expect(!FileManager.default.fileExists(atPath: state.cardLayout.store.fileURL.path))
    }

    @Test
    func the_end_of_an_edit_writes_the_draft() {
        let (state, _, window) = screen()
        state.beginEditingCards(in: window)
        state.editCards(in: window) { $0.removeFromScreen(CardOffer.shortcuts.id) }
        // Nothing is written while the edit goes on.
        #expect(stored(state) == nil)
        state.endEditingCards(in: window)
        let written = stored(state)
        #expect(written != nil)
        #expect(written?.screen.contains { $0.card == CardOffer.shortcuts.id } == false)
        #expect(written?.seen.contains(CardOffer.shortcuts.id) == true)
        #expect(state.cardLayout.stored == written)
    }

    @Test
    func a_second_window_ends_the_first_edit_before_it_starts() {
        let (state, project, first) = screen()
        state.beginEditingCards(in: first)
        state.editCards(in: first) { $0.removeFromScreen(CardOffer.shortcuts.id) }

        let second = WindowState(activeProjectID: project.id)
        state.registerWindow(second)
        state.showProjectScreen(project, in: second)
        state.beginEditingCards(in: second)

        #expect(first.cardEdit == nil)
        #expect(stored(state)?.screen.contains { $0.card == CardOffer.shortcuts.id } == false)
        // The second edit starts from what the first wrote.
        #expect(second.cardEdit?.arrangement == state.cardLayout.stored)
    }

    @Test
    func remove_card_outside_edit_mode_writes_at_once() {
        let (state, project, window) = screen()
        state.removeCard(CardOffer.project.id, of: project, in: window)
        #expect(window.cardEdit == nil)
        #expect(stored(state)?.screen.contains { $0.card == CardOffer.project.id } == false)
    }

    @Test
    func a_file_that_does_not_read_is_not_written_over() throws {
        let (state, project, window) = screen()
        let text = "screen: ["
        try FileManager.default.createDirectory(at: state.cardLayout.store.directoryURL, withIntermediateDirectories: true)
        try text.write(to: state.cardLayout.store.fileURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: 10)],
            ofItemAtPath: state.cardLayout.store.fileURL.path
        )

        state.beginEditingCards(in: window)
        #expect(window.cardEdit == nil)
        state.removeCard(CardOffer.project.id, of: project, in: window)
        #expect(try String(contentsOf: state.cardLayout.store.fileURL, encoding: .utf8) == text)
    }

    @Test
    func customize_shows_on_the_project_screen_and_done_while_editing() {
        let (state, project, window) = screen()
        #expect(state.cardScreenButtons(for: project, in: window, hasCards: true) == .customize)
        // "No Cards" has its own button.
        #expect(state.cardScreenButtons(for: project, in: window, hasCards: false) == nil)
        state.beginEditingCards(in: window)
        #expect(state.cardScreenButtons(for: project, in: window, hasCards: true) == .editing)
        #expect(state.cardScreenButtons(for: project, in: window, hasCards: false) == .editing)
        state.endEditingCards(in: window)
        #expect(state.cardScreenButtons(for: project, in: window, hasCards: true) == .customize)
    }

    @Test
    func a_window_with_no_project_screen_has_no_button() {
        let (state, project, _) = screen()
        let other = WindowState(activeProjectID: project.id)
        state.registerWindow(other)
        #expect(state.cardScreenButtons(for: project, in: other, hasCards: true) == nil)
    }

    /// A window on a tab of a new project, with Project Insights open.
    private func insights() -> (AppState, Project, WindowState) {
        let state = TestModel.appState()
        let project = TestModel.project(state)
        let window = WindowState(activeProjectID: project.id)
        state.registerWindow(window)
        state.noteKeyWindow(window)
        state.showsInsights = { _ in true }
        return (state, project, window)
    }

    @Test
    func an_edit_starts_on_project_insights_over_a_tab() {
        let (state, project, window) = insights()
        #expect(state.projectWithCards(in: window) == nil)
        #expect(state.projectWithEditableCards(in: window)?.id == project.id)
        state.beginEditingCards(in: window)
        #expect(window.cardEdit?.projectID == project.id)
        // No Customize on a screen that the window does not show.
        #expect(state.cardScreenButtons(for: project, in: window, hasCards: true) == nil)
    }

    @Test
    func no_edit_starts_with_neither_the_screen_nor_insights() {
        let (state, _, window) = insights()
        state.showsInsights = { _ in false }
        #expect(state.projectWithEditableCards(in: window) == nil)
        state.beginEditingCards(in: window)
        #expect(window.cardEdit == nil)
    }

    @Test
    func the_end_of_an_insights_edit_writes_the_order() {
        let (state, _, window) = insights()
        state.beginEditingCards(in: window)
        state.editCards(in: window) { arrangement in
            let shown = arrangement.insightsShown(drawing: [])
            arrangement.moveInInsights(CardOffer.recent.id, to: 0, among: shown)
        }
        #expect(stored(state) == nil)
        state.endEditingCards(in: window)
        #expect(stored(state)?.insights == [CardOffer.recent.id, CardOffer.summary.id, CardOffer.suggested.id, CardOffer.git.id])
    }

    @Test
    func a_switch_to_another_project_ends_an_insights_edit() {
        let (state, _, window) = insights()
        state.beginEditingCards(in: window)
        state.editCards(in: window) { $0.removeFromInsights(CardOffer.recent.id) }
        let other = TestModel.project(state, name: "other")
        window.activeProjectID = other.id
        state.endEditingCardsIfHidden(in: window)
        #expect(window.cardEdit == nil)
        #expect(stored(state)?.insights.contains(CardOffer.recent.id) == false)
    }

    @Test
    func an_insights_edit_does_not_move_the_screen_cards() {
        let (state, _, window) = insights()
        // A stored screen with an empty row above Shortcuts.
        let stored = CardArrangement(
            screen: [
                .init(card: CardOffer.project.id, size: .wide, cell: .init(column: 0, row: 0)),
                .init(card: CardOffer.shortcuts.id, size: .wide, cell: .init(column: 0, row: 3)),
            ],
            insights: [CardOffer.summary.id, CardOffer.git.id],
            seen: CardOffer.builtIn.map(\.id)
        )
        try? state.cardLayout.write(stored)
        state.beginEditingCards(in: window)
        state.editCards(in: window) { $0.removeFromInsights(CardOffer.git.id) }
        state.endEditingCards(in: window)
        #expect(self.stored(state)?.screen == stored.screen)
    }

    @Test
    func closing_insights_ends_its_edit_and_keeps_the_screen_edit() {
        let (state, project, window) = insights()
        state.beginEditingCards(in: window)
        state.editCards(in: window) { $0.removeFromInsights(CardOffer.git.id) }
        state.showsInsights = { _ in false }
        state.endEditingCardsIfHidden(in: window)
        #expect(window.cardEdit == nil)
        #expect(stored(state)?.insights.contains(CardOffer.git.id) == false)

        // On the project screen, a closed panel does not end the edit.
        state.showProjectScreen(project, in: window)
        state.beginEditingCards(in: window)
        state.endEditingCardsIfHidden(in: window)
        #expect(window.cardEdit?.projectID == project.id)
    }

    @Test
    func remove_card_from_insights_outside_edit_mode_writes_at_once() {
        let (state, project, window) = insights()
        state.removeCard(CardOffer.summary.id, from: .insights, of: project, in: window)
        let written = stored(state)
        #expect(written?.insights.contains(CardOffer.summary.id) == false)
        #expect(written?.seen.contains(CardOffer.summary.id) == true)
        // The screen keeps its cards.
        #expect(written?.screen.contains { $0.card == CardOffer.project.id } == true)
    }
}
