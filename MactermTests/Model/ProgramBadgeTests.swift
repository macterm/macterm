@testable import Macterm
import Testing

struct ProgramBadgeTests {
    private typealias Record = MactermProtocol.ProgramRecord

    private func badge(
        _ state: MactermProtocol.ProgramState? = nil,
        kind: MactermProtocol.ProgramNeed? = nil,
        running: Bool = false,
        attention: MactermProtocol.Attention = .init()
    ) -> ProgramBadge? {
        ProgramBadge.badge(
            program: state.map { PaneProgramStatus(state: $0, kind: kind) },
            running: running,
            attention: attention
        )
    }

    // MARK: - Each state and kind

    @Test
    func each_state_and_kind_has_its_badge() {
        #expect(badge(.working) == .working)
        #expect(badge(.done, attention: .init(unseen: true)) == .done)
        #expect(badge(.error, attention: .init(unseen: true)) == .failed)
        #expect(badge(.blocked, kind: .permission) == .blocked(.permission))
        #expect(badge(.blocked, kind: .question) == .blocked(.question))
        #expect(badge(.blocked, kind: .auth) == .blocked(.auth))
        #expect(badge(.blocked) == .blocked(nil))
        #expect(badge(.idle) == nil)
        #expect(badge(.unknown) == nil)
    }

    @Test
    func each_badge_has_its_symbol() {
        #expect(ProgramBadge.working.symbolName == nil)
        #expect(ProgramBadge.done.symbolName == "checkmark.circle.fill")
        #expect(ProgramBadge.failed.symbolName == "xmark.circle.fill")
        #expect(ProgramBadge.blocked(.permission).symbolName == "hand.raised.circle.fill")
        #expect(ProgramBadge.blocked(.question).symbolName == "questionmark.circle.fill")
        #expect(ProgramBadge.blocked(.auth).symbolName == "lock.circle.fill")
        #expect(ProgramBadge.blocked(nil).symbolName == "exclamationmark.circle.fill")
        #expect(ProgramBadge.blocked(.unknown).symbolName == "exclamationmark.circle.fill")
    }

    @Test
    @MainActor
    func each_badge_has_its_theme_color() {
        #expect(ProgramBadge.working.color == nil)
        #expect(ProgramBadge.done.color == MactermTheme.doneDot)
        #expect(ProgramBadge.failed.color == MactermTheme.failure)
        #expect(ProgramBadge.blocked(.auth).color == MactermTheme.blocked)
        #expect(ProgramBadge.blocked(nil).color == MactermTheme.blocked)
    }

    // MARK: - No record

    @Test
    func a_pane_with_no_record_follows_its_plain_commands() {
        #expect(badge() == nil)
        #expect(badge(running: true) == .working)
        #expect(badge(attention: .init(unseen: true)) == .done)
        #expect(badge(attention: .init(unseen: true, failed: true)) == .failed)
        #expect(badge(attention: .init(bell: true)) == nil)
    }

    // MARK: - Precedence

    @Test
    func blocked_wins_over_a_run_that_goes_on() {
        #expect(badge(.blocked, kind: .question, running: true) == .blocked(.question))
        #expect(badge(.blocked, attention: .init(unseen: true, failed: true)) == .blocked(nil))
    }

    @Test
    func a_run_that_goes_on_wins_over_a_result() {
        #expect(badge(.done, running: true, attention: .init(unseen: true)) == .working)
        #expect(badge(.error, running: true) == .working)
        #expect(badge(.working, attention: .init(unseen: true)) == .working)
    }

    @Test
    func a_result_shows_only_while_the_user_did_not_see_it() {
        #expect(badge(.done) == nil)
        #expect(badge(.error) == nil)
        #expect(badge(.error, attention: .init(unseen: true)) == .failed)
        #expect(badge(.done, attention: .init(unseen: true, failed: true)) == .failed)
    }

    // MARK: - The records of a pane

    @Test
    func no_record_or_only_idle_records_stand_for_nothing() {
        #expect(PaneProgramStatus(records: []) == nil)
        #expect(PaneProgramStatus(records: [Record(id: "", state: .idle), Record(id: "a", state: .unknown)]) == nil)
    }

    @Test
    func the_record_that_needs_the_user_most_stands_for_the_pane() {
        let records = [
            Record(id: "", state: .working, msg: "Build"),
            Record(id: "a", state: .blocked, kind: .auth, msg: "Sign in"),
            Record(id: "b", state: .error),
            Record(id: "c", state: .done),
        ]
        #expect(PaneProgramStatus(records: records) == PaneProgramStatus(state: .blocked, kind: .auth, message: "Sign in"))
        #expect(PaneProgramStatus(records: [Record(id: "", state: .done), Record(id: "a", state: .error)])?.state == .error)
        #expect(PaneProgramStatus(records: [Record(id: "", state: .done), Record(id: "a", state: .working)])?.state == .working)
    }

    @Test
    func of_two_records_with_one_state_the_later_one_wins() {
        let records = [
            Record(id: "", state: .working, progress: 10, msg: "first"),
            Record(id: "a", state: .working, progress: 90, msg: "second"),
        ]
        #expect(PaneProgramStatus(records: records) == PaneProgramStatus(state: .working, message: "second", progress: 90))
    }

    @Test
    func a_kind_that_this_build_does_not_know_is_no_kind() {
        let status = PaneProgramStatus(records: [Record(id: "", state: .blocked, kind: .unknown)])
        #expect(status?.kind == nil)
    }
}
