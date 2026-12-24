import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// What the Git card shows (issue 1074, UI review 1167): the lines of a
/// small card, the state after a read and the accessibility label.
@MainActor
struct GitCardTests {
    @Test
    func a_host_with_no_server_keeps_the_last_state() {
        let status = GitCardReader.State.status(GitStatus(branch: "main"))
        #expect(GitCardReader.next(after: status, answer: .unreachable(host: "box")) == status)
        #expect(GitCardReader.next(after: .reading, answer: .unreachable(host: "box")) == .unavailable(.noServer(host: "box")))
        #expect(
            GitCardReader.next(after: status, answer: .state(.unavailable(.noRepository(remote: true))))
                == .unavailable(.noRepository(remote: true))
        )
    }

    @Test
    func the_label_has_the_branch_the_counts_and_the_changed_files() {
        var status = GitStatus(branch: "feature", upstream: "origin/feature")
        status.ahead = 2
        status.behind = 1
        status.changedPaths = ["a.swift", "b.swift", "c.swift"]
        #expect(GitCardContent.accessibilityLabel(status) == "Branch feature, 2 ahead, 1 behind, changed files: 3")
    }

    @Test
    func a_detached_head_shows_its_commit() {
        #expect(GitCardContent.branchText(GitStatus(detachedAt: "abc1234")) == "Detached at abc1234")
    }

    @Test
    func a_branch_with_no_upstream_says_so_in_the_label() {
        var status = GitStatus(branch: "main")
        status.changedPaths = ["a.swift"]
        #expect(GitCardContent.accessibilityLabel(status) == "Branch main, no upstream branch, changed files: 1")
    }

    /// A small card on the lattice.
    private static var smallCard: CGRect {
        ProjectScreenGrid.rect(of: CardLattice.Area(cell: .init(column: 0, row: 0), span: CardSize.small.span))
    }

    /// The width of the lines of a small card: the card's width inside the
    /// insets of its box (`CardBox`, with the box's own 5 pt at each side).
    private static var smallBodyWidth: CGFloat {
        smallCard.width - 2 * (ExtensionCardMetrics.inset + 5)
    }

    /// The box, its title line and the three lines fit a small card, also
    /// with many changed files: the card shows their count, never a list.
    @Test
    func a_small_card_holds_its_title_and_its_lines() {
        var status = GitStatus(branch: "feature/a-long-branch-name", upstream: "origin/feature/a-long-branch-name")
        status.changedPaths = (0 ..< 5000).map { "Sources/Module/File\($0).swift" }
        let card = CardBox(accessibilityLabel: GitCardContent.name, padding: ExtensionCardMetrics.evenPadding) {
            CardBoxTitle(name: GitCardContent.name, symbol: GitCardContent.symbol)
        } content: {
            GitCardStatusView(status: status)
        }
        let height = NSHostingView(rootView: card.frame(width: Self.smallCard.width)).fittingSize.height
        #expect(height <= Self.smallCard.height, "needs \(height) pt of \(Self.smallCard.height)")
    }

    /// A short branch name shows whole in a small card (UI review 1204 saw
    /// `feature/checkout` cut): the branch line has no symbol of its own.
    @Test
    func a_short_branch_name_fits_a_small_card() {
        let status = GitStatus(branch: "feature/checkout", upstream: "origin/feature/checkout")
        let width = NSHostingView(rootView: GitCardStatusView(status: status).fixedSize()).fittingSize.width
        #expect(width <= Self.smallBodyWidth, "needs \(width) pt of \(Self.smallBodyWidth)")
    }

    /// Each line of a small card shows whole (UI review 1167): no
    /// upstream branch with 5000 changed files, 3-digit ahead and behind,
    /// and a clean working tree. A short
    /// branch name, because the card cuts a long one in the middle.
    @Test
    func each_line_fits_the_width_of_a_small_card() {
        var noUpstream = GitStatus(branch: "main")
        noUpstream.changedPaths = (0 ..< 5000).map { "File\($0).swift" }
        var counts = GitStatus(branch: "main", upstream: "origin/main")
        counts.ahead = 999
        counts.behind = 999
        for status in [noUpstream, counts, GitStatus(branch: "main", upstream: "origin/main")] {
            let width = NSHostingView(rootView: GitCardStatusView(status: status).fixedSize()).fittingSize.width
            #expect(
                width <= Self.smallBodyWidth,
                "\(GitCardContent.accessibilityLabel(status)) needs \(width) pt of \(Self.smallBodyWidth)"
            )
        }
    }

    /// Each reason is one line that a small card shows whole (UI review
    /// 1167), also for a long host name (UI review 1172).
    @Test
    func each_reason_fits_one_line_of_a_small_card() {
        let reasons: [GitCardReader.Unavailable] = [
            .noFolder,
            .noRepository(remote: false),
            .noRepository(remote: true),
            .noServer(host: "build-server-eu-west-1.internal.example.com"),
        ]
        for reason in reasons {
            let width = NSHostingView(rootView: GitCardReasonView(reason: reason).fixedSize()).fittingSize.width
            #expect(width <= Self.smallBodyWidth, "\(reason.line) needs \(width) pt of \(Self.smallBodyWidth)")
        }
    }

    /// The line has no host name, and the help text and the VoiceOver label
    /// name the host (UI review 1172).
    @Test
    func the_host_is_in_the_help_text_not_in_the_line() {
        let reason = GitCardReader.Unavailable.noServer(host: "build-server-eu-west-1.internal.example.com")
        #expect(reason.line == "No server")
        #expect(reason.text.contains("build-server-eu-west-1.internal.example.com"))
    }
}
