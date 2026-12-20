import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// How many rows a list panel of each size shows (design 018 §1). The panel
/// shows the longest list that fits its body (`ExtensionPanelRows`), with no
/// "N More" row. The
/// test measures each list that `ViewThatFits` can pick and takes the
/// longest that fits, with rows that have every field. The counts depend on
/// the system's metrics of a group box and a row.
@MainActor
struct ProjectPanelGridTests {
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

    private static func height(_ view: some View) -> CGFloat {
        NSHostingView(rootView: view).fittingSize.height
    }

    /// The size of the body of a list panel of `size`: the panel less the
    /// group box's insets, the panel's padding, and the title line inside
    /// the box with the gap under it (Ethan, UI reviews 0935 and 0940).
    private static func body(_ size: PanelSize) -> CGSize {
        let inner: CGFloat = 40
        let box = NSHostingView(rootView: GroupBox {
            Color.clear.frame(width: inner, height: inner)
        }).fittingSize
        let title = NSHostingView(rootView: ExtensionPanelTitle(
            name: "Containers",
            icon: .symbol("shippingbox"),
            problem: nil,
            open: {}
        )).fittingSize
        let padding = ExtensionPanelMetrics.padding
        return CGSize(
            width: ProjectScreenGrid.length(size.span.columns) - (box.width - inner) - padding.leading - padding.trailing,
            height: ProjectScreenGrid.height(size.span.rows) - (box.height - inner) - padding.top - padding.bottom
                - title.height - ExtensionPanelMetrics.titleGap
        )
    }

    /// The rows that a panel of `size` shows of `total` rows. A run gives
    /// at most `ExtensionPanelCard.rowLimit` rows (`limit`).
    private static func shownRows(
        _ size: PanelSize,
        of total: Int,
        subtitle: Bool = true,
        limit: Int = ExtensionPanelCard.rowLimit
    ) -> Int {
        let body = body(size)
        let style: ExtensionPanelRow.Style = size == .small ? .titleOnly : .full
        let given = min(total, limit)
        let rows = ExtensionPanelRows(items: items(given, subtitle: subtitle), style: style, run: { _ in })
        return (0 ... given).reversed().first { count in
            height(rows.list(count).frame(width: body.width)) <= body.height
        } ?? 0
    }

    /// Rows of one line: a small panel 4 (title only), a medium 4, a large
    /// 10. A panel has no "N More" row (Ethan, 2026-12-12).
    @Test
    func each_size_shows_its_rows_of_one_line() {
        #expect(Self.shownRows(.small, of: 20, subtitle: false) == 3)
        #expect(Self.shownRows(.medium, of: 20, subtitle: false) == 3)
        #expect(Self.shownRows(.large, of: 20, subtitle: false) == 8)
    }

    /// A large panel holds every row that a run gives.
    @Test
    func a_run_gives_the_rows_that_a_large_panel_holds() {
        #expect(Self.shownRows(.large, of: 20, subtitle: false, limit: 20) == ExtensionPanelCard.rowLimit)
    }

    /// Rows with a subtitle are two lines: a medium panel 2, a large 6. A
    /// small panel shows the title only, so it still shows 4.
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

    /// A stats panel shows 1 stat when small and 2 when medium or large,
    /// and each size holds its stats (issue 0856).
    @Test
    func each_size_holds_its_stats() {
        let rows = (0 ..< 8).map { Self.stat($0) }
        #expect(ExtensionPanelStats.shown(rows, size: .small).count == 1)
        #expect(ExtensionPanelStats.shown(rows, size: .medium).count == 2)
        #expect(ExtensionPanelStats.shown(rows, size: .large).count == 2, "no extension gives more than two counts")
        for size in PanelSize.extensionSizes {
            let body = Self.body(size)
            let stats = ExtensionPanelStats(rows: rows, size: size, open: {})
            #expect(Self.height(stats.frame(width: body.width)) <= body.height, "\(size) holds its stats")
        }
    }

    /// A five-digit number fits the width of a stat of a small panel at
    /// its full size, so a count does not shrink or get cut.
    @Test
    func a_five_digit_number_fits_a_small_panel() {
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
        let stat = NSHostingView(rootView: ExtensionPanelStat(row: row).fixedSize()).fittingSize
        #expect(stat.width <= Self.body(.small).width)
    }

    @Test
    func a_row_with_no_number_draws_no_stat() {
        let rows = [Self.stat(0, detail: nil), Self.stat(1), Self.stat(2)]
        #expect(ExtensionPanelStats.shown(rows, size: .medium).map(\.title) == ["Open pull requests 1", "Open pull requests 2"])
    }

    /// A stats panel whose rows have no number shows what an empty result
    /// shows, or the error of its last run. A list panel shows its rows. No
    /// panel hides (Ethan, UI review 0927).
    @Test
    func a_stats_panel_with_no_number_shows_the_empty_line() {
        func panel(_ template: PanelTemplate) -> ExtensionPanel {
            ExtensionPanel(
                id: "github/Counts", runID: "r", extensionName: "GitHub", icon: .symbol("number"), name: "Counts",
                paletteID: "github/counts", node: "counts", interval: .seconds(60), places: [.screen], size: .medium,
                template: template
            )
        }
        let noNumber: ExtensionPanelCard.Display = .rows([Self.stat(0, detail: nil)], more: 0, problem: nil)
        #expect(panel(.stats).shown(noNumber) == .empty)
        let failed: ExtensionPanelCard.Display = .rows([Self.stat(0, detail: nil)], more: 0, problem: "gh failed")
        #expect(panel(.stats).shown(failed) == .problem("gh failed"))
        #expect(panel(.list).shown(noNumber) == noNumber)
        let number: ExtensionPanelCard.Display = .rows([Self.stat(0)], more: 0, problem: nil)
        #expect(panel(.stats).shown(number) == number)
        for display in [ExtensionPanelCard.Display.loading, .problem("Needs gh"), .empty] {
            #expect(panel(.stats).shown(display) == display)
        }
    }

    /// Every extension panel of a project that has them draws, whatever its
    /// card shows (Ethan, UI review 0927). A remote project draws none.
    @Test
    func every_extension_panel_of_a_local_project_draws() {
        let panels = ["docker/Containers", "github/Pull Requests"].map { id in
            ExtensionPanel(
                id: id, runID: id, extensionName: "E", icon: .symbol("number"), name: id, paletteID: id, node: "n",
                interval: .seconds(60), places: [.screen], size: .medium, template: .list
            )
        }
        #expect(ProjectPanelGrid.drawing(panels, eligible: true) == ["docker/Containers", "github/Pull Requests"])
        #expect(ProjectPanelGrid.drawing(panels, eligible: false).isEmpty)
    }

    // MARK: - Macterm's own panels

    /// The size that a built-in panel needs: its content alone, because a
    /// built-in panel has no box (Ethan, UI review 0935).
    private static func fitting(_ content: some View) -> CGSize {
        NSHostingView(rootView: content).fittingSize
    }

    /// The project panel and Shortcuts fit a wide strip (572 × 61 pt) with
    /// no cut line (UI review 0919): two lines of text each. Measured on
    /// macOS 27: the project panel 187 × 37 pt, Shortcuts 277 × 36 pt.
    @Test
    func the_built_in_panels_fit_a_wide_strip() {
        let strip = CGSize(width: ProjectScreenGrid.length(4), height: ProjectScreenGrid.height(1))
        let project = Self.fitting(ProjectNamePanel(names: ["Work", "api"], path: "admin@192.0.2.1:/srv/app"))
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
            [PanelArrangement.Placed(panel: PanelOffer.shortcuts.id, size: .wide, cell: PanelLattice.Cell(column: 0, row: 0))],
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
}
