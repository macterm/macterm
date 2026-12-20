import CoreGraphics
@testable import Macterm
import Testing

/// The project screen's layout at each width (design 018 §1, free
/// positions): the stored cells on a wide window, the derived layout on a
/// narrow one, and the stack under 2 columns. A column is 134 pt and a row
/// 61 pt, with 12 pt gaps.
struct ProjectScreenGridTests {
    private typealias Placed = PanelArrangement.Placed

    private static func placed(_ id: String, _ size: PanelSize, _ column: Int, _ row: Int) -> Placed {
        Placed(panel: id, size: size, cell: PanelLattice.Cell(column: column, row: row))
    }

    /// The screen width (with the padding) that holds `columns` columns.
    private static func width(columns: Int) -> CGFloat {
        ProjectScreenGrid.length(columns) + 2 * ProjectScreenGrid.padding
    }

    @Test
    func the_columns_follow_the_width_up_to_four() {
        #expect(ProjectScreenGrid.columns(forWidth: 0) == 0)
        #expect(ProjectScreenGrid.columns(forWidth: 343) == 1)
        #expect(ProjectScreenGrid.columns(forWidth: 344) == 2)
        #expect(ProjectScreenGrid.columns(forWidth: Self.width(columns: 3)) == 3)
        #expect(ProjectScreenGrid.columns(forWidth: Self.width(columns: 3) - 1) == 2)
        #expect(ProjectScreenGrid.columns(forWidth: Self.width(columns: 4) - 1) == 3)
        #expect(ProjectScreenGrid.columns(forWidth: Self.width(columns: 4)) == 4)
        #expect(ProjectScreenGrid.columns(forWidth: 4000) == 4)
        #expect(ProjectScreenGrid.length(4) == 572)
    }

    @Test
    func a_row_is_half_a_cell() {
        #expect(PanelLattice.row == 61)
        #expect(ProjectScreenGrid.height(2) == PanelLattice.cell)
        #expect(ProjectScreenGrid.height(4) == ProjectScreenGrid.length(2))
    }

    @Test
    func each_size_has_its_points() {
        func points(_ size: PanelSize) -> CGSize {
            CGSize(width: ProjectScreenGrid.length(size.span.columns), height: ProjectScreenGrid.height(size.span.rows))
        }
        #expect(points(.small) == CGSize(width: 134, height: 134))
        #expect(points(.medium) == CGSize(width: 280, height: 134))
        #expect(points(.large) == CGSize(width: 280, height: 280))
        #expect(points(.wide) == CGSize(width: 572, height: 61))
    }

    @Test
    func the_default_has_the_two_strips_one_under_the_other() {
        let derived = PanelArrangement.derived(extensionOffers: [])
        let layout = ProjectScreenGrid.layout(derived.screen, width: 1200)
        #expect(layout.columns == 4)
        #expect(layout.frames.map(\.panel) == ["macterm/project", "macterm/shortcuts"])
        #expect(layout.frames.map(\.rect) == [
            CGRect(x: 0, y: 0, width: 572, height: 61),
            CGRect(x: 0, y: 73, width: 572, height: 61),
        ])
        #expect(layout.size == CGSize(width: 572, height: 134))
    }

    @Test
    func a_strip_is_cut_to_a_narrow_window() {
        let derived = PanelArrangement.derived(extensionOffers: [])
        let layout = ProjectScreenGrid.layout(derived.screen, width: Self.width(columns: 3))
        #expect(layout.frames.map(\.rect) == [
            CGRect(x: 0, y: 0, width: 426, height: 61),
            CGRect(x: 0, y: 73, width: 426, height: 61),
        ])
    }

    @Test
    func a_narrow_window_moves_only_the_panels_that_do_not_fit() {
        let stored = [
            Self.placed("a/A", .medium, 0, 0),
            Self.placed("a/B", .medium, 4, 0),
            Self.placed("a/C", .small, 2, 2),
        ]
        let layout = ProjectScreenGrid.layout(stored, width: Self.width(columns: 4))
        #expect(layout.columns == 4)
        #expect(layout.frames.map(\.panel) == ["a/A", "a/B", "a/C"])
        #expect(layout.frames.map(\.rect) == [
            CGRect(x: 0, y: 0, width: 280, height: 134),
            CGRect(x: 292, y: 0, width: 280, height: 134),
            CGRect(x: 292, y: 146, width: 134, height: 134),
        ])
        #expect(layout.size == CGSize(width: ProjectScreenGrid.length(4), height: 280))
    }

    @Test
    func a_wide_window_again_shows_the_stored_layout() {
        let stored = [
            Self.placed("docker/Containers", .large, 2, 0),
            Self.placed("docker/Images", .small, 0, 0),
            Self.placed("docker/Volumes", .small, 1, 6),
        ]
        let narrow = ProjectScreenGrid.layout(stored, width: Self.width(columns: 2))
        #expect(narrow.frames.map(\.rect.origin) != ProjectScreenGrid.layout(stored, width: 4000).frames.map(\.rect.origin))
        for width in [Self.width(columns: 4), 4000] {
            let wide = ProjectScreenGrid.layout(stored, width: width)
            #expect(wide.frames.map(\.panel) == ["docker/Images", "docker/Containers", "docker/Volumes"])
            #expect(wide.frames.map(\.rect.origin) == [
                .zero,
                CGPoint(x: 292, y: 0),
                // Rows 4 and 5 have no panel, so they close (UI review 0970).
                CGPoint(x: 146, y: 292),
            ])
            #expect(wide.size == CGSize(width: 572, height: 426))
        }
    }

    /// A file of the 6-column lattice (before issue 0982) can name columns
    /// 4 and 5. Even the widest window has 4 columns now, so such a panel
    /// draws at the first free cell, as in a narrow window.
    @Test
    func a_cell_past_the_maximum_draws_at_the_first_free_cell() {
        let stored = [
            Self.placed("docker/Containers", .large, 4, 0),
            Self.placed("docker/Images", .small, 0, 0),
            Self.placed("docker/Volumes", .small, 5, 6),
        ]
        let narrow = ProjectScreenGrid.layout(stored, width: Self.width(columns: 2))
        #expect(narrow.frames.map(\.panel) == ["docker/Images", "docker/Volumes", "docker/Containers"])
        #expect(narrow.frames.map(\.rect.origin) == [
            .zero,
            CGPoint(x: 146, y: 0),
            CGPoint(x: 0, y: 146),
        ])
        let wide = ProjectScreenGrid.layout(stored, width: 4000)
        #expect(wide.columns == 4)
        #expect(wide.frames.map(\.panel) == ["docker/Images", "docker/Containers", "docker/Volumes"])
        #expect(wide.frames.map(\.rect.origin) == [
            .zero,
            CGPoint(x: 146, y: 0),
            CGPoint(x: 438, y: 0),
        ])
        #expect(wide.size == CGSize(width: 572, height: 280))
    }

    @Test
    func a_column_stays_free_and_an_empty_row_closes() {
        let layout = ProjectScreenGrid.layout([Self.placed("docker/Images", .small, 3, 4)], width: 1200)
        #expect(layout.frames.map(\.rect) == [CGRect(x: 438, y: 0, width: 134, height: 134)])
        #expect(layout.size == CGSize(width: 572, height: 134))
    }

    @Test
    func under_two_columns_each_panel_is_the_full_width_in_reading_order() {
        let stored = [
            Self.placed("docker/Containers", .large, 2, 3),
            Self.placed("macterm/shortcuts", .wide, 0, 1),
            Self.placed("macterm/project", .wide, 0, 0),
            Self.placed("docker/Images", .small, 0, 2),
        ]
        let layout = ProjectScreenGrid.layout(stored, width: 300)
        #expect(layout.columns == 1)
        #expect(layout.frames.map(\.panel) == ["macterm/project", "macterm/shortcuts", "docker/Images", "docker/Containers"])
        #expect(layout.frames.map(\.rect) == [
            CGRect(x: 0, y: 0, width: 236, height: 61),
            // Shortcuts spans 2 rows in the stack: one hint in each line.
            CGRect(x: 0, y: 73, width: 236, height: 134),
            CGRect(x: 0, y: 219, width: 236, height: 134),
            CGRect(x: 0, y: 365, width: 236, height: 280),
        ])
        #expect(layout.size == CGSize(width: 236, height: 645))
    }

    /// A dragged panel draws at its drop place and snaps from cell to cell,
    /// not under the pointer (Ethan, issue 1036).
    @Test
    func a_dragged_panel_draws_at_its_drop_place() throws {
        let arrangement = PanelArrangement(
            screen: [Self.placed("a/Small", .small, 0, 0), Self.placed("a/Medium", .medium, 1, 0)],
            insights: [],
            seen: []
        )
        let layout = ProjectScreenGrid.layout(arrangement.screen, width: Self.width(columns: 4))
        let drawn = Dictionary(uniqueKeysWithValues: layout.frames.compactMap { frame in frame.area.map { (frame.panel, $0) } })
        let small = try #require(layout.frames.first { $0.panel == "a/Small" })
        func shown(_ dx: CGFloat, _ dy: CGFloat) -> CGRect {
            ProjectScreenGrid.dragRect(
                of: small,
                translation: CGSize(width: dx, height: dy),
                in: arrangement,
                columns: layout.columns,
                drawn: drawn
            ) ?? small.rect
        }
        let column3 = CGRect(x: 438, y: 0, width: 134, height: 134)
        // Near column 3, the panel shows at column 3, at each point of the drag.
        #expect(shown(438, 0) == column3)
        #expect(shown(438 + 30, 20) == column3)
        #expect(shown(438 - 30, -20) == column3)
        // A short drag keeps it at its own cell.
        #expect(shown(30, 10) == small.rect)
    }

    /// The dragged panel draws at its place before the empty rows close,
    /// so it never covers a panel that has not moved up yet. The drop then
    /// closes the rows.
    @Test
    func a_dragged_panel_covers_no_other_panel() throws {
        var arrangement = PanelArrangement(
            screen: [Self.placed("a/Top", .small, 0, 0), Self.placed("a/Under", .small, 0, 2)],
            insights: [],
            seen: []
        )
        let layout = ProjectScreenGrid.layout(arrangement.screen, width: Self.width(columns: 4))
        let drawn = Dictionary(uniqueKeysWithValues: layout.frames.compactMap { frame in frame.area.map { (frame.panel, $0) } })
        let top = try #require(layout.frames.first { $0.panel == "a/Top" })
        let under = try #require(layout.frames.first { $0.panel == "a/Under" })
        // Drag a/Top under a/Under, to row 4.
        let translation = CGSize(width: 0, height: 4 * (PanelLattice.row + PanelLattice.gap))
        let shown = ProjectScreenGrid.dragRect(of: top, translation: translation, in: arrangement, columns: 4, drawn: drawn)
        #expect(shown == CGRect(x: 0, y: 292, width: 134, height: 134))
        #expect(shown?.intersects(under.rect) == false)
        let target = ProjectScreenGrid.dropCell(of: top, translation: translation)
        arrangement.drop("a/Top", at: target, columns: 4, drawn: drawn)
        #expect(arrangement.screen.map(\.cell) == [
            PanelLattice.Cell(column: 0, row: 2),
            PanelLattice.Cell(column: 0, row: 0),
        ])
    }

    @Test
    func no_panels_lay_out_to_nothing() {
        #expect(ProjectScreenGrid.layout([], width: 1200).frames.isEmpty)
        #expect(ProjectScreenGrid.layout([], width: 200).size == CGSize(width: 136, height: 0))
    }
}
