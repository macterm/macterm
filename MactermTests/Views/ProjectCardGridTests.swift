import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// How many rows a list card of each size shows (design 018 §1). The card
/// shows the longest list that fits its body (`ExtensionCardRows`), with no
/// "N More" row. The
/// test measures each list that `ViewThatFits` can pick and takes the
/// longest that fits, with rows that have every field. The counts depend on
/// the system's metrics of a group box and a row.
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
        let rows = ExtensionCardRows(items: items(given, subtitle: subtitle), style: style, run: { _ in })
        return (0 ... given).reversed().first { count in
            height(rows.list(count).frame(width: body.width), typeSize: typeSize) <= body.height
        } ?? 0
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
        let height = NSHostingView(rootView: rows.list(3).frame(width: body.width)).fittingSize.height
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

    /// The project card and Shortcuts fit a wide strip (572 × 61 pt) with
    /// no cut line (UI review 0919): two lines of text each. Measured on
    /// macOS 27: the project card 179 × 37 pt, Shortcuts 269 × 36 pt.
    @Test
    func the_built_in_cards_fit_a_wide_strip() {
        let strip = CGSize(width: ProjectScreenGrid.length(4), height: ProjectScreenGrid.height(1))
        let project = Self.fitting(ProjectNameCard(names: ["Work", "api"], path: "admin@192.0.2.1:/srv/app"))
        let shortcuts = Self.fitting(ShortcutHints(perLine: 2))
        #expect(project.height <= strip.height)
        #expect(shortcuts.height <= strip.height)
        #expect(shortcuts.width <= strip.width)
    }

    /// In the stack, Shortcuts shows one hint in each line, in its stacked
    /// rows, with no cut label (UI review 1030: a screen 264 pt wide cut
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
        #expect(twoInALine.width > frame.width)
        #expect(oneInALine.width <= frame.width)
        #expect(oneInALine.height <= frame.height)
        // At 2 columns the strip is 280 pt wide and 1 row high: two hints
        // in each line still fit there.
        #expect(twoInALine.width <= ProjectScreenGrid.length(2))
    }

    /// At 2 columns, no hint is cut: each label draws the same pixels as on
    /// the full strip. The fitting size does not show a cut label, because
    /// the grid gives the two hints of a line the same width.
    @Test
    func shortcuts_at_2_columns_cut_no_label() throws {
        /// The labels of the left hints and of the right hints.
        func labels(width: CGFloat) throws -> [Data] {
            let view = NSHostingView(rootView: ShortcutsCard()
                .frame(width: width, height: ProjectScreenGrid.height(1))
                .background(Color(nsColor: .windowBackgroundColor)))
            view.appearance = NSAppearance(named: .aqua)
            view.frame = NSRect(origin: .zero, size: view.fittingSize)
            view.layoutSubtreeIfNeeded()
            // Each part ends before the key of its hint at 2 columns.
            return try [NSRect(x: 0, y: 0, width: 112, height: 61), NSRect(x: width / 2, y: 0, width: 106, height: 61)].map { part in
                let rep = try #require(view.bitmapImageRepForCachingDisplay(in: part))
                view.cacheDisplay(in: part, to: rep)
                return try #require(rep.tiffRepresentation)
            }
        }
        let narrow = try labels(width: ProjectScreenGrid.length(2))
        let full = try labels(width: ProjectScreenGrid.length(4))
        #expect(narrow[0] == full[0])
        #expect(narrow[1] == full[1])
    }
}

/// Edit Cards in the context menus of the project screen shows its keybind
/// and follows a rebind. A closed menu answers no chord (`ContextMenuKeybind`):
/// the test checks it on a menu that SwiftUI made and that never opened.
/// The real project screen runs in a window that is not shown.
@MainActor
@Suite(.serialized)
struct ProjectCardMenuTests {
    private struct Harness {
        let window: NSWindow
        let view: NSView
        let windowState: WindowState
        let control: ControlCount
        /// The middle of the first card, from the view's top left.
        let card: CGPoint
    }

    /// The runs of the control button: a plain button with a shortcut, in
    /// the same window, shows that the window answers a chord.
    private final class ControlCount: @unchecked Sendable {
        var runs = 0
    }

    private let action = HotkeyAction.editCards

    private func makeHarness() async throws -> Harness {
        let state = TestModel.appState()
        let project = TestModel.project(state)
        // Lower than the cards, so the grid starts at the top with its padding.
        let size = CGSize(width: 900, height: 170)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: size),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let windowState = state.canonicalWindowState(for: window, proposed: WindowState(activeProjectID: project.id))
        state.noteKeyWindow(windowState)
        state.showProjectScreen(project, in: windowState)
        let control = ControlCount()
        let view = NSHostingView(
            rootView: EmptyProjectView(project: project)
                .environment(state)
                .environment(windowState)
                .environment(TestModel.projectStore(state))
                .background {
                    Button("Control") { control.runs += 1 }
                        .keyboardShortcut("k", modifiers: [.command, .option])
                        .opacity(0)
                }
        )
        window.contentView = view
        window.alphaValue = 0
        window.orderFrontRegardless()
        view.layoutSubtreeIfNeeded()

        let screen = ProjectCardGrid.screen(for: project, appState: state, window: windowState)
        let layout = ProjectScreenGrid.layout(screen.placed, width: size.width)
        let frame = try #require(layout.frames.first)
        // The grid is centered. A scroller (a Mac with no trackpad) takes
        // a few points of width, far less than half a card.
        let left = (size.width - layout.size.width) / 2
        let card = CGPoint(x: left + frame.rect.midX, y: ProjectScreenGrid.padding + frame.rect.midY)
        let harness = Harness(window: window, view: view, windowState: windowState, control: control, card: card)
        // The first draw comes on a later turn of the main loop.
        let deadline = ContinuousClock.now + .seconds(5)
        while cardMenu(in: harness) == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        return harness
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

    /// The menu of the first card.
    private func cardMenu(in harness: Harness) -> NSMenu? {
        menu(at: harness.card, in: harness)
    }

    /// The menu of the screen, in the padding above the cards.
    private func screenMenu(in harness: Harness) -> NSMenu? {
        menu(at: CGPoint(x: 2, y: 2), in: harness)
    }

    private func editCards(in menu: NSMenu?) throws -> NSMenuItem {
        try #require(menu?.items.first { $0.title == "Edit Cards" })
    }

    /// The key of Edit Cards in the card's menu and in the screen's menu,
    /// read until both are `key` or 5 seconds pass: a rebind draws the
    /// menus again on a later turn of the main loop.
    private func keys(in harness: Harness, becoming key: String) async throws -> [String] {
        let deadline = ContinuousClock.now + .seconds(5)
        while true {
            let keys = [cardMenu(in: harness), screenMenu(in: harness)].map { menu in
                menu?.items.first { $0.title == "Edit Cards" }?.keyEquivalent ?? "no menu"
            }
            if keys.allSatisfy({ $0 == key }) || ContinuousClock.now > deadline { return keys }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Sets the binding of Edit Cards for one test, and puts back the
    /// binding from before.
    private func withBinding(_ shortcut: String, _ body: () async throws -> Void) async throws {
        let prior = Preferences.defaults.string(forKey: action.defaultsKey)
        defer {
            HotkeyRegistry.setShortcutString(prior ?? action.defaultShortcut, for: action)
            if prior == nil { Preferences.defaults.removeObject(forKey: action.defaultsKey) }
        }
        HotkeyRegistry.setShortcutString(shortcut, for: action)
        try await body()
    }

    @Test
    func edit_cards_shows_its_keybind_and_answers_no_chord() async throws {
        try await withBinding("cmd+opt+e") {
            let harness = try await makeHarness()
            defer { harness.window.close() }

            let cardMenu = cardMenu(in: harness)
            #expect(cardMenu?.items.contains { $0.title == "Remove Card" } == true)
            let card = try editCards(in: cardMenu)
            #expect(card.keyEquivalent == "e")
            #expect(card.keyEquivalentModifierMask == [.command, .option])
            let screenMenu = screenMenu(in: harness)
            #expect(screenMenu?.items.contains { $0.title == "Remove Card" } == false)
            let screen = try editCards(in: screenMenu)
            #expect(screen.keyEquivalent == "e")
            #expect(screen.keyEquivalentModifierMask == [.command, .option])

            let windowNumber = harness.window.windowNumber
            /// The menus are closed: their chord reaches no item, while the
            /// chord of a plain button in the same window runs it.
            func chord(_ key: String, _ keyCode: UInt16) throws -> NSEvent {
                try #require(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [.command, .option], timestamp: 0,
                    windowNumber: windowNumber, context: nil, characters: key,
                    charactersIgnoringModifiers: key, isARepeat: false, keyCode: keyCode
                ))
            }
            #expect(try harness.window.performKeyEquivalent(with: chord("k", 40)))
            #expect(harness.control.runs == 1)
            #expect(try !harness.window.performKeyEquivalent(with: chord("e", 14)))
            #expect(harness.windowState.cardEdit == nil)
        }
    }

    @Test
    func edit_cards_follows_a_rebind_and_a_clear() async throws {
        try await withBinding("cmd+opt+e") {
            let harness = try await makeHarness()
            defer { harness.window.close() }

            HotkeyRegistry.setShortcutString("cmd+opt+j", for: action)
            #expect(try await keys(in: harness, becoming: "j") == ["j", "j"])

            HotkeyRegistry.setShortcutString("none", for: action)
            #expect(try await keys(in: harness, becoming: "") == ["", ""])
        }
    }
}
