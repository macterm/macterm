@testable import Macterm
import Testing

/// Which cards a project's screen draws and runs (`ProjectScreenGrid.cards`):
/// the default with no file, a file, and the cards that draw nothing.
struct ProjectScreenCardsTests {
    private typealias Placed = CardArrangement.Placed

    private static let containers = CardOffer(id: "docker/Containers", places: [.screen, .insights], size: .large)
    private static let images = CardOffer(id: "docker/Images", places: [.screen], size: .small)
    private static let pulls = CardOffer(id: "github/Pull Requests", places: [.insights], size: .medium)
    private static let offers = [containers, images, pulls]
    private static let settled: Set<String> = ["docker", "github"]

    private static func placed(_ id: String, _ size: CardSize, _ column: Int, _ row: Int) -> Placed {
        Placed(card: id, size: size, cell: CardLattice.Cell(column: column, row: row))
    }

    private static func cards(
        stored: CardArrangement? = nil,
        extensionCards: Bool = true,
        drawing: Set<String>
    ) -> ProjectScreenGrid.Cards {
        ProjectScreenGrid.cards(
            stored: stored,
            installed: (offers, settled),
            extensionCards: extensionCards,
            drawing: drawing
        )
    }

    // MARK: - No file

    @Test
    func with_no_file_the_default_has_the_cards_that_draw() {
        let result = Self.cards(drawing: ["docker/Containers", "docker/Images"])
        #expect(result.placed == [
            Self.placed("macterm/project", .wide, 0, 0),
            Self.placed("docker/Containers", .large, 0, 1),
            Self.placed("docker/Images", .small, 2, 1),
        ])
        #expect(result.running == ["docker/Containers", "docker/Images"])
    }

    @Test
    func with_no_file_a_card_that_draws_nothing_leaves_no_hole() {
        let result = Self.cards(drawing: ["docker/Images"])
        #expect(result.placed == [
            Self.placed("macterm/project", .wide, 0, 0),
            Self.placed("docker/Images", .small, 0, 1),
        ])
        #expect(result.running == ["docker/Containers", "docker/Images"], "a card that shows nothing still runs")
    }

    @Test
    func with_no_file_and_no_extension_card_that_draws_the_shortcuts_show() {
        let result = Self.cards(drawing: [])
        #expect(result.placed.map(\.card) == ["macterm/project", "macterm/shortcuts"])
    }

    @Test
    func a_remote_project_draws_and_runs_no_extension_card() {
        let result = Self.cards(extensionCards: false, drawing: ["docker/Containers"])
        #expect(result.placed.map(\.card) == ["macterm/project", "macterm/shortcuts"])
        #expect(result.running.isEmpty)
    }

    // MARK: - A file

    private static let stored = CardArrangement(
        screen: [
            placed("docker/Containers", .large, 0, 0),
            placed("macterm/project", .wide, 2, 0),
            placed("acme/Builds", .medium, 2, 1),
        ],
        insights: [],
        seen: CardOffer.builtIn.map(\.id) + ["docker/Containers", "docker/Images", "github/Pull Requests", "acme/Builds"]
    )

    @Test
    func a_file_draws_its_cards_at_their_cells() {
        let result = Self.cards(stored: Self.stored, drawing: ["docker/Containers"])
        #expect(result.placed == [
            Self.placed("docker/Containers", .large, 0, 0),
            Self.placed("macterm/project", .wide, 2, 0),
        ], "the card of acme, which is not installed, draws nothing")
        #expect(result.running == ["docker/Containers"], "a removed card does not run")
    }

    @Test
    func with_a_file_a_card_that_draws_nothing_is_left_out() {
        let result = Self.cards(stored: Self.stored, drawing: [])
        #expect(result.placed == [Self.placed("macterm/project", .wide, 2, 0)])
        #expect(result.running == ["docker/Containers"])
    }

    @Test
    func a_file_with_no_card_draws_nothing() {
        let empty = CardArrangement(screen: [], insights: [], seen: Self.stored.seen)
        #expect(Self.cards(stored: empty, drawing: ["docker/Containers"]).placed.isEmpty)
    }
}
