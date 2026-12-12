import Foundation
@testable import Macterm
import Testing

/// Edit Panels in a window (`AppState+PanelEditing`): when an edit starts,
/// when its end writes `panels.yaml`, and that one window edits at a time.
@MainActor
struct AppStatePanelEditingTests {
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

    private func stored(_ state: AppState) -> PanelArrangement? {
        guard case let .file(arrangement, _) = state.panelLayout.store.read() else { return nil }
        return arrangement
    }

    @Test
    func an_edit_starts_on_the_project_screen_only() {
        let (state, project, window) = screen()
        #expect(state.projectWithPanels(in: window)?.id == project.id)
        state.beginEditingPanels(in: window)
        #expect(window.panelEdit?.projectID == project.id)

        let other = WindowState(activeProjectID: project.id)
        state.registerWindow(other)
        // The window shows the project's tab, not its screen.
        #expect(state.projectWithPanels(in: other) == nil)
        state.beginEditingPanels(in: other)
        #expect(other.panelEdit == nil)
    }

    @Test
    func an_edit_with_no_change_writes_no_file() {
        let (state, _, window) = screen()
        state.beginEditingPanels(in: window)
        state.endEditingPanels(in: window)
        #expect(window.panelEdit == nil)
        #expect(!FileManager.default.fileExists(atPath: state.panelLayout.store.fileURL.path))
    }

    @Test
    func the_end_of_an_edit_writes_the_draft() {
        let (state, _, window) = screen()
        state.beginEditingPanels(in: window)
        state.editPanels(in: window) { $0.removeFromScreen(PanelOffer.shortcuts.id) }
        // Nothing is written while the edit goes on.
        #expect(stored(state) == nil)
        state.endEditingPanels(in: window)
        let written = stored(state)
        #expect(written != nil)
        #expect(written?.screen.contains { $0.panel == PanelOffer.shortcuts.id } == false)
        #expect(written?.seen.contains(PanelOffer.shortcuts.id) == true)
        #expect(state.panelLayout.stored == written)
    }

    @Test
    func a_second_window_ends_the_first_edit_before_it_starts() {
        let (state, project, first) = screen()
        state.beginEditingPanels(in: first)
        state.editPanels(in: first) { $0.removeFromScreen(PanelOffer.shortcuts.id) }

        let second = WindowState(activeProjectID: project.id)
        state.registerWindow(second)
        state.showProjectScreen(project, in: second)
        state.beginEditingPanels(in: second)

        #expect(first.panelEdit == nil)
        #expect(stored(state)?.screen.contains { $0.panel == PanelOffer.shortcuts.id } == false)
        // The second edit starts from what the first wrote.
        #expect(second.panelEdit?.arrangement == state.panelLayout.stored)
    }

    @Test
    func remove_panel_outside_edit_mode_writes_at_once() {
        let (state, project, window) = screen()
        state.removePanel(PanelOffer.project.id, of: project, in: window)
        #expect(window.panelEdit == nil)
        #expect(stored(state)?.screen.contains { $0.panel == PanelOffer.project.id } == false)
    }

    @Test
    func a_file_that_does_not_read_is_not_written_over() throws {
        let (state, project, window) = screen()
        let text = "screen: ["
        try FileManager.default.createDirectory(at: state.panelLayout.store.directoryURL, withIntermediateDirectories: true)
        try text.write(to: state.panelLayout.store.fileURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: 10)],
            ofItemAtPath: state.panelLayout.store.fileURL.path
        )

        state.beginEditingPanels(in: window)
        #expect(window.panelEdit == nil)
        state.removePanel(PanelOffer.project.id, of: project, in: window)
        #expect(try String(contentsOf: state.panelLayout.store.fileURL, encoding: .utf8) == text)
    }

    @Test
    func customize_shows_on_the_project_screen_and_done_while_editing() {
        let (state, project, window) = screen()
        #expect(state.panelScreenButtons(for: project, in: window, hasPanels: true) == .customize)
        // "No Panels" has its own button.
        #expect(state.panelScreenButtons(for: project, in: window, hasPanels: false) == nil)
        state.beginEditingPanels(in: window)
        #expect(state.panelScreenButtons(for: project, in: window, hasPanels: true) == .editing)
        #expect(state.panelScreenButtons(for: project, in: window, hasPanels: false) == .editing)
        state.endEditingPanels(in: window)
        #expect(state.panelScreenButtons(for: project, in: window, hasPanels: true) == .customize)
    }

    @Test
    func a_window_with_no_project_screen_has_no_button() {
        let (state, project, _) = screen()
        let other = WindowState(activeProjectID: project.id)
        state.registerWindow(other)
        #expect(state.panelScreenButtons(for: project, in: other, hasPanels: true) == nil)
    }
}
