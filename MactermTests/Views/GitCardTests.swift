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
        let card = CardBox(accessibilityLabel: GitCardContent.name) {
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

    /// The lines of the Git card are level with the rows of an extension
    /// card beside it (UI review 1216): the same first place under the
    /// title and the same spacing. The test draws a small Git card and a
    /// small extension card of three rows in a window, and finds the top of
    /// each line of strong ink under the title.
    @Test
    func the_lines_are_level_with_the_rows_of_an_extension_card() async throws {
        let card = Self.smallCard.size
        var status = GitStatus(branch: "main", upstream: "origin/main")
        status.ahead = 2
        status.changedPaths = ["a", "b", "c"]
        let items = (0 ..< 3).map { PaletteItem(id: "row\($0)", title: "web\($0)", action: {}) }
        let view = HStack(spacing: 0) {
            CardBox(accessibilityLabel: "Git") {
                CardBoxTitle(name: "Git", symbol: GitCardContent.symbol)
            } content: {
                GitCardStatusView(status: status)
            }
            .frame(width: card.width, height: card.height)
            CardBox(accessibilityLabel: "Containers") {
                CardBoxTitle(name: "Containers", symbol: "shippingbox")
            } content: {
                ExtensionCardRows(items: items, style: .titleOnly, run: { _ in })
            }
            .frame(width: card.width, height: card.height)
        }
        .foregroundStyle(.primary)
        .environment(\.colorScheme, .light)
        .background(Color.white)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 2 * card.width, height: card.height),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = NSHostingView(rootView: view)
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(300))
        let host = try #require(window.contentView)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / host.bounds.width

        func ink(_ x: CGFloat, _ y: CGFloat, against fill: [CGFloat]) -> Bool {
            guard let color = rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB) else { return false }
            return zip([color.redComponent, color.greenComponent, color.blueComponent], fill).map { abs($0 - $1) }.reduce(0, +) > 0.3
        }
        /// The top of each line of ink under the title.
        func lineTops(left: CGFloat) throws -> [CGFloat] {
            let probe = try #require(rep.colorAt(x: Int((left + card.width / 2) * scale), y: Int(4 * scale))?.usingColorSpace(.sRGB))
            let fill = [probe.redComponent, probe.greenComponent, probe.blueComponent]
            // A line starts after 3 pt with no ink, so the dot of an "i"
            // starts no line of its own.
            var tops: [CGFloat] = []
            var lastInk = -CGFloat.infinity
            for y in stride(from: 34, to: card.height - 4, by: 1 / scale) {
                let hasInk = stride(from: left + 10, to: left + card.width - 10, by: 1 / scale).contains { ink($0, y, against: fill) }
                guard hasInk else { continue }
                if y - lastInk > 3 { tops.append(y) }
                lastInk = y
            }
            return tops
        }
        let git = try Array(lineTops(left: 0).prefix(3))
        let rows = try Array(lineTops(left: card.width).prefix(3))
        #expect(git.count == 3 && rows.count == 3, "git \(git), rows \(rows)")
        for (line, row) in zip(git, rows) {
            #expect(abs(line - row) <= 2, "git \(git), rows \(rows)")
        }
    }
}
