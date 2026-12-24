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

    /// The body of a small card on the lattice: the card's width, inside
    /// its top and bottom inset.
    private static var smallBody: CGSize {
        let rect = ProjectScreenGrid.rect(of: CardLattice.Area(cell: .init(column: 0, row: 0), span: CardSize.small.span))
        return CGSize(width: rect.width, height: rect.height - 2 * GitCardContent.inset)
    }

    /// The three lines of a small card fit its height, also with many
    /// changed files: the card shows their count, never a list.
    @Test
    func a_small_card_holds_its_lines() {
        var status = GitStatus(branch: "feature/a-long-branch-name", upstream: "origin/feature/a-long-branch-name")
        status.changedPaths = (0 ..< 5000).map { "Sources/Module/File\($0).swift" }
        let view = GitCardStatusView(status: status)
            .frame(width: Self.smallBody.width)
            .fixedSize(horizontal: false, vertical: true)
        let height = NSHostingView(rootView: view).fittingSize.height
        #expect(height <= Self.smallBody.height, "needs \(height) pt of \(Self.smallBody.height)")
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
                width <= Self.smallBody.width,
                "\(GitCardContent.accessibilityLabel(status)) needs \(width) pt of \(Self.smallBody.width)"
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
            #expect(width <= Self.smallBody.width, "\(reason.line) needs \(width) pt of \(Self.smallBody.width)")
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
