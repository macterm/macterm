@testable import Macterm
import Testing

struct ProgramBadgeTests {
    private func badge(
        _ state: MactermProtocol.ProgramState? = nil,
        kind: MactermProtocol.ProgramNeed? = nil,
        unseen: MactermProtocol.ProgramState? = nil,
        commandRuns: Bool = false,
        attention: MactermProtocol.Attention = .init()
    ) -> ProgramBadge? {
        ProgramBadge.badge(
            program: state.map { PaneProgramStatus(state: $0, kind: kind, unseenResult: unseen) },
            commandRuns: commandRuns,
            attention: attention
        )
    }

    @Test
    func each_state_and_kind_has_its_badge() {
        #expect(badge(.working) == .working)
        #expect(badge(.blocked, kind: .permission) == .blocked(.permission))
        #expect(badge(.blocked, kind: .question) == .blocked(.question))
        #expect(badge(.blocked, kind: .auth) == .blocked(.auth))
        #expect(badge(.blocked) == .blocked(nil))
        #expect(badge(.idle) == nil)
        #expect(badge(.unknown) == nil)
    }

    /// The order of a tab's badge: blocked, working, failed, done, output.
    @Test
    func the_urgency_orders_blocked_then_working_then_failed_then_done_then_output() {
        let order: [ProgramBadge] = [.blocked(nil), .working, .failed, .done, .output]
        #expect(order.map(\.urgency) == order.map(\.urgency).sorted())
        #expect(Set(order.map(\.urgency)).count == order.count)
        #expect(ProgramBadge.blocked(.auth).urgency == ProgramBadge.blocked(nil).urgency)
    }

    @Test
    func each_badge_has_its_symbol() {
        #expect(ProgramBadge.working.symbolName == nil)
        #expect(ProgramBadge.done.symbolName == "checkmark.circle.fill")
        #expect(ProgramBadge.failed.symbolName == "xmark.circle.fill")
        #expect(ProgramBadge.output.symbolName == "ellipsis.circle.fill")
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
        #expect(ProgramBadge.output.color == MactermTheme.accent)
        #expect(ProgramBadge.blocked(.auth).color == MactermTheme.blocked)
        #expect(ProgramBadge.blocked(nil).color == MactermTheme.blocked)
    }

    @Test
    func a_pane_with_no_record_follows_its_commands() {
        #expect(badge() == nil)
        #expect(badge(commandRuns: true) == .working)
        #expect(badge(attention: .init(unseen: true)) == .done)
        #expect(badge(attention: .init(unseen: true, failed: true)) == .failed)
        #expect(badge(attention: .init(bell: true)) == nil)
    }

    /// Ethan's choice (ui-review 0683): a plain command that runs shows its
    /// spinner on the tab only. Every other badge of the pane is its pill
    /// (feedback 2026-12-03): a program report, an unseen result and new
    /// output.
    @Test
    func the_pill_shows_no_spinner_for_a_plain_run() {
        func pill(
            _ state: MactermProtocol.ProgramState? = nil,
            commandRuns: Bool = false,
            attention: MactermProtocol.Attention = .init()
        ) -> ProgramBadge? {
            ProgramBadge.pillBadge(
                program: state.map { PaneProgramStatus(state: $0) },
                commandRuns: commandRuns,
                attention: attention
            )
        }
        #expect(pill(commandRuns: true) == nil)
        #expect(pill(.done, commandRuns: true, attention: .init(unseen: true)) == nil)
        #expect(pill(.working) == .working)
        #expect(pill(.working, commandRuns: true) == .working)
        #expect(pill(.blocked, commandRuns: true) == .blocked(nil))
        #expect(pill(attention: .init(unseen: true)) == .done)
        #expect(pill(attention: .init(unseen: true, failed: true)) == .failed)
        #expect(pill(attention: .init(output: true)) == .output)
        #expect(pill() == nil)
    }

    @Test
    func blocked_wins_over_a_run_that_goes_on() {
        #expect(badge(.blocked, kind: .question, commandRuns: true) == .blocked(.question))
        #expect(badge(.blocked, attention: .init(unseen: true, failed: true)) == .blocked(nil))
    }

    @Test
    func a_run_that_goes_on_wins_over_a_result() {
        #expect(badge(.done, commandRuns: true, attention: .init(unseen: true)) == .working)
        #expect(badge(.error, commandRuns: true) == .working)
        #expect(badge(.working, attention: .init(unseen: true, failed: true)) == .working)
    }

    /// The session keeps `done` and `error` records until the program clears
    /// them. A record that the user saw gives no badge.
    @Test
    func a_seen_done_or_error_record_gives_no_badge() {
        #expect(badge(.done) == nil)
        #expect(badge(.error) == nil)
    }

    /// A result shows until the user sees it, also with no run that ended.
    @Test
    func an_unseen_done_or_error_record_gives_its_badge() {
        #expect(badge(.done, unseen: .done) == .done)
        #expect(badge(.error, unseen: .error) == .failed)
        // A second record that works or waits still wins.
        #expect(badge(.working, unseen: .error) == .working)
        #expect(badge(.blocked, unseen: .done) == .blocked(nil))
    }

    /// An unseen failure wins over a good result.
    @Test
    func an_unseen_failure_wins() {
        #expect(badge(.error, unseen: .error, attention: .init(unseen: true)) == .failed)
        #expect(badge(.done, unseen: .done, attention: .init(unseen: true, failed: true)) == .failed)
    }

    /// A stale `error` record must not mark a later good command as failed.
    @Test
    func a_stale_error_record_does_not_fail_a_later_good_run() {
        #expect(badge(.error, attention: .init(unseen: true)) == .done)
    }

    private func status(
        _ state: MactermProtocol.RunState = .running,
        source: MactermProtocol.RunSource = .mark,
        raw: Bool = false
    ) -> MactermProtocol.Status {
        MactermProtocol.Status(state: state, source: source, raw: raw)
    }

    /// Ethan, 2026-12-02: the spinner shows when the program asks, or when
    /// the shell says that a command runs and no full-screen program is in
    /// front.
    @Test
    func only_a_command_that_is_not_full_screen_runs() {
        // make: the shell's mark, canonical mode.
        #expect(ProgramBadge.commandRuns(status()))
        // btop or hx, started from the shell: raw mode overrides the mark.
        #expect(!ProgramBadge.commandRuns(status(raw: true)))
        // The inferred runs: a program after a Return with no marks, an
        // agent's reply.
        #expect(!ProgramBadge.commandRuns(status(source: .foreground)))
        #expect(!ProgramBadge.commandRuns(status(source: .agent, raw: true)))
        // A report's run draws the spinner through the report, not the run.
        #expect(!ProgramBadge.commandRuns(status(source: .progress)))
        #expect(!ProgramBadge.commandRuns(status(.done)))
        #expect(!ProgramBadge.commandRuns(status(.idle)))
    }

    @Test
    func a_full_screen_program_has_the_spinner_only_when_it_asks() {
        let raw = ProgramBadge.commandRuns(status(raw: true))
        #expect(badge(commandRuns: raw) == nil)
        // An OSC 9;4 report or an OSC 7501 working record, in raw mode.
        #expect(badge(.working, commandRuns: raw) == .working)
    }

    /// An agent's reply draws no spinner, and its end keeps the unseen
    /// Done mark.
    @Test
    func an_agent_reply_has_no_spinner_and_its_end_is_done() {
        #expect(badge(commandRuns: ProgramBadge.commandRuns(status(source: .agent, raw: true))) == nil)
        #expect(badge(attention: .init(unseen: true)) == .done)
    }

    /// Ethan, 2026-12-02: a program that prints while the user does not look
    /// marks the tab once. The session sets the flag (`output`), and a look
    /// clears it (`Pane.markSeen`). The rule of what counts is the session's
    /// (`events.zig`, `Watch.countsOutput`).
    @Test
    func new_output_is_one_mark_below_every_result() {
        #expect(badge(attention: .init(output: true)) == .output)
        #expect(badge(attention: .init(bell: true, output: true)) == .output)
        // A result, a run and a program that waits win over it.
        #expect(badge(attention: .init(unseen: true, output: true)) == .done)
        #expect(badge(attention: .init(unseen: true, failed: true, output: true)) == .failed)
        #expect(badge(.done, unseen: .done, attention: .init(output: true)) == .done)
        #expect(badge(commandRuns: true, attention: .init(output: true)) == .working)
        #expect(badge(.blocked, attention: .init(output: true)) == .blocked(nil))
        // A seen record does not hide it.
        #expect(badge(.done, attention: .init(output: true)) == .output)
    }

    /// The case that shows the mark: a program in raw mode on the primary
    /// screen (an agent, a REPL, `stty -icanon`) prints in a background tab.
    /// Its run draws no spinner, so the mark is the badge.
    @Test
    func a_raw_program_that_prints_shows_the_mark_with_no_spinner() {
        let runs = ProgramBadge.commandRuns(status(source: .mark, raw: true))
        #expect(badge(commandRuns: runs, attention: .init(output: true)) == .output)
    }
}
