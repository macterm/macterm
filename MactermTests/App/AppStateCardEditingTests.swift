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

    /// A size change of a card with `at:` changes what it draws and what
    /// runs at once, in the draft of the window that edits (issue 1365).
    /// Only the node that shows runs.
    @Test
    func a_size_change_draws_and_runs_the_node_of_the_new_size() throws {
        let (state, project, window) = screen()
        let folder = state.customPalettes.extensionsURL.appending(path: "t", directoryHint: .isDirectory)
        let palettes = folder.appending(path: "palettes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: palettes, withIntermediateDirectories: true)
        try """
        name: T
        description: D
        cards:
          - { name: Items, palette: p, node: all, size: large, at: { small: { node: count, template: stats } } }
        """.write(to: folder.appending(path: "extension.yaml"), atomically: true, encoding: .utf8)
        try """
        name: P
        nodes:
          root: { list: ls, action: { copy: . } }
          all: { list: ls, action: { copy: . } }
          count: { list: ls, title: .label, detail: .count, action: { copy: .count } }
        """.write(to: palettes.appending(path: "p.yaml"), atomically: true, encoding: .utf8)
        state.customPalettes.reload()

        func shown() throws -> ExtensionCard {
            let screen = ProjectCardGrid.screen(for: project, appState: state, window: window)
            #expect(screen.running == Array(screen.extensionCards.values), "only the node that shows runs")
            return try #require(screen.extensionCards["t/Items"])
        }
        state.beginEditingCards(in: window)
        #expect(try shown().node == "all")
        state.editCards(in: window) { $0.resize("t/Items", to: .small, columns: 4, drawn: [:]) }
        #expect(try shown().node == "count")
        #expect(try shown().template == .stats)
        state.editCards(in: window) { $0.resize("t/Items", to: .medium, columns: 4, drawn: [:]) }
        #expect(try shown().node == "all")
        #expect(try shown().template == .list)
    }

    @Test
    func a_window_with_no_project_screen_has_no_button() {
        let (state, project, _) = screen()
        let other = WindowState(activeProjectID: project.id)
        state.registerWindow(other)
        #expect(state.cardScreenButtons(for: project, in: other, hasCards: true) == nil)
    }
}
