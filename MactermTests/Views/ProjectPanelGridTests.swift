import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// How many rows a list panel of each size shows (design 018 §1). The panel
/// shows the longest list that fits its body (`ExtensionPanelRows`). The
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
    /// group box's insets. The panel has no title (Ethan, UI review 0926).
    private static func body(_ size: PanelSize) -> CGSize {
        let inner: CGFloat = 40
        let box = NSHostingView(rootView: GroupBox {
            Color.clear.frame(width: inner, height: inner)
        }).fittingSize
        return CGSize(
            width: ProjectScreenGrid.length(size.span.columns) - (box.width - inner),
            height: ProjectScreenGrid.height(size.span.rows) - (box.height - inner)
        )
    }

    /// The rows that a panel of `size` shows of `total` rows. A run gives
    /// at most `ExtensionPanelCard.rowLimit` rows and the count of the rest.
    private static func shownRows(_ size: PanelSize, of total: Int, subtitle: Bool = true, problem: String? = nil) -> Int {
        let body = body(size)
        let style: ExtensionPanelRow.Style = size == .small ? .titleOnly : .full
        let given = min(total, ExtensionPanelCard.rowLimit)
        let rows = ExtensionPanelRows(
            items: items(given, subtitle: subtitle),
            more: total - given,
            problem: problem,
            style: style,
            run: { _ in },
            openMore: {}
        )
        return (0 ... given).reversed().first { count in
            height(rows.list(count).frame(width: body.width)) <= body.height
        } ?? 0
    }

    /// Rows of one line: a small panel 4 (title only), a medium 4, a large
    /// 8 (the run gives at most 8), each then "N More". The panel has no
    /// title (UI review 0926), so each size holds one row more than with it.
    @Test
    func each_size_shows_its_rows_of_one_line_then_n_more() {
        #expect(Self.shownRows(.small, of: 9, subtitle: false) == 4)
        #expect(Self.shownRows(.medium, of: 9, subtitle: false) == 4)
        #expect(Self.shownRows(.large, of: 9, subtitle: false) == 8)
    }

    /// Rows with a subtitle are two lines: a medium panel 2, a large 6. A
    /// small panel shows the title only, so it still shows 4.
    @Test
    func rows_with_a_subtitle_take_more_height() {
        #expect(Self.shownRows(.small, of: 9) == 4)
        #expect(Self.shownRows(.medium, of: 9) == 2)
        #expect(Self.shownRows(.large, of: 9) == 6)
    }

    /// After a failed run, the error is the last row, with the old rows
    /// above it: a small panel 3, a medium 1, a large 5.
    @Test
    func the_error_of_a_failed_run_takes_a_row() {
        #expect(Self.shownRows(.small, of: 9, problem: "Containers: exit 1") == 3)
        #expect(Self.shownRows(.medium, of: 9, problem: "Containers: exit 1") == 1)
        #expect(Self.shownRows(.large, of: 9, problem: "Containers: exit 1") == 5)
    }

    @Test
    func a_list_that_fits_shows_no_n_more() {
        #expect(Self.shownRows(.large, of: 2) == 2)
    }

    // MARK: - Macterm's own panels

    /// The size that a built-in panel needs: its content in a group box.
    private static func fitting(_ content: some View) -> CGSize {
        NSHostingView(rootView: GroupBox { content }).fittingSize
    }

    /// The project panel and Shortcuts fit a wide strip (572 × 61 pt) with
    /// no cut line (UI review 0919): two lines of text each. Measured on
    /// macOS 27: the project panel 197 × 47 pt, Shortcuts 287 × 46 pt.
    @Test
    func the_built_in_panels_fit_a_wide_strip() {
        let strip = CGSize(width: ProjectScreenGrid.length(4), height: ProjectScreenGrid.height(1))
        let project = Self.fitting(ProjectNamePanel(names: ["Work", "api"], path: "admin@192.0.2.1:/srv/app"))
        let shortcuts = Self.fitting(ShortcutsPanel())
        #expect(project.height <= strip.height)
        #expect(shortcuts.height <= strip.height)
        #expect(shortcuts.width <= strip.width)
    }
}
