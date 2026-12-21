import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// What the Git card shows (issue 1074): the files of each size, the
/// state after a read and the accessibility label.
@MainActor
struct GitCardTests {
    @Test
    func each_size_shows_its_files() {
        #expect(GitCardContent.fileLimit(size: .small, onLattice: true) == 0)
        // Stacked at the full width, a small card shows what a medium one does.
        #expect(GitCardContent.fileLimit(size: .small, onLattice: false) == nil)
        #expect(GitCardContent.fileLimit(size: .medium, onLattice: true) == nil)
        #expect(GitCardContent.fileLimit(size: .large, onLattice: true) == 10)
    }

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

    /// The lines of a small card fit its height, and so do the 10 files of
    /// a large card. A medium card picks the longest list that fits
    /// (`ViewThatFits`), so only its first lines must fit: they are those of
    /// a small card.
    @Test
    func each_size_holds_its_lines() {
        var status = GitStatus(branch: "feature/a-long-branch-name", upstream: "origin/feature/a-long-branch-name")
        status.changedPaths = (0 ..< 5000).map { "Sources/Module/File\($0).swift" }
        for size in [CardSize.small, .large] {
            let rect = ProjectScreenGrid.rect(of: CardLattice.Area(cell: .init(column: 0, row: 0), span: size.span))
            let view = GitCardStatusView(status: status, fileLimit: GitCardContent.fileLimit(size: size, onLattice: true))
                .frame(width: rect.width)
                .fixedSize(horizontal: false, vertical: true)
            let height = NSHostingView(rootView: view).fittingSize.height
            #expect(height <= rect.height, "\(size) needs \(height) pt of \(rect.height)")
        }
    }
}
