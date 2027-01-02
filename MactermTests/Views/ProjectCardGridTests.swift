import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// How many rows a list card of each size shows (design 018 §1). The card
/// shows the first rows that fit its body (`ExtensionCardRows`), with no
/// "N More" row. The test gives the real rows the size of the body, and the
/// rows have every field. The counts depend on the system's metrics of a
/// group box and a row.
@MainActor
struct ProjectCardGridTests {
    private static func items(_ count: Int, subtitle: Bool) -> [PaletteItem] {
        (0 ..< count).map { index in
            PaletteItem(
                id: "row\(index)",
                title: "api-server-\(index)",
                subtitle: subtitle ? "Up 3 hours" : nil,
                detail: "8080",
                state: .ok,
                action: {}
            )
        }
    }

    private static func height(_ view: some View, typeSize: DynamicTypeSize = .large) -> CGFloat {
        NSHostingView(rootView: view.dynamicTypeSize(typeSize)).fittingSize.height
    }

    /// The size of the body of a list card of `size`: the card less the
    /// group box's insets, the card's padding, and the title line inside
    /// the box with the gap under it (Ethan, UI reviews 0935 and 0940).
    private static func body(_ size: CardSize, typeSize: DynamicTypeSize = .large) -> CGSize {
        let inner: CGFloat = 40
        let box = NSHostingView(rootView: GroupBox {
            Color.clear.frame(width: inner, height: inner)
        }).fittingSize
        let title = NSHostingView(rootView: ExtensionCardTitle(
            name: "Containers",
            icon: .symbol("shippingbox"),
            problem: nil,
            open: {}
        ).dynamicTypeSize(typeSize)).fittingSize
        let padding = ExtensionCardMetrics.padding
        return CGSize(
            width: ProjectScreenGrid.length(size.span.columns) - (box.width - inner) - padding.leading - padding.trailing,
            height: ProjectScreenGrid.height(size.span.rows) - (box.height - inner) - padding.top - padding.bottom
                - title.height - ExtensionCardMetrics.titleGap
        )
    }

    /// The rows that a card of `size` shows of `total` rows. A run gives
    /// at most `ExtensionCardState.rowLimit` rows (`limit`).
    private static func shownRows(
        _ size: CardSize,
        of total: Int,
        subtitle: Bool = true,
        limit: Int = ExtensionCardState.rowLimit,
        typeSize: DynamicTypeSize = .large
    ) -> Int {
        let body = body(size, typeSize: typeSize)
        let style: ExtensionCardRow.Style = size == .small ? .titleOnly : .full
        let given = min(total, limit)
        let rows = ExtensionCardRows(items: items(given, subtitle: subtitle), style: style, run: { _ in }).dynamicTypeSize(typeSize)
        // The real view at the size of the body. Its rows are all equal, so
        // its height is the count.
        let shown = NSHostingController(rootView: rows).sizeThatFits(in: body).height
        let row = ExtensionCardRow(item: items(1, subtitle: subtitle)[0], style: style, run: { _ in })
        return Int((shown / height(row, typeSize: typeSize)).rounded())
    }

    /// Rows of one line: a small card 3 (title only), a medium 3, a large
    /// 9, with no blank row under the last (UI review 1110). A card has no
    /// "N More" row (Ethan, 2026-12-12).
    @Test
    func each_size_shows_its_rows_of_one_line() {
        #expect(Self.shownRows(.small, of: 20, subtitle: false) == 3)
        #expect(Self.shownRows(.medium, of: 20, subtitle: false) == 3)
        #expect(Self.shownRows(.large, of: 20, subtitle: false) == 9)
    }

    /// The space of a card decides how many rows show, not
    /// `ExtensionCardState.rowLimit`: at each size and text size, the card
    /// shows as many rows as when a run gives any number, so no row's
    /// space stays blank under the last row (UI review 1110).
    @Test(arguments: [DynamicTypeSize.xSmall, .large, .xxxLarge])
    func the_space_decides_the_rows_at_each_text_size(typeSize: DynamicTypeSize) {
        for size in [CardSize.small, .medium, .large] {
            for subtitle in [false, true] {
                let shown = Self.shownRows(size, of: 40, subtitle: subtitle, typeSize: typeSize)
                let unlimited = Self.shownRows(size, of: 40, subtitle: subtitle, limit: 40, typeSize: typeSize)
                #expect(shown == unlimited, "\(size), subtitle \(subtitle), \(typeSize)")
                #expect(shown < ExtensionCardState.rowLimit, "\(size) holds less than the limit")
            }
        }
    }

    /// Rows with a subtitle are two lines: a medium card 2, a large 5. A
    /// small card shows the title only, so it still shows 3.
    @Test
    func rows_with_a_subtitle_take_more_height() {
        #expect(Self.shownRows(.small, of: 20) == 3)
        #expect(Self.shownRows(.medium, of: 20) == 2)
        #expect(Self.shownRows(.large, of: 20) == 5)
    }

    @Test
    func a_short_list_shows_all_its_rows() {
        #expect(Self.shownRows(.large, of: 2) == 2)
    }

    // MARK: - Stats

    private static func stat(_ index: Int, detail: String? = "1,284") -> CustomPaletteRow {
        CustomPaletteRow(
            title: "Open pull requests \(index)",
            subtitle: nil,
            detail: detail,
            state: .warning,
            icon: nil,
            match: [],
            exports: [:],
            operand: nil
        )
    }

    /// A stats card shows 1 stat when small and 2 when medium or large,
    /// and each size holds its stats (issue 0856).
    @Test
    func each_size_holds_its_stats() {
        let rows = (0 ..< 8).map { Self.stat($0) }
        #expect(ExtensionCardStats.shownIndices(rows, size: .small).count == 1)
        #expect(ExtensionCardStats.shownIndices(rows, size: .medium).count == 2)
        #expect(ExtensionCardStats.shownIndices(rows, size: .large).count == 2, "no extension gives more than two counts")
        for size in CardSize.extensionSizes {
            let body = Self.body(size)
            let stats = ExtensionCardStats(rows: rows, cardName: "Counts", size: size, pick: { _ in })
            #expect(Self.height(stats.frame(width: body.width)) <= body.height, "\(size) holds its stats")
        }
    }

    /// A five-digit number fits the width of a stat of a small card at
    /// its full size, so a count does not shrink or get cut.
    @Test
    func a_five_digit_number_fits_a_small_card() {
        let row = CustomPaletteRow(
            title: "PRs",
            subtitle: nil,
            detail: "12,345",
            state: nil,
            icon: nil,
            match: [],
            exports: [:],
            operand: nil
        )
        for label in [row.title, nil] {
            let stat = NSHostingView(rootView: ExtensionCardStat(row: row, label: label).fixedSize()).fittingSize
            #expect(stat.width <= Self.body(.small).width, "label: \(label ?? "none")")
        }
    }

    @Test
    func a_row_with_no_number_draws_no_stat() {
        let rows = [Self.stat(0, detail: nil), Self.stat(1), Self.stat(2)]
        #expect(ExtensionCardStats.shownIndices(rows, size: .medium) == [1, 2])
        #expect(ExtensionCardStats.shownIndices(rows, size: .small) == [1])
    }

    /// A stat with no label (the GitHub counts) has the number and its dot
    /// on one line, and fits a small card.
    @Test
    func a_stat_with_no_label_fits_a_small_card() {
        let row = Self.stat(0)
        let body = Self.body(.small)
        let stat = NSHostingView(rootView: ExtensionCardStat(row: row, label: nil).fixedSize()).fittingSize
        let labelled = NSHostingView(rootView: ExtensionCardStat(row: row, label: row.title).fixedSize()).fittingSize
        #expect(stat.width <= body.width)
        #expect(stat.height < labelled.height, "no label line")
    }

    /// A stat's label that is the card's name does not draw: the title line
    /// shows it already (Ethan, UI review 1073).
    @Test
    func a_label_that_repeats_the_card_name_does_not_draw() {
        let row = Self.stat(0)
        #expect(ExtensionCardStats.label(of: row, cardName: row.title) == nil)
        #expect(ExtensionCardStats.label(of: row, cardName: "Counts") == row.title)
    }

    /// The error wraps, so a small card shows all of it (UI review 1073). The
    /// short errors of the GitHub cards (gh.sh) fit in the body's font, and a
    /// longer one in a smaller font (UI review 1380).
    @Test
    func a_small_card_shows_all_of_an_error() {
        let body = Self.body(.small)
        func height(_ text: String, _ font: Font) -> CGFloat {
            Self.height(
                ExtensionCardProblem(text: text).line(font)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(ExtensionCardRow.insets)
                    .frame(width: body.width)
            )
        }
        #expect(height("Not a GitHub repository", .body) > height("Not", .body), "it wraps to a second line")
        #expect(height("No git repository", .body) == height("No", .body), "it has one line (UI review 1403)")
        for text in [
            "No git repository",
            "Not a GitHub repository",
            "Not logged in to GitHub. Run gh auth login",
            "GitHub refused the login. Run gh auth login",
            "Cannot connect to GitHub",
            "Repository not found",
            "Issues are turned off",
            "GitHub rate limit reached. Try again later",
            "No access to this repository",
            "The GitHub token lacks a permission",
            "No git remote on your GH_HOST",
            "GitHub has a problem. Try again later",
            "Needs gh",
        ] {
            #expect(height(text, .body) <= body.height, "\(text): \(height(text, .body)) of \(body.height)")
        }
        #expect(height("The command did not finish within 15 seconds.", .body) <= body.height)
        #expect(height(Self.longError, .body) > body.height, "it needs a smaller font")
        #expect(height(Self.longError, .caption) <= body.height)
    }

    private static let longError = "GraphQL: Could not resolve to a Repository with the name 'macterm/macterm'. (repository)"

    /// What a small card draws of an error: the body's font while all of it
    /// fits, else a smaller one. An error that is too long for the smallest
    /// font stays in the card (UI review 1380).
    @Test
    func an_error_draws_in_the_first_font_that_shows_all_of_it() throws {
        let body = Self.body(.small)
        func pixels(_ view: some View) throws -> Data {
            let host = NSHostingView(rootView: view.padding(40).background(Color.white).environment(\.colorScheme, .light))
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            return try #require(rep.tiffRepresentation)
        }
        func problem(_ text: String) -> some View {
            ExtensionCardProblem(text: text).frame(width: body.width, height: body.height)
        }
        func line(_ text: String, _ font: Font) -> some View {
            ExtensionCardProblem(text: text).line(font)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(ExtensionCardRow.insets)
                .frame(width: body.width, height: body.height)
        }
        let short = "No git repository"
        #expect(try pixels(problem(short)) == pixels(line(short, .body)))
        #expect(try pixels(problem(Self.longError)) == pixels(line(Self.longError, .caption)))
        let tooLong = String(repeating: Self.longError + " ", count: 4)
        #expect(try pixels(problem(tooLong)) == pixels(problem(tooLong).clipped()), "nothing draws outside the body")
        #expect(try pixels(problem(tooLong)) != pixels(line(tooLong, .caption).clipped()), "it is cut")
    }

    /// A name that is too long keeps its end, and a title of words keeps its
    /// start (UI review 1403).
    @Test
    func a_long_title_with_no_space_is_cut_in_the_middle() {
        #expect(ExtensionCardRow.truncation(of: "feature/seasonal-menu-design") == .middle)
        #expect(ExtensionCardRow.truncation(of: "#12 Fix the login of a remote host") == .tail)
        #expect(ExtensionCardRow.truncation(of: "修复远程主机的登录问题") == .tail)
    }

    /// Two long names with the same start draw differently on a small card.
    @Test
    func a_small_card_draws_the_end_of_a_long_name() throws {
        func picture(_ title: String) throws -> Data {
            let row = ExtensionCardRow(item: PaletteItem(id: title, title: title, action: {}), style: .titleOnly, run: { _ in })
            let host = NSHostingView(rootView: row.frame(width: Self.body(.small).width).background(Color.white)
                .environment(\.colorScheme, .light))
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            return try #require(rep.tiffRepresentation)
        }
        #expect(try picture("feature/seasonal-menu-design") != picture("feature/seasonal-menu-colors"))
        #expect(try picture("Fix the seasonal menu design") == picture("Fix the seasonal menu colors"), "words lose their end")
    }

    /// The lines of the Git extension's Status card show whole on a small
    /// card (UI reviews 1167 and 1204): its three rows, each in one line,
    /// also with 3-digit counts and a short branch name with a folder.
    @Test
    func a_small_card_holds_the_three_lines_of_the_status_card() {
        let body = Self.body(.small)
        let lines = ["feature/checkout", "HEAD abc1234", "No upstream", "↑999   ↓999", "No changes", "5000 changed"]
        for line in lines {
            let row = ExtensionCardRow(item: PaletteItem(id: line, title: line, action: {}), style: .titleOnly, run: { _ in })
            let width = NSHostingView(rootView: row.fixedSize()).fittingSize.width
            #expect(width <= body.width, "\(line) needs \(width) pt of \(body.width)")
        }
        let items = lines.prefix(3).map { PaletteItem(id: $0, title: $0, action: {}) }
        let rows = ExtensionCardRows(items: items, style: .titleOnly, run: { _ in })
        let height = NSHostingView(rootView: rows.fixedSize(horizontal: false, vertical: true).frame(width: body.width)).fittingSize.height
        #expect(height <= body.height, "needs \(height) pt of \(body.height)")
    }

    /// The names in the title lines of cards side by side start at one
    /// place, whichever icon they have (UI review 1319).
    @Test
    func the_name_of_every_card_starts_at_one_place() {
        func width(_ view: some View) -> CGFloat {
            NSHostingView(rootView: view.fixedSize()).fittingSize.width
        }
        let symbols = [
            "cpu", "memorychip", "network", "internaldrive", "arrow.triangle.branch", "cable.connector", "shippingbox", "person.3",
        ]
        for symbol in symbols {
            #expect(width(Image(systemName: symbol).cardTitleIcon()) == ExtensionCardMetrics.titleIconWidth, "\(symbol)")
        }
        #expect(Set(symbols.map { width(CardBoxTitle(name: "Name", symbol: $0)) }).count == 1)
        #expect(Set(symbols.map { symbol in
            width(ExtensionCardTitle(name: "Name", icon: .symbol(symbol), problem: nil, open: {}))
        }).count == 1)
        #expect(Set(symbols.map { width(Self.systemBox("Name", symbol: $0, isRemote: false).titleLine(thisMac: false)) }).count == 1)
    }

    private static func systemBox(
        _ title: String,
        symbol: String,
        isRemote: Bool,
        layout: SystemCardLayout = .small
    ) -> SystemCardBox<EmptyView> {
        SystemCardBox(title: title, symbol: symbol, isRemote: isRemote, layout: layout, accessibilityLabel: "") { EmptyView() }
    }

    /// In a remote project, the title of every small system card has the
    /// name and the symbol of a Mac, never the words: "CPU 이 Mac" fits, and
    /// "네트워크 이 Mac" does not (UI review 1338). A line wider than the
    /// card would make its box wider than the cards beside it.
    @Test(arguments: ["CPU", "Memory", "Network", "Disk", "메모리", "네트워크", "디스크", "内存", "网络", "磁盘"])
    func a_small_system_card_has_the_symbol_of_a_mac_in_a_remote_project(name: String) {
        func width(_ view: some View) -> CGFloat {
            NSHostingView(rootView: view.fixedSize()).fittingSize.width
        }
        let box = Self.systemBox(name, symbol: "network", isRemote: true)
        let symbolLine = width(box.titleLine(thisMac: false))
        #expect(symbolLine <= Self.body(.small).width, "\(name): \(symbolLine) pt of \(Self.body(.small).width) pt")
        // The width that the title asks for with no limit: of the line with
        // the words where the card can show them.
        #expect(width(box.titleLine) == symbolLine, "\(name)")
        let medium = Self.systemBox(name, symbol: "network", isRemote: true, layout: .medium)
        #expect(width(medium.titleLine) == width(medium.titleLine(thisMac: true)))
        #expect(width(medium.titleLine) > symbolLine)
    }

    /// With the warning glyph, a small card's title keeps its whole name:
    /// the glyph takes the place of the icon (UI review 1073, "Open I…").
    /// The line with the icon does not fit "Open Issues".
    @Test
    func a_small_card_title_with_the_warning_keeps_its_name() {
        let width = Self.body(.small).width
        for name in ["Open Issues", "Open PRs"] {
            let title = ExtensionCardTitle(name: name, icon: .symbol("number"), problem: "gh failed", open: {})
            func fitting(_ view: some View) -> CGFloat {
                NSHostingView(rootView: view.fixedSize()).fittingSize.width
            }
            #expect(fitting(title.line(glyphFirst: true)) <= width, "\(name) fits with the glyph in the icon's place")
            let noProblem = ExtensionCardTitle(name: name, icon: .symbol("number"), problem: nil, open: {})
            #expect(fitting(noProblem) <= width, "\(name) fits with the icon")
            if name == "Open Issues" {
                #expect(fitting(title.line(glyphFirst: false)) > width, "the line with the icon does not fit")
            }
        }
    }

    /// "Pull Requests" is a little wider than the place for a small card's
    /// name. It draws smaller, within the scale that the title allows, so
    /// it is not cut.
    @Test
    func pull_requests_fits_the_title_of_a_small_card() {
        func width(_ view: some View) -> CGFloat {
            NSHostingView(rootView: view.fixedSize()).fittingSize.width
        }
        let name = width(Text(verbatim: "Pull Requests"))
        // With the icon, and with the warning in the place of the icon.
        for problem in [nil, "gh failed"] {
            let title = ExtensionCardTitle(name: "Pull Requests", icon: .symbol("number"), problem: problem, open: {})
            let rest = width(title.line(glyphFirst: problem != nil)) - name
            #expect(name * ExtensionCardTitle.nameScale <= Self.body(.small).width - rest)
        }
    }

    /// A stats card whose rows have no number shows what an empty result
    /// shows, or the error of its last run. A list card shows its rows. No
    /// card hides (Ethan, UI review 0927).
    @Test
    func a_stats_card_with_no_number_shows_the_empty_line() {
        func card(_ template: CardTemplate) -> ExtensionCard {
            ExtensionCard(
                id: "github/Counts", runID: "r", extensionName: "GitHub", icon: .symbol("number"), name: "Counts",
                paletteID: "github/counts", node: "counts", interval: .seconds(60), places: [.screen], size: .medium,
                template: template
            )
        }
        let noNumber: ExtensionCardState.Display = .rows([Self.stat(0, detail: nil)], more: 0, problem: nil)
        #expect(card(.stats).shown(noNumber) == .empty)
        let failed: ExtensionCardState.Display = .rows([Self.stat(0, detail: nil)], more: 0, problem: "gh failed")
        #expect(card(.stats).shown(failed) == .problem("gh failed"))
        #expect(card(.list).shown(noNumber) == noNumber)
        let number: ExtensionCardState.Display = .rows([Self.stat(0)], more: 0, problem: nil)
        #expect(card(.stats).shown(number) == number)
        for display in [ExtensionCardState.Display.loading, .problem("Needs gh"), .empty] {
            #expect(card(.stats).shown(display) == display)
        }
    }

    /// Every extension card of a project that has them draws, whatever its
    /// card shows (Ethan, UI review 0927). A remote project draws none.
    @Test
    func every_extension_card_of_a_local_project_draws() {
        let cards = ["docker/Containers", "github/Pull Requests"].map { id in
            ExtensionCard(
                id: id, runID: id, extensionName: "E", icon: .symbol("number"), name: id, paletteID: id, node: "n",
                interval: .seconds(60), places: [.screen], size: .medium, template: .list
            )
        }
        #expect(ProjectCardGrid.drawing(cards, eligible: true) == ["docker/Containers", "github/Pull Requests"])
        #expect(ProjectCardGrid.drawing(cards, eligible: false).isEmpty)
    }

    // MARK: - Macterm's own cards

    /// The size that a built-in card needs: its content alone, because a
    /// built-in card has no box (Ethan, UI review 0935).
    private static func fitting(_ content: some View) -> CGSize {
        NSHostingView(rootView: content).fittingSize
    }

    /// The project card and Shortcuts fit a wide card (572 × 134 pt, one
    /// cell, issue 1580) with their text inset. Shortcuts needs a large
    /// part of its height (`CardEditChromeTests` checks that its lines
    /// fill it).
    @Test
    func the_built_in_cards_fill_a_wide_card() {
        let inset = 2 * ExtensionCardMetrics.textInset
        let card = CGSize(width: ProjectScreenGrid.length(4) - inset, height: ProjectScreenGrid.height(CardSize.wide.span.rows))
        let project = Self.fitting(ProjectNameCard(names: ["Work", "api"], path: "admin@192.0.2.1:/srv/app"))
        let shortcuts = Self.fitting(ShortcutHints(perLine: 2))
        #expect(project.height <= card.height)
        #expect(shortcuts.height <= card.height)
        #expect(shortcuts.width <= card.width)
        #expect(shortcuts.height > card.height * 0.4)
    }

    /// The hints of a line have equal columns, each as wide as the widest
    /// hint wants, so `ViewThatFits` picks one hint in each line before a
    /// long keybind cuts a label (issue 1604).
    @Test
    func the_columns_of_a_line_of_hints_are_as_wide_as_its_widest_hint() {
        let line = Self.fitting(ShortcutColumns(spacing: 32) {
            Color.clear.frame(width: 50, height: 10)
            Color.clear.frame(width: 100, height: 10)
        })
        #expect(line.width == 232)
    }

    /// Shortcuts has six hints (Ethan, issue 1604: "add 2 more shortcuts so
    /// it fills the card"): three lines of two, or six lines of one, and
    /// both fit the one-cell height with a gap between the lines.
    @Test
    func shortcuts_has_six_hints_that_fit_the_cell() {
        #expect(ShortcutHints.shortcuts.count == 6)
        let height = ProjectScreenGrid.height(CardSize.wide.span.rows)
        let twoInALine = Self.fitting(ShortcutHints(perLine: 2))
        let oneInALine = Self.fitting(ShortcutHints(perLine: 1))
        #expect(twoInALine.height * 1.5 < height)
        #expect(oneInALine.height < height)
        #expect(oneInALine.height > twoInALine.height)
    }

    /// In the stack, Shortcuts shows one hint in each line, in the height
    /// of its size, with no cut label (UI review 1030: a screen 264 pt wide cut
    /// "New project" with two hints in each line).
    @Test
    func shortcuts_fit_the_stack_of_a_narrow_window() {
        let layout = ProjectScreenGrid.layout(
            [CardArrangement.Placed(card: CardOffer.shortcuts.id, size: .wide, cell: CardLattice.Cell(column: 0, row: 0))],
            width: 264
        )
        #expect(layout.columns == 1)
        let frame = layout.frames[0].rect
        let twoInALine = Self.fitting(ShortcutHints(perLine: 2))
        let oneInALine = Self.fitting(ShortcutHints(perLine: 1))
        let inner = frame.width - 2 * ExtensionCardMetrics.textInset
        #expect(twoInALine.width > inner)
        #expect(oneInALine.width <= inner)
        #expect(oneInALine.height <= frame.height)
    }

    /// At 2 columns (280 pt, less the text inset), one hint in each line
    /// fits the card's width and height, so `ViewThatFits` never cuts a
    /// label there (issue 1580: the keys are larger than on the strip).
    @Test
    func shortcuts_fit_a_wide_card_at_2_columns() {
        let inner = CGSize(
            width: ProjectScreenGrid.length(2) - 2 * ExtensionCardMetrics.textInset,
            height: ProjectScreenGrid.height(CardSize.wide.span.rows)
        )
        let oneInALine = Self.fitting(ShortcutHints(perLine: 1))
        #expect(oneInALine.width <= inner.width)
        #expect(oneInALine.height <= inner.height)
        /// The card itself picks that layout at 2 columns, and two in a line
        /// at 4 columns, so no label is cut.
        func card(width: CGFloat) -> CGSize {
            Self.fitting(ShortcutsCard().frame(width: width))
        }
        #expect(card(width: inner.width).height == oneInALine.height)
        let wide = ProjectScreenGrid.length(4) - 2 * ExtensionCardMetrics.textInset
        #expect(card(width: wide).height == Self.fitting(ShortcutHints(perLine: 2)).height)
    }
}

/// The context menus of the project screen (Ethan, issue 1364): a card has
/// the same menu in and out of edit mode, with no Edit Cards row, and a
/// right click beside the cards or on "No Cards" opens no menu. The test
/// asks the views for the menu that SwiftUI made, and never opens it. The
/// real project screen runs in a window that is not shown.
@MainActor
@Suite(.serialized)
struct ProjectCardMenuTests {
    private struct Harness {
        let state: AppState
        let project: Project
        let window: NSWindow
        let view: NSView
        let windowState: WindowState
        let size: CGSize
    }

    /// `height`: lower than the cards by default, so the grid starts at
    /// the top with its padding.
    private func makeHarness(
        height: CGFloat = 170,
        cards: (AppState, Project, WindowState) -> Void = { _, _, _ in }
    ) -> Harness {
        let state = TestModel.appState()
        let project = TestModel.project(state)
        let size = CGSize(width: 900, height: height)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: size),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let windowState = state.canonicalWindowState(for: window, proposed: WindowState(activeProjectID: project.id))
        state.noteKeyWindow(windowState)
        state.showProjectScreen(project, in: windowState)
        cards(state, project, windowState)
        let view = NSHostingView(
            rootView: EmptyProjectView(project: project)
                .environment(state)
                .environment(windowState)
                .environment(TestModel.projectStore(state))
                // A long slide, so that a busy runner still takes pictures
                // of the cards part of the way.
                .environment(\.cardSlideDuration, Self.slide)
        )
        window.contentView = view
        window.alphaValue = 0
        window.orderFrontRegardless()
        view.layoutSubtreeIfNeeded()
        return Harness(state: state, project: project, window: window, view: view, windowState: windowState, size: size)
    }

    /// The middle of `card`, from the view's top left.
    private func middle(of card: String, in harness: Harness) throws -> CGPoint {
        let screen = ProjectCardGrid.screen(for: harness.project, appState: harness.state, window: harness.windowState)
        let layout = ProjectScreenGrid.layout(screen.placed, width: harness.size.width)
        let frame = try #require(layout.frames.first { $0.card == card })
        // The grid is centered. A scroller (a Mac with no trackpad) takes
        // a few points of width, far less than half a card.
        let left = (harness.size.width - layout.size.width) / 2
        // The grid is centered vertically too while it fits, in the area
        // above the button bar: the document view of the scroll view.
        guard let document = Self.scrollView(in: harness.view)?.documentView else {
            return CGPoint(x: left + frame.rect.midX, y: ProjectScreenGrid.padding + frame.rect.midY)
        }
        let top = (document.frame.height - layout.size.height) / 2 + frame.rect.midY
        let point = CGPoint(x: left + frame.rect.midX, y: document.isFlipped ? top : document.frame.height - top)
        return harness.view.convert(point, from: document)
    }

    /// The menu that a right click at `point` (from the view's top left)
    /// opens. The test asks the views for it, from the view at the point
    /// outward, as AppKit does. It never opens the menu: an open menu blocks
    /// the main thread until an event closes it, and a CI runner can wait
    /// without end (issue 1164).
    private func menu(at point: CGPoint, in harness: Harness) -> NSMenu? {
        let location = harness.view.convert(point, to: nil)
        guard let frameView = harness.view.superview, let click = NSEvent.mouseEvent(
            with: .rightMouseDown, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: harness.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        )
        else { return nil }
        var view = harness.view.hitTest(frameView.convert(location, from: nil))
        while let candidate = view {
            if let menu = candidate.menu(for: click) { return menu }
            view = candidate.superview
        }
        return nil
    }

    /// The rows of the menu at `point`: each title, and whether it is on.
    private func rows(at point: CGPoint, in harness: Harness) -> [String]? {
        menu(at: point, in: harness)?.items.map { "\($0.title) \($0.isEnabled ? "on" : "off")" }
    }

    /// Reads `read` until `done` holds for its answer or 5 seconds pass:
    /// SwiftUI draws the screen on a later turn of the main loop.
    private func poll<T>(_ read: () -> T, until done: (T) -> Bool) async throws -> T {
        let deadline = ContinuousClock.now + .seconds(5)
        while true {
            let value = read()
            if done(value) || ContinuousClock.now > deadline { return value }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    /// A bitmap of the screen as it draws now. The accessibility tree of
    /// the screen is empty on a CI runner, so the tests read the pixels.
    private func picture(of harness: Harness) -> NSBitmapImageRep? {
        harness.view.layoutSubtreeIfNeeded()
        guard let rep = harness.view.bitmapImageRepForCachingDisplay(in: harness.view.bounds) else { return nil }
        harness.view.cacheDisplay(in: harness.view.bounds, to: rep)
        return rep
    }

    /// Whether the screen draws more than its background: a pixel of a
    /// grid over the screen has a second color.
    private func drawsSomething(_ harness: Harness) -> Bool {
        guard let rep = picture(of: harness) else { return false }
        var colors = Set<String>()
        for x in stride(from: 0, to: rep.pixelsWide, by: 3) {
            for y in stride(from: 0, to: rep.pixelsHigh, by: 3) {
                colors.insert(rep.colorAt(x: x, y: y).map { "\($0)" } ?? "none")
                if colors.count > 1 { return true }
            }
        }
        return false
    }

    /// Puts the CPU card, which has three sizes, alone on the screen, so
    /// the click finds no other card.
    private static func addCPU(_ state: AppState, _ project: Project, _ window: WindowState) {
        state.changeCards(of: project, in: window, failure: "") { arrangement, _ in
            arrangement.removeFromScreen(CardOffer.project.id)
            arrangement.removeFromScreen(CardOffer.shortcuts.id)
            arrangement.addToScreen(CardOffer.cpu, size: .medium)
        }
    }

    @Test
    func a_card_has_the_same_menu_in_and_out_of_edit_mode() async throws {
        let harness = makeHarness(cards: Self.addCPU)
        defer { harness.window.close() }
        let point = try middle(of: CardOffer.cpu.id, in: harness)

        let outside = try #require(try await poll {
            rows(at: point, in: harness)
        } until: {
            $0?.contains("Remove Card on") == true
        })
        for title in ["Small", "Medium", "Large", "Move Up", "Move Down", "Move Left", "Move Right", "Remove Card"] {
            #expect(outside.contains { $0.hasPrefix(title + " ") }, "\(title) in \(outside)")
        }
        #expect(!outside.contains { $0.hasPrefix("Edit Cards") })
        let before = try #require(picture(of: harness)?.tiffRepresentation)

        harness.state.beginEditingCards(in: harness.windowState)
        // The screen draws edit mode on a later turn: its picture changes.
        #expect(try await poll {
            picture(of: harness)?.tiffRepresentation
        } until: {
            $0 != nil && $0 != before
        } != before)
        let editing = rows(at: point, in: harness)
        #expect(editing == outside)
    }

    /// A row of the menu runs outside edit mode: the size is stored, and
    /// no edit starts.
    @Test
    func a_size_of_the_menu_outside_edit_mode_is_stored() async throws {
        let harness = makeHarness(cards: Self.addCPU)
        defer { harness.window.close() }
        let point = try middle(of: CardOffer.cpu.id, in: harness)
        _ = try await poll {
            menu(at: point, in: harness)
        } until: {
            $0 != nil
        }
        let menu = try #require(menu(at: point, in: harness))
        let small = try #require(menu.items.firstIndex { $0.title == "Small" })
        menu.performActionForItem(at: small)

        let size = try await poll {
            harness.state.cardLayout.stored?.screen.first { $0.card == CardOffer.cpu.id }?.size
        } until: {
            $0 == .small
        }
        #expect(size == .small)
        #expect(harness.windowState.cardEdit == nil)
    }

    /// Puts `cards` alone on the screen.
    private static func place(_ cards: [CardArrangement.Placed]) -> (AppState, Project, WindowState) -> Void {
        { state, project, window in
            state.changeCards(of: project, in: window, failure: "") { arrangement, _ in
                arrangement.screen = cards
                arrangement.seen = CardOffer.builtIn.map(\.id)
            }
        }
    }

    /// Runs the row `title` of the menu of `card`, as a click on it does.
    private func choose(_ title: String, of card: String, in harness: Harness) async throws {
        let point = try middle(of: card, in: harness)
        _ = try await poll {
            menu(at: point, in: harness)
        } until: {
            $0 != nil
        }
        let menu = try #require(menu(at: point, in: harness))
        let index = try #require(menu.items.firstIndex { $0.title == title })
        menu.performActionForItem(at: index)
    }

    /// The pixels of `rect` (from the view's top left: the hosting view is
    /// flipped) in a picture.
    private func pixels(of rect: CGRect, in harness: Harness) throws -> Data {
        let rep = try #require(harness.view.bitmapImageRepForCachingDisplay(in: rect))
        harness.view.cacheDisplay(in: rect, to: rep)
        return try #require(rep.tiffRepresentation)
    }

    /// A picture of the whole view when it stops changing: two pictures
    /// 300 ms apart agree.
    /// The time of a slide in these tests.
    private static let slide = 1.0

    private func settledPicture(of harness: Harness) async throws -> Data {
        let full = CGRect(x: 0, y: 0, width: harness.size.width, height: harness.size.height)
        var settled = try pixels(of: full, in: harness)
        for _ in 0 ..< 20 {
            try await Task.sleep(for: .milliseconds(300))
            let next = try pixels(of: full, in: harness)
            if next == settled { break }
            settled = next
        }
        return settled
    }

    /// The count of different pictures of the view, after `act`, that are
    /// neither the picture before it nor the picture after its cards stop.
    /// A slide (`slide`) gives many such pictures. A jump gives none, or one
    /// when two parts of the view change in two frames (UI review 1401).
    private func picturesBetween(in harness: Harness, after act: () async throws -> Void) async throws -> Int {
        let full = CGRect(x: 0, y: 0, width: harness.size.width, height: harness.size.height)
        let before = try await settledPicture(of: harness)
        try await act()
        var seen: [Data] = []
        let end = ContinuousClock.now + .milliseconds(500)
        while ContinuousClock.now < end {
            let picture = try pixels(of: full, in: harness)
            if !seen.contains(picture) { seen.append(picture) }
            try await Task.sleep(for: .milliseconds(8))
        }
        let after = try await settledPicture(of: harness)
        #expect(after != before)
        return seen.count(where: { $0 != before && $0 != after })
    }

    /// Sends a left-button event at `point` (from the view's top left).
    private func send(_ type: NSEvent.EventType, at point: CGPoint, in harness: Harness) throws {
        let location = harness.view.convert(point, to: nil)
        let event = try #require(NSEvent.mouseEvent(
            with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: harness.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        harness.window.sendEvent(event)
    }

    /// Two small cards side by side over the project card. Their content
    /// stops changing, so a picture then changes only when a card moves. The
    /// moves keep the rows, so the grid stays in the middle of a window of
    /// 400 pt and nothing scrolls.
    private static let smallCards: [CardArrangement.Placed] = [
        .init(card: CardOffer.ports.id, size: .small, cell: .init(column: 0, row: 0)),
        .init(card: CardOffer.disk.id, size: .small, cell: .init(column: 2, row: 0)),
        // A small card spans two lattice rows.
        .init(card: CardOffer.project.id, size: .wide, cell: .init(column: 0, row: 2)),
    ]

    /// A move of the menu slides the cards (UI review 1401).
    @Test
    func a_move_of_the_menu_slides_the_cards() async throws {
        let harness = makeHarness(height: 400, cards: Self.place(Self.smallCards))
        defer { harness.window.close() }
        let between = try await picturesBetween(in: harness) {
            try await choose("Move Left", of: CardOffer.disk.id, in: harness)
        }
        let screen = ProjectCardGrid.screen(for: harness.project, appState: harness.state)
        #expect(screen.placed.first { $0.card == CardOffer.disk.id }?.cell.column == 1)
        #expect(between >= 3)
    }

    /// A size with no free place at the card's cell moves the card, and it
    /// slides to its new place.
    @Test
    func a_size_of_the_menu_that_moves_the_card_slides_it() async throws {
        let harness = makeHarness(height: 400, cards: Self.place([
            // Medium does not fit at the last column: the card goes left.
            .init(card: CardOffer.ports.id, size: .small, cell: .init(column: 3, row: 0)),
            .init(card: CardOffer.project.id, size: .wide, cell: .init(column: 0, row: 2)),
        ]))
        defer { harness.window.close() }
        let between = try await picturesBetween(in: harness) {
            try await choose("Medium", of: CardOffer.ports.id, in: harness)
        }
        let screen = ProjectCardGrid.screen(for: harness.project, appState: harness.state)
        let ports = try #require(screen.placed.first { $0.card == CardOffer.ports.id })
        #expect(ports.size == .medium)
        #expect(ports.cell.column == 2)
        #expect(between >= 3)
    }

    /// A drag in edit mode slides the cards that it pushes aside (UI review
    /// 1401).
    @Test
    func a_drag_slides_the_cards_that_it_pushes() async throws {
        let harness = makeHarness(height: 400, cards: Self.place(Self.smallCards))
        defer { harness.window.close() }
        harness.state.beginEditingCards(in: harness.windowState)
        // Ports onto Disk: Disk goes to the place that Ports leaves.
        let from = try middle(of: CardOffer.ports.id, in: harness)
        let to = try middle(of: CardOffer.disk.id, in: harness)
        let between = try await picturesBetween(in: harness) {
            try send(.leftMouseDown, at: from, in: harness)
            for step in 1 ... 8 {
                let x = from.x + (to.x - from.x) * CGFloat(step) / 8
                try send(.leftMouseDragged, at: CGPoint(x: x, y: from.y), in: harness)
            }
        }
        try send(.leftMouseUp, at: to, in: harness)
        #expect(between >= 3)
    }

    /// A new size applies at once: right after the change, the card draws
    /// as it does when its cards stop moving. Only a place animates (UI
    /// review 1387: the rows of a growing card drew over its title).
    @Test
    func a_new_size_of_the_menu_draws_at_once() async throws {
        let harness = makeHarness(cards: Self.place([
            .init(card: CardOffer.ports.id, size: .small, cell: .init(column: 0, row: 0)),
        ]))
        defer { harness.window.close() }
        _ = try await settledPicture(of: harness)
        try await choose("Medium", of: CardOffer.ports.id, in: harness)
        let screen = ProjectCardGrid.screen(for: harness.project, appState: harness.state)
        #expect(screen.placed.first?.size == .medium)
        let card = try middle(of: CardOffer.ports.id, in: harness)
        let rect = CGRect(x: card.x - 140, y: card.y - 67, width: 280, height: 134).insetBy(dx: -4, dy: -4)
        // Within the time of a slide.
        try await Task.sleep(for: .milliseconds(50))
        let early = try pixels(of: rect, in: harness)
        try await Task.sleep(for: .seconds(Self.slide + 0.4))
        let late = try pixels(of: rect, in: harness)
        #expect(early == late)
    }

    /// A size with no free place at the card's cell moves it to the nearest
    /// free place, here below the visible cards: the screen scrolls to it.
    @Test
    func a_card_that_a_new_size_puts_below_the_view_scrolls_into_view() async throws {
        // Lower than the cards after the change (490 pt), so the grid
        // starts at the top, and higher than the large card.
        let harness = makeHarness(height: 400, cards: Self.place([
            .init(card: CardOffer.cpu.id, size: .medium, cell: .init(column: 0, row: 0)),
            .init(card: CardOffer.memory.id, size: .medium, cell: .init(column: 2, row: 0)),
            .init(card: CardOffer.disk.id, size: .small, cell: .init(column: 0, row: 2)),
            .init(card: CardOffer.network.id, size: .small, cell: .init(column: 1, row: 2)),
        ]))
        defer { harness.window.close() }
        let scrollView = try #require(Self.scrollView(in: harness.view))
        // The clip view is flipped: its bounds are the visible rows.
        #expect(scrollView.contentView.bounds.minY == 0)

        try await choose("Large", of: CardOffer.cpu.id, in: harness)
        let screen = ProjectCardGrid.screen(for: harness.project, appState: harness.state)
        let cpu = try #require(screen.placed.first { $0.card == CardOffer.cpu.id })
        #expect(cpu.size == .large)
        let layout = ProjectScreenGrid.layout(screen.placed, width: harness.size.width)
        let frame = try #require(layout.frames.first { $0.card == CardOffer.cpu.id })
        let bottom = ProjectScreenGrid.padding + frame.rect.maxY
        // The card ends below the window: the screen must scroll.
        #expect(bottom > harness.size.height)

        // The Customize button's bar covers the bottom of the clip view.
        let bar = scrollView.contentInsets.bottom
        #expect(bar > 0)
        let visible = try await poll {
            scrollView.contentView.bounds
        } until: {
            $0.maxY - bar >= bottom
        }

        #expect(visible.maxY - bar >= bottom)
        #expect(visible.minY <= ProjectScreenGrid.padding + frame.rect.minY)
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for subview in view.subviews {
            if let scroll = scrollView(in: subview) { return scroll }
        }
        return nil
    }

    @Test
    func a_right_click_beside_the_cards_opens_no_menu() async throws {
        let harness = makeHarness()
        defer { harness.window.close() }
        let card = try middle(of: CardOffer.project.id, in: harness)
        // The card's menu answers first, so the screen is up.
        #expect(try await poll {
            menu(at: card, in: harness)
        } until: {
            $0 != nil
        } != nil)
        // The padding above the cards, and the margin beside them.
        #expect(menu(at: CGPoint(x: 2, y: 2), in: harness) == nil)
        #expect(menu(at: CGPoint(x: harness.size.width - 4, y: card.y), in: harness) == nil)
    }

    @Test
    func no_cards_opens_no_menu() async throws {
        let harness = makeHarness { state, project, window in
            for card in ProjectCardGrid.screen(for: project, appState: state).placed {
                state.removeCard(card.card, of: project, in: window)
            }
        }
        defer { harness.window.close() }
        #expect(ProjectCardGrid.screen(for: harness.project, appState: harness.state).placed.isEmpty)
        // "No Cards" and its Edit Cards button drew.
        #expect(try await poll {
            drawsSomething(harness)
        } until: {
            $0
        })
        #expect(menu(at: CGPoint(x: harness.size.width / 2, y: harness.size.height / 2), in: harness) == nil)
        #expect(menu(at: CGPoint(x: 2, y: 2), in: harness) == nil)
    }
}
