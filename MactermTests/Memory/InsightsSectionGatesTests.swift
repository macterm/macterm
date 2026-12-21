@testable import Macterm
import Testing

/// Macterm's own cards of Project Insights draw only with something to
/// show (design 018 §4). An extension card always draws.
struct InsightsSectionGatesTests {
    private func gates(
        summaryEnabled: Bool = false,
        showsGitOnlyNote: Bool = false,
        hasUnresolvedFailure: Bool = false,
        hasSuggestions: Bool = false,
        isRemote: Bool = false,
        gitAnsweredOrReading: Bool = false,
        hasEntries: Bool = false
    ) -> InsightsSectionGates {
        InsightsSectionGates(
            summaryEnabled: summaryEnabled,
            showsGitOnlyNote: showsGitOnlyNote,
            hasUnresolvedFailure: hasUnresolvedFailure,
            hasSuggestions: hasSuggestions,
            isRemote: isRemote,
            gitAnsweredOrReading: gitAnsweredOrReading,
            hasEntries: hasEntries
        )
    }

    @Test
    func a_local_project_with_nothing_shows_git_only() {
        let gates = gates()
        #expect(!gates.draws(CardOffer.summary.id))
        #expect(!gates.draws(CardOffer.suggested.id))
        #expect(gates.draws(CardOffer.git.id))
        #expect(!gates.draws(CardOffer.recent.id))
        #expect(gates.draws("github/Pull Requests"))
    }

    @Test
    func summary_draws_for_the_model_the_note_or_a_failure() {
        #expect(gates(summaryEnabled: true).draws(CardOffer.summary.id))
        #expect(gates(showsGitOnlyNote: true).draws(CardOffer.summary.id))
        #expect(gates(hasUnresolvedFailure: true).draws(CardOffer.summary.id))
    }

    @Test
    func suggested_and_recent_draw_with_their_rows() {
        #expect(gates(hasSuggestions: true).draws(CardOffer.suggested.id))
        #expect(gates(hasEntries: true).draws(CardOffer.recent.id))
    }

    @Test
    func a_remote_project_shows_git_after_a_read() {
        #expect(!gates(isRemote: true).draws(CardOffer.git.id))
        #expect(gates(isRemote: true, gitAnsweredOrReading: true).draws(CardOffer.git.id))
    }
}
