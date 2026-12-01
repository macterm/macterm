@testable import Macterm
import Testing

struct PaneProgramStatusTests {
    private typealias Record = MactermProtocol.ProgramRecord

    @Test
    func no_record_or_only_idle_records_give_no_status() {
        #expect(PaneProgramStatus(records: []) == nil)
        #expect(PaneProgramStatus(records: [Record(id: "", state: .idle), Record(id: "a", state: .unknown)]) == nil)
    }

    @Test
    func the_record_with_the_highest_rank_represents_the_pane() {
        let records = [
            Record(id: "", state: .working, msg: "Build"),
            Record(id: "a", state: .blocked, kind: .auth, msg: "Sign in"),
            Record(id: "b", state: .error),
            Record(id: "c", state: .done),
        ]
        #expect(PaneProgramStatus(records: records) == PaneProgramStatus(state: .blocked, kind: .auth, message: "Sign in"))
        #expect(PaneProgramStatus(records: [Record(id: "", state: .done), Record(id: "a", state: .error)])?.state == .error)
    }

    /// A stale `error` record of a step must not hide the program that
    /// still works.
    @Test
    func working_wins_over_a_stale_error() {
        let records = [Record(id: "", state: .working), Record(id: "a", state: .error)]
        #expect(PaneProgramStatus(records: records)?.state == .working)
        #expect(PaneProgramStatus(records: records.reversed())?.state == .working)
    }

    @Test
    func of_two_records_with_one_state_the_later_one_wins() {
        let records = [
            Record(id: "", state: .working, progress: 10, msg: "first"),
            Record(id: "a", state: .working, progress: 90, msg: "second"),
        ]
        #expect(PaneProgramStatus(records: records) == PaneProgramStatus(state: .working, message: "second", progress: 90))
    }

    /// Every record counts for the unseen result, not only the record that
    /// represents the pane. An unseen error wins over an unseen done.
    @Test
    func the_unseen_result_looks_at_every_record() {
        let seen = [Record(id: "", state: .working), Record(id: "a", state: .error)]
        #expect(PaneProgramStatus(records: seen)?.unseenResult == nil)
        let done = [Record(id: "", state: .working), Record(id: "a", state: .done, unseen: true)]
        #expect(PaneProgramStatus(records: done)?.unseenResult == .done)
        let both = [
            Record(id: "a", state: .error, unseen: true),
            Record(id: "b", state: .done, unseen: true),
        ]
        #expect(PaneProgramStatus(records: both)?.unseenResult == .error)
        #expect(PaneProgramStatus(records: both.reversed())?.unseenResult == .error)
    }

    @Test
    func a_kind_that_this_build_does_not_know_is_no_kind() {
        let status = PaneProgramStatus(records: [Record(id: "", state: .blocked, kind: .unknown)])
        #expect(status?.kind == nil)
    }
}
