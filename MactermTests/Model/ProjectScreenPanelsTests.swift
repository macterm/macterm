@testable import Macterm
import Testing

/// Which panels a project's screen draws and runs (`ProjectScreenGrid.panels`):
/// the default with no file, a file, and the panels that draw nothing.
struct ProjectScreenPanelsTests {
    private typealias Placed = PanelArrangement.Placed

    private static let containers = PanelOffer(id: "docker/Containers", places: [.screen, .insights], size: .large)
    private static let images = PanelOffer(id: "docker/Images", places: [.screen], size: .small)
    private static let pulls = PanelOffer(id: "github/Pull Requests", places: [.insights], size: .medium)
    private static let offers = [containers, images, pulls]
    private static let settled: Set<String> = ["docker", "github"]

    private static func placed(_ id: String, _ size: PanelSize, _ column: Int, _ row: Int) -> Placed {
        Placed(panel: id, size: size, cell: PanelLattice.Cell(column: column, row: row))
    }

    private static func panels(
        stored: PanelArrangement? = nil,
        extensionPanels: Bool = true,
        hasFolder: Bool = true,
        drawing: Set<String>
    ) -> ProjectScreenGrid.Panels {
        ProjectScreenGrid.panels(
            stored: stored,
            installed: (offers, settled),
            extensionPanels: extensionPanels,
            hasFolder: hasFolder,
            drawing: drawing
        )
    }

    // MARK: - No file

    @Test
    func with_no_file_the_default_has_the_panels_that_draw() {
        let result = Self.panels(drawing: ["docker/Containers", "docker/Images"])
        #expect(result.placed == [
            Self.placed("macterm/title", .medium, 0, 0),
            Self.placed("macterm/folder", .medium, 2, 0),
            Self.placed("docker/Containers", .large, 4, 0),
            Self.placed("docker/Images", .small, 0, 1),
        ])
        #expect(result.running == ["docker/Containers", "docker/Images"])
    }

    @Test
    func with_no_file_a_panel_that_draws_nothing_leaves_no_hole() {
        let result = Self.panels(drawing: ["docker/Images"])
        #expect(result.placed == [
            Self.placed("macterm/title", .medium, 0, 0),
            Self.placed("macterm/folder", .medium, 2, 0),
            Self.placed("docker/Images", .small, 4, 0),
        ])
        #expect(result.running == ["docker/Containers", "docker/Images"], "a panel that shows nothing still runs")
    }

    @Test
    func with_no_file_and_no_extension_panel_that_draws_the_shortcuts_show() {
        let result = Self.panels(drawing: [])
        #expect(result.placed.map(\.panel) == ["macterm/title", "macterm/folder", "macterm/shortcuts"])
    }

    @Test
    func a_remote_project_draws_and_runs_no_extension_panel() {
        let result = Self.panels(extensionPanels: false, drawing: ["docker/Containers"])
        #expect(result.placed.map(\.panel) == ["macterm/title", "macterm/folder", "macterm/shortcuts"])
        #expect(result.running.isEmpty)
    }

    @Test
    func a_project_with_no_folder_draws_no_folder_panel() {
        let result = Self.panels(extensionPanels: false, hasFolder: false, drawing: [])
        #expect(result.placed.map(\.panel) == ["macterm/title", "macterm/shortcuts"])
    }

    // MARK: - A file

    private static let stored = PanelArrangement(
        screen: [
            placed("docker/Containers", .large, 0, 0),
            placed("macterm/title", .small, 2, 0),
            placed("acme/Builds", .medium, 2, 1),
        ],
        insights: [],
        seen: PanelOffer.builtIn.map(\.id) + ["docker/Containers", "docker/Images", "github/Pull Requests", "acme/Builds"]
    )

    @Test
    func a_file_draws_its_panels_at_their_cells() {
        let result = Self.panels(stored: Self.stored, drawing: ["docker/Containers"])
        #expect(result.placed == [
            Self.placed("docker/Containers", .large, 0, 0),
            Self.placed("macterm/title", .small, 2, 0),
        ], "the panel of acme, which is not installed, draws nothing")
        #expect(result.running == ["docker/Containers"], "a removed panel does not run")
    }

    @Test
    func with_a_file_a_panel_that_draws_nothing_is_left_out() {
        let result = Self.panels(stored: Self.stored, drawing: [])
        #expect(result.placed == [Self.placed("macterm/title", .small, 2, 0)])
        #expect(result.running == ["docker/Containers"])
    }

    @Test
    func a_file_with_no_panel_draws_nothing() {
        let empty = PanelArrangement(screen: [], insights: [], seen: Self.stored.seen)
        #expect(Self.panels(stored: empty, drawing: ["docker/Containers"]).placed.isEmpty)
    }
}
