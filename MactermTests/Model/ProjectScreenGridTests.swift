import CoreGraphics
@testable import Macterm
import Testing

/// The project screen's layout at each width (design 018 §1, free
/// positions): the stored cells on a wide window, the derived layout on a
/// narrow one, and the stack under 2 columns.
struct ProjectScreenGridTests {
    private typealias Placed = PanelArrangement.Placed

    private static func placed(_ id: String, _ size: PanelSize, _ column: Int, _ row: Int) -> Placed {
        Placed(panel: id, size: size, cell: PanelLattice.Cell(column: column, row: row))
    }

    /// The screen width (with the padding) that holds `columns` columns.
    private static func width(columns: Int) -> CGFloat {
        ProjectScreenGrid.length(columns) + 2 * ProjectScreenGrid.padding
    }

    private static let defaultScreen = [
        placed("macterm/title", .medium, 0, 0),
        placed("macterm/folder", .medium, 2, 0),
        placed("macterm/shortcuts", .medium, 4, 0),
    ]

    @Test
    func the_columns_follow_the_width_up_to_six() {
        #expect(ProjectScreenGrid.columns(forWidth: 0) == 0)
        #expect(ProjectScreenGrid.columns(forWidth: 343) == 1)
        #expect(ProjectScreenGrid.columns(forWidth: 344) == 2)
        #expect(ProjectScreenGrid.columns(forWidth: Self.width(columns: 3)) == 3)
        #expect(ProjectScreenGrid.columns(forWidth: Self.width(columns: 3) - 1) == 2)
        #expect(ProjectScreenGrid.columns(forWidth: 928) == 6)
        #expect(ProjectScreenGrid.columns(forWidth: 4000) == 6)
        #expect(ProjectScreenGrid.length(6) == 864)
    }

    @Test
    func a_wide_window_draws_the_stored_cells() {
        let layout = ProjectScreenGrid.layout(Self.defaultScreen, width: 1200)
        #expect(layout.columns == 6)
        #expect(layout.size == CGSize(width: 864, height: 134))
        #expect(layout.frames.map(\.panel) == ["macterm/title", "macterm/folder", "macterm/shortcuts"])
        #expect(layout.frames.map(\.rect) == [
            CGRect(x: 0, y: 0, width: 280, height: 134),
            CGRect(x: 292, y: 0, width: 280, height: 134),
            CGRect(x: 584, y: 0, width: 280, height: 134),
        ])
    }

    @Test
    func a_narrow_window_moves_only_the_panels_that_do_not_fit() {
        let layout = ProjectScreenGrid.layout(Self.defaultScreen, width: Self.width(columns: 4))
        #expect(layout.columns == 4)
        #expect(layout.frames.map(\.rect) == [
            CGRect(x: 0, y: 0, width: 280, height: 134),
            CGRect(x: 292, y: 0, width: 280, height: 134),
            CGRect(x: 0, y: 146, width: 280, height: 134),
        ])
        #expect(layout.size == CGSize(width: ProjectScreenGrid.length(4), height: 280))
    }

    @Test
    func a_wide_window_again_shows_the_stored_layout() {
        let stored = [
            Self.placed("docker/Containers", .large, 4, 0),
            Self.placed("macterm/title", .small, 0, 0),
            Self.placed("docker/Images", .small, 5, 3),
        ]
        let narrow = ProjectScreenGrid.layout(stored, width: Self.width(columns: 2))
        #expect(narrow.frames.map(\.panel) == ["macterm/title", "docker/Images", "docker/Containers"])
        #expect(narrow.frames.map(\.rect.origin) == [
            .zero,
            CGPoint(x: 146, y: 0),
            CGPoint(x: 0, y: 146),
        ])
        let wide = ProjectScreenGrid.layout(stored, width: Self.width(columns: 6))
        #expect(wide.frames.map(\.panel) == ["macterm/title", "docker/Containers", "docker/Images"])
        #expect(wide.frames.map(\.rect.origin) == [
            .zero,
            CGPoint(x: 584, y: 0),
            CGPoint(x: 730, y: 438),
        ])
        #expect(wide.size.height == ProjectScreenGrid.length(4))
    }

    @Test
    func gaps_stay_on_a_wide_window() {
        let layout = ProjectScreenGrid.layout([Self.placed("macterm/title", .small, 3, 2)], width: 1200)
        #expect(layout.frames.map(\.rect) == [CGRect(x: 438, y: 292, width: 134, height: 134)])
        #expect(layout.size == CGSize(width: 864, height: 426))
    }

    @Test
    func under_two_columns_each_panel_is_the_full_width_in_reading_order() {
        let stored = [
            Self.placed("docker/Containers", .large, 2, 1),
            Self.placed("macterm/folder", .medium, 2, 0),
            Self.placed("macterm/title", .small, 0, 0),
            Self.placed("docker/Images", .small, 0, 1),
        ]
        let layout = ProjectScreenGrid.layout(stored, width: 300)
        #expect(layout.columns == 1)
        #expect(layout.frames.map(\.panel) == ["macterm/title", "macterm/folder", "docker/Images", "docker/Containers"])
        #expect(layout.frames.map(\.rect) == [
            CGRect(x: 0, y: 0, width: 236, height: 134),
            CGRect(x: 0, y: 146, width: 236, height: 134),
            CGRect(x: 0, y: 292, width: 236, height: 134),
            CGRect(x: 0, y: 438, width: 236, height: 280),
        ])
        #expect(layout.size == CGSize(width: 236, height: 718))
    }

    @Test
    func no_panels_lay_out_to_nothing() {
        #expect(ProjectScreenGrid.layout([], width: 1200).frames.isEmpty)
        #expect(ProjectScreenGrid.layout([], width: 200).size == CGSize(width: 136, height: 0))
    }
}
