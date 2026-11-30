import Foundation
@testable import Macterm
import Testing

/// The app actions that the server relays (`AppActions`): each one runs the
/// v1 verb of `ControlHandler` and answers with the protocol's types.
@MainActor
struct AppActionsTests {
    private typealias Proto = MactermProtocol

    private func makeActions() -> AppActions {
        let appState = TestModel.appState()
        let projectStore = TestModel.projectStore(appState)
        return AppActions(handler: ControlHandler(appState: appState, projectStore: projectStore) { _, _ in .unreachable })
    }

    @Test
    func tutor_render_answers_the_text_of_the_topic_with_the_request_id() async throws {
        let response = await makeActions().respond(to: Proto.Request(
            id: 7,
            method: Proto.TutorRender.self,
            args: .init(topic: "pinned", styled: false)
        ))
        #expect(response.re == 7)
        let result = try response.result(of: Proto.TutorRender.self)
        #expect(result.topic == "pinned")
        #expect(!result.text.isEmpty)
    }

    @Test
    func a_v1_error_keeps_its_message_and_its_action_as_the_hint() async {
        let actions = makeActions()
        let unknownTopic = await actions.respond(to: Proto.Request(
            id: 1,
            method: Proto.TutorRender.self,
            args: .init(topic: "nope", styled: false)
        ))
        #expect(unknownTopic.err?.code == "invalid_args")
        #expect(unknownTopic.err?.hint?.contains("known topics") == true)

        let noWindow = await actions.respond(to: Proto.Request(id: 2, method: Proto.WindowFocus.self, args: .init(window: "9")))
        #expect(noWindow.err?.code == "not_found")
        #expect(noWindow.err?.message == "no window \"9\"")
        #expect(noWindow.err?.hint == "run `macterm window list` for open windows")
    }

    @Test
    func a_request_that_does_not_decode_or_that_no_action_has_fails() async {
        let actions = makeActions()
        // `window.focus` needs `window`.
        let missing = await actions.respond(to: Proto.Request(id: 3, m: Proto.WindowFocus.name, a: nil))
        #expect(missing.err?.code == "invalid_args")
        let unknown = await actions.respond(to: Proto.Request(id: 4, m: "session.list", a: nil))
        #expect(unknown.err?.code == "unknown_method")
    }

    @Test
    func widget_list_and_palette_list_answer_lists() async throws {
        let actions = makeActions()
        let widgets = await actions.respond(to: Proto.Request(id: 5, method: Proto.WidgetList.self, args: .init()))
        #expect(try widgets.result(of: Proto.WidgetList.self).widgets.isEmpty)
        let palettes = await actions.respond(to: Proto.Request(id: 6, method: Proto.PaletteList.self, args: .init()))
        #expect(throws: Never.self) { try palettes.result(of: Proto.PaletteList.self) }
    }
}
