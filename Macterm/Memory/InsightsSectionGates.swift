import Foundation

/// Which of Macterm's own cards of Project Insights have something to show
/// (design 018 §4). A section with nothing to say draws nothing, at any
/// place in the list. Edit Cards draws each one, so that the user can move
/// and remove it. An extension card always draws (Ethan, UI review 0927).
struct InsightsSectionGates: Equatable {
    /// The model's paragraph or button, the line that only a repository has
    /// a summary, or the failure card.
    let summary: Bool
    /// The model's suggestions that passed the checks.
    let suggested: Bool
    /// The Git state. A remote project that no read answered yet (no
    /// connection or no server up) has no Git section: the panel does not
    /// know why.
    let git: Bool
    /// The commands of the log.
    let recent: Bool

    init(
        summaryEnabled: Bool,
        showsGitOnlyNote: Bool,
        hasUnresolvedFailure: Bool,
        hasSuggestions: Bool,
        isRemote: Bool,
        gitAnsweredOrReading: Bool,
        hasEntries: Bool
    ) {
        summary = summaryEnabled || showsGitOnlyNote || hasUnresolvedFailure
        suggested = hasSuggestions
        git = !isRemote || gitAnsweredOrReading
        recent = hasEntries
    }

    /// Whether the card `id` has something to show.
    func draws(_ id: String) -> Bool {
        switch id {
        case CardOffer.summary.id: summary
        case CardOffer.suggested.id: suggested
        case CardOffer.git.id: git
        case CardOffer.recent.id: recent
        default: true
        }
    }
}
