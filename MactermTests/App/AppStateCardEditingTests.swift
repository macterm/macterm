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

    private func addCPU(_ state: AppState, _ project: Project, _ window: WindowState) {
        state.changeCards(of: project, in: window, failure: "") { $0.addToScreen(CardOffer.cpu, size: .medium, shown: $1.shown) }
    }

    private func card(_ id: String, in arrangement: CardArrangement?) -> CardArrangement.Placed? {
        arrangement?.screen.first { $0.card == id }
    }

    @Test
    func a_size_outside_edit_mode_writes_at_once() {
        let (state, project, window) = screen()
        addCPU(state, project, window)
        #expect(card(CardOffer.cpu.id, in: stored(state))?.size == .medium)

        state.changeCards(of: project, in: window, columns: 4, failure: "") {
            $0.resize(CardOffer.cpu.id, to: .small, columns: 4, drawn: $1.drawn)
        }
        #expect(window.cardEdit == nil)
        #expect(card(CardOffer.cpu.id, in: stored(state))?.size == .small)
        #expect(state.cardLayout.stored == stored(state))
    }

    @Test
    func a_move_outside_edit_mode_writes_at_once() throws {
        let (state, project, window) = screen()
        addCPU(state, project, window)
        let drawn = ProjectCardGrid.screen(for: project, appState: state).drawn(columns: 4)
        let before = try #require(stored(state))
        let direction = try #require(CardMoveDirection.allCases.first {
            before.place(of: CardOffer.cpu.id, moved: $0, columns: 4, drawn: drawn) != nil
        })
        let cell = try #require(before.place(of: CardOffer.cpu.id, moved: direction, columns: 4, drawn: drawn))

        state.changeCards(of: project, in: window, columns: 4, failure: "") {
            $0.move(CardOffer.cpu.id, direction, columns: 4, drawn: $1.drawn)
        }
        #expect(window.cardEdit == nil)
        let after = try #require(stored(state))
        #expect(after != before)
        #expect(after == before.placing(CardOffer.cpu.id, at: cell, shown: Set(drawn.keys)))
    }

    /// A card that draws nothing keeps its stored row, and the screen draws
    /// no hole for it. A size outside edit mode starts from the rows that
    /// the screen draws, as an edit does (`ProjectCardGrid.Screen.forEdit`).
    @Test
    func a_size_outside_edit_mode_counts_only_the_drawn_rows() throws {
        let (state, project, window) = screen()
        let hidden = "nobody/hidden"
        let arrangement = CardArrangement(
            screen: [
                .init(card: hidden, size: .medium, cell: .init(column: 0, row: 0)),
                .init(card: CardOffer.cpu.id, size: .medium, cell: .init(column: 0, row: 2)),
                .init(card: CardOffer.memory.id, size: .medium, cell: .init(column: 0, row: 4)),
            ],
            insights: [],
            seen: CardOffer.builtIn.map(\.id) + [hidden]
        )
        try state.cardLayout.write(arrangement)
        let screen = ProjectCardGrid.screen(for: project, appState: state)
        #expect(!screen.shown.contains(hidden))
        let drawnBefore = try #require(screen.drawn(columns: 4)[CardOffer.memory.id])

        state.changeCards(of: project, in: window, columns: 4, failure: "") {
            $0.resize(CardOffer.memory.id, to: .small, columns: 4, drawn: $1.drawn)
        }
        let memory = try #require(card(CardOffer.memory.id, in: stored(state)))
        #expect(memory.size == .small)
        // It stays under CPU, where it drew.
        #expect(memory.cell == drawnBefore.cell)
    }

    /// The places of a change are read after the edit of another window
    /// ends: a card that the edit added takes its place.
    @Test
    func a_change_outside_edit_mode_counts_the_cards_of_another_windows_edit() throws {
        let (state, project, first) = screen()
        state.changeCards(of: project, in: first, failure: "") { arrangement, _ in
            arrangement.removeFromScreen(CardOffer.project.id)
            arrangement.removeFromScreen(CardOffer.shortcuts.id)
            arrangement.addToScreen(CardOffer.cpu, size: .small)
        }
        state.beginEditingCards(in: first)
        state.editCards(in: first) { $0.addToScreen(CardOffer.memory, size: .small) }

        let second = WindowState(activeProjectID: project.id)
        state.registerWindow(second)
        state.showProjectScreen(project, in: second)
        state.changeCards(of: project, in: second, columns: 4, failure: "") {
            $0.resize(CardOffer.cpu.id, to: .large, columns: 4, drawn: $1.drawn)
        }

        let written = try #require(stored(state))
        let cpu = try #require(card(CardOffer.cpu.id, in: written))
        let memory = try #require(card(CardOffer.memory.id, in: written))
        #expect(cpu.size == .large)
        #expect(!cpu.area.overlaps(memory.area))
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
        // No extension card is on the screen by default (issue 1369): the
        // draft of a first edit has none, and the gallery offers it.
        #expect(window.cardEdit?.arrangement.screen.map(\.card) == CardOffer.defaultScreen.map(\.id))
        let first = ProjectCardGrid.screen(for: project, appState: state, window: window)
        #expect(!first.placed.contains { $0.card == "t/Items" })
        #expect(first.running.isEmpty)
        #expect(first.installed.contains { $0.id == "t/Items" })
        let offer = try #require(ExtensionCard.read(state.customPalettes).cards.first { $0.id == "t/Items" }?.offer)
        state.editCards(in: window) { $0.addToScreen(offer, size: .large) }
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
