@testable import Macterm
import Testing

@MainActor
struct ProgramStatusPillTests {
    private func title(_ badge: ProgramBadge, _ status: PaneProgramStatus? = nil) -> String {
        ProgramStatusPill.title(badge: badge, status: status)
    }

    /// The percent as the user's locale writes it.
    private func percent(_ value: Double) -> String {
        value.formatted(.percent)
    }

    @Test
    func with_no_message_the_title_is_the_state() {
        #expect(title(.working) == "Running")
        #expect(title(.done) == "Done")
        #expect(title(.failed) == "Failed")
        #expect(title(.output) == "New Output")
        #expect(title(.blocked(.permission)) == "Needs Permission")
        #expect(title(.blocked(.question)) == "Needs Answer")
        #expect(title(.blocked(.auth)) == "Needs Sign-In")
        #expect(title(.blocked(nil)) == "Needs Input")
        #expect(title(.blocked(.unknown)) == "Needs Input")
    }

    @Test
    func the_title_is_the_programs_message_and_progress() {
        let building = PaneProgramStatus(state: .working, message: "Building", progress: 40)
        #expect(title(.working, building) == "Building \(percent(0.4))")
        let allow = PaneProgramStatus(state: .blocked, kind: .permission, message: "Allow Bash(rm -rf build)?")
        #expect(title(.blocked(.permission), allow) == "Allow Bash(rm -rf build)?")
        #expect(title(.working, PaneProgramStatus(state: .working, progress: 7)) == "Running \(percent(0.07))")
        #expect(title(.working, PaneProgramStatus(state: .working, message: "")) == "Running")
    }

    @Test
    func a_progress_over_100_shows_as_100() {
        #expect(title(.working, PaneProgramStatus(state: .working, progress: 250)) == "Running \(percent(1))")
    }

    /// A message of another record does not name the badge: a run that goes
    /// on next to a `done` record, and a result of the run.
    @Test
    func only_the_record_that_gives_the_badge_names_it() {
        let done = PaneProgramStatus(state: .done, message: "3 files changed")
        #expect(title(.working, done) == "Running")
        #expect(title(.done, done) == "Done")
        #expect(title(.failed, PaneProgramStatus(state: .error, message: "mismatched types")) == "Failed")
        let working = PaneProgramStatus(state: .working, message: "Building")
        #expect(ProgramStatusPill.record(badge: .blocked(nil), status: working) == nil)
        #expect(ProgramStatusPill.record(badge: .working, status: working) == working)
    }

    /// A new state or message opens the pill. A new progress does not, so
    /// that a build that reports its progress does not keep the pill open.
    @Test
    func the_peek_key_changes_with_the_state_and_the_message_only() {
        func key(_ badge: ProgramBadge, _ message: String?, _ progress: UInt8?) -> String {
            ProgramStatusPill.peekKey(
                badge: badge,
                status: PaneProgramStatus(state: .working, message: message, progress: progress)
            )
        }
        #expect(key(.working, "Compiling", 10) == key(.working, "Compiling", 90))
        #expect(key(.working, "Compiling", 10) != key(.working, "Linking", 10))
        #expect(key(.working, nil, nil) != key(.done, nil, nil))
    }

    /// A program that waits for the user opens the pill when it appears.
    @Test
    func only_a_blocked_pill_opens_when_it_appears() {
        #expect(ProgramStatusPill.peeksOnAppear(.blocked(.question)))
        #expect(ProgramStatusPill.peeksOnAppear(.blocked(nil)))
        #expect(!ProgramStatusPill.peeksOnAppear(.working))
        #expect(!ProgramStatusPill.peeksOnAppear(.done))
        #expect(!ProgramStatusPill.peeksOnAppear(.failed))
    }

    @Test
    func the_accessibility_label_has_the_state_and_the_message() {
        let allow = PaneProgramStatus(state: .blocked, kind: .permission, message: "Allow this command?")
        #expect(ProgramStatusPill.accessibilityLabel(badge: .blocked(.permission), status: allow)
            == "Needs Permission, Allow this command?")
        #expect(ProgramStatusPill.accessibilityLabel(badge: .done, status: nil) == "Done")
    }
}
