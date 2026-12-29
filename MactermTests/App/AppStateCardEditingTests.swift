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

    /// Where each card draws in a window of four columns, as the menu of a
    /// card reads it (`ProjectCardGrid.drawn`).
    private func drawn(_ state: AppState, _ project: Project, _ window: WindowState) -> [String: CardLattice.Area] {
        let screen = ProjectCardGrid.screen(for: project, appState: state, window: window)
        let layout = ProjectScreenGrid.layout(screen.placed, width: ProjectScreenGrid.length(4))
        return Dictionary(layout.frames.compactMap { frame in frame.area.map { (frame.card, $0) } }) { first, _ in first }
    }

    private func addCPU(_ state: AppState, _ project: Project, _ window: WindowState) {
        state.changeCards(of: project, in: window, failure: "") { $0.addToScreen(CardOffer.cpu, size: .medium, shown: $1) }
    }

    @Test
    func a_size_outside_edit_mode_writes_at_once() {
        let (state, project, window) = screen()
        addCPU(state, project, window)
        #expect(stored(state)?.screen.first { $0.card == CardOffer.cpu.id }?.size == .medium)

        let drawn = drawn(state, project, window)
        state.changeCards(of: project, in: window, failure: "") { arrangement, _ in
            arrangement.resize(CardOffer.cpu.id, to: .small, columns: 4, drawn: drawn)
        }
        #expect(window.cardEdit == nil)
        #expect(stored(state)?.screen.first { $0.card == CardOffer.cpu.id }?.size == .small)
        #expect(state.cardLayout.stored == stored(state))
    }

    @Test
    func a_move_outside_edit_mode_writes_at_once() throws {
        let (state, project, window) = screen()
        addCPU(state, project, window)
        let drawn = drawn(state, project, window)
        let before = try #require(stored(state))
        let direction = try #require(CardMoveDirection.allCases.first {
            before.place(of: CardOffer.cpu.id, moved: $0, columns: 4, drawn: drawn) != nil
        })
        let cell = before.place(of: CardOffer.cpu.id, moved: direction, columns: 4, drawn: drawn)

        state.changeCards(of: project, in: window, failure: "") { arrangement, _ in
            arrangement.move(CardOffer.cpu.id, direction, columns: 4, drawn: drawn)
        }
        #expect(window.cardEdit == nil)
        let after = try #require(stored(state))
        let moved = try #require(cell)
        #expect(after != before)
        #expect(after == before.placing(CardOffer.cpu.id, at: moved, shown: Set(drawn.keys)))
    }

    @Test
    func a_change_that_changes_nothing_writes_no_file() {
        let (state, project, window) = screen()
        state.changeCards(of: project, in: window, failure: "") { _, _ in }
        #expect(!FileManager.default.fileExists(atPath: state.cardLayout.store.fileURL.path))
    }

    @Test
    func a_change_outside_edit_mode_ends_the_edit_of_another_window() {
        let (state, project, first) = screen()
        state.beginEditingCards(in: first)
        state.editCards(in: first) { $0.removeFromScreen(CardOffer.shortcuts.id) }

        let second = WindowState(activeProjectID: project.id)
        state.registerWindow(second)
        state.showProjectScreen(project, in: second)
        addCPU(state, project, second)

        #expect(first.cardEdit == nil)
        #expect(second.cardEdit == nil)
        let written = stored(state)
        // The change starts from what the edit of the first window wrote.
        #expect(written?.screen.contains { $0.card == CardOffer.shortcuts.id } == false)
        #expect(written?.screen.contains { $0.card == CardOffer.cpu.id } == true)
    }

    @Test
    func a_change_in_edit_mode_changes_only_the_draft() {
        let (state, project, window) = screen()
        state.beginEditingCards(in: window)
        addCPU(state, project, window)
        #expect(stored(state) == nil)
        #expect(window.cardEdit?.arrangement.screen.contains { $0.card == CardOffer.cpu.id } == true)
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
}
