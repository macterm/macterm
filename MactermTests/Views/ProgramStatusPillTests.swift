@testable import Macterm
import Testing

@MainActor
struct ProgramStatusPillTests {
    private func title(_ badge: ProgramBadge, _ status: PaneProgramStatus? = nil) -> String {
        ProgramStatusPill.title(badge: badge, status: status)
    }

    @Test
    func with_no_message_the_title_is_the_state() {
        #expect(title(.working) == "Running")
        #expect(title(.done) == "Done")
        #expect(title(.failed) == "Failed")
        #expect(title(.blocked(.permission)) == "Needs Permission")
        #expect(title(.blocked(.question)) == "Needs Answer")
        #expect(title(.blocked(.auth)) == "Needs Sign-In")
        #expect(title(.blocked(nil)) == "Needs Input")
        #expect(title(.blocked(.unknown)) == "Needs Input")
    }

    @Test
    func the_title_is_the_programs_message_and_progress() {
        let building = PaneProgramStatus(state: .working, message: "Building", progress: 40)
        #expect(title(.working, building) == "Building 40%")
        let allow = PaneProgramStatus(state: .blocked, kind: .permission, message: "Allow Bash(rm -rf build)?")
        #expect(title(.blocked(.permission), allow) == "Allow Bash(rm -rf build)?")
        #expect(title(.working, PaneProgramStatus(state: .working, progress: 7)) == "Running 7%")
        #expect(title(.working, PaneProgramStatus(state: .working, message: "")) == "Running")
    }

    /// A message of another record does not name the badge: a run that goes
    /// on next to a `done` record, and a result of the run.
    @Test
    func only_the_record_that_gives_the_badge_names_it() {
        let done = PaneProgramStatus(state: .done, message: "3 files changed")
        #expect(title(.working, done) == "Running")
        #expect(title(.done, done) == "Done")
        #expect(title(.failed, PaneProgramStatus(state: .error, message: "mismatched types")) == "Failed")
    }

    /// A new message is a new title, which opens the pill for a short time.
    @Test
    func a_change_of_the_message_changes_the_title() {
        let first = PaneProgramStatus(state: .working, message: "Compiling", progress: 10)
        let second = PaneProgramStatus(state: .working, message: "Linking", progress: 90)
        #expect(title(.working, first) != title(.working, second))
        let pill = ProgramStatusPill(badge: .working, status: first)
        #expect(pill.peeksOnChange)
    }

    @Test
    func the_accessibility_label_has_the_state_and_the_message() {
        let allow = PaneProgramStatus(state: .blocked, kind: .permission, message: "Allow this command?")
        #expect(ProgramStatusPill.accessibilityLabel(badge: .blocked(.permission), status: allow)
            == "Needs Permission, Allow this command?")
        #expect(ProgramStatusPill.accessibilityLabel(badge: .done, status: nil) == "Done")
    }
}
