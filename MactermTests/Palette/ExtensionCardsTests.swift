import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The cards of extensions (design 017): which cards an installed
/// extension has, what a card shows after each run, one run, and when runs
/// happen. Most tests use a test extension of their own. The tests of
/// repository cards read the extensions of the repository.
@MainActor
struct ExtensionCardsTests {
    // MARK: - Fixture

    /// A store over one test extension `t` with `manifest` and `palettes`.
    private func makeStore(manifest: String, palettes: [String: String]) throws -> CustomPaletteStore {
        let extensions = TestRunFolder.url
            .appendingPathComponent("macterm-card-tests-\(UUID().uuidString)/extensions", isDirectory: true)
        let folder = extensions.appendingPathComponent("t", isDirectory: true)
        let palettesFolder = folder.appendingPathComponent("palettes", isDirectory: true)
        try FileManager.default.createDirectory(at: palettesFolder, withIntermediateDirectories: true)
        try manifest.write(to: folder.appendingPathComponent("extension.yaml"), atomically: true, encoding: .utf8)
        for (name, text) in palettes {
            try text.write(to: palettesFolder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        return CustomPaletteStore(extensionsURL: extensions, hotkeys: .isolated())
    }

    private static let manifest = """
    name: Test
    description: Cards for the tests
    icon: shippingbox
    cards:
      - { name: Containers, palette: docker }
      - { name: Images, palette: docker, node: images, every: 5m }
    """

    private static let docker = """
    name: Docker
    description: Containers
    requires: [docker]
    nodes:
      root: { list: containers, action: { copy: . } }
      images: { list: images, action: { copy: . } }
    """

    private static func row(_ title: String) -> CustomPaletteRow {
        CustomPaletteRow(title: title, subtitle: nil, icon: nil, match: [title], exports: [:], operand: title)
    }

    /// A runner that answers by command, counts its calls, and can hold a
    /// listing until `release()`.
    private final class FakeRunner: @unchecked Sendable {
        private let lock = NSLock()
        private var _outputs: [String: CustomPaletteCommandResult] = [:]
        private var _commands: [String] = []
        private var _held: [CheckedContinuation<Void, Never>] = []
        private var _holds = false
        var throwsTimeout = false

        var outputs: [String: CustomPaletteCommandResult] {
            get { lock.withLock { _outputs } }
            set { lock.withLock { _outputs = newValue } }
        }

        var commands: [String] { lock.withLock { _commands } }

        func hold() {
            lock.withLock { _holds = true }
        }

        func release() {
            let held = lock.withLock {
                _holds = false
                defer { _held = [] }
                return _held
            }
            held.forEach { $0.resume() }
        }

        var runner: CustomPaletteCommandRunner {
            { [self] _, environment, _ in
                let command = environment[CustomPaletteScript.commandVariable] ?? ""
                let holds = lock.withLock {
                    _commands.append(command)
                    return _holds
                }
                if holds { await withCheckedContinuation { continuation in lock.withLock { _held.append(continuation) } } }
                if throwsTimeout { throw CustomPaletteRunner.TimedOut() }
                return outputs[command] ?? CustomPaletteCommandResult(stdout: "", stderr: "no output for \(command)", status: 1)
            }
        }
    }

    nonisolated private static func ok(_ stdout: String) -> CustomPaletteCommandResult {
        CustomPaletteCommandResult(stdout: stdout, stderr: "", status: 0)
    }

    // MARK: - Which cards

    @Test
    func an_extension_lists_its_cards_in_manifest_order() throws {
        let store = try makeStore(manifest: Self.manifest, palettes: ["docker.yaml": Self.docker])
        let cards = ExtensionCard.all(in: store)
        #expect(cards.map(\.name) == ["Containers", "Images"])
        #expect(cards.map(\.node) == ["root", "images"])
        #expect(cards.map(\.paletteID) == ["t/docker", "t/docker"])
        #expect(cards.map(\.interval) == [.seconds(60), .seconds(300)])
        #expect(cards.first?.extensionName == "Test")
    }

    @Test
    func an_extension_whose_card_has_a_problem_has_no_cards() throws {
        let manifest = Self.manifest + "\n  - { name: Gone, palette: missing }\n"
        let store = try makeStore(manifest: manifest, palettes: ["docker.yaml": Self.docker])
        #expect(ExtensionCard.all(in: store).isEmpty)
        #expect(ExtensionCard.read(store).settled.isEmpty, "its places in cards.yaml stay")
    }

    /// The arrangement names a card by the extension and the name (design
    /// 018 §6), so a changed `every:` keeps its place. The runs key a card
    /// by every field, so a changed entry never shows the rows before it.
    @Test
    func a_card_is_named_by_its_extension_and_its_name() throws {
        let store = try makeStore(manifest: Self.manifest, palettes: ["docker.yaml": Self.docker])
        let cards = ExtensionCard.all(in: store)
        #expect(cards.map(\.id) == ["t/Containers", "t/Images"])
        #expect(ExtensionCard.read(store).settled == ["t"])

        let changed = Self.manifest.replacingOccurrences(of: "every: 5m", with: "every: 2m")
        let other = try ExtensionCard.all(in: makeStore(manifest: changed, palettes: ["docker.yaml": Self.docker]))
        #expect(other.map(\.id) == cards.map(\.id))
        #expect(other[1].runID != cards[1].runID)
        #expect(other[0].runID == cards[0].runID)
    }

    /// The title opens the root screen of the card's palette, with the
    /// palette's pill (Ethan, inbox 0929). The rows and the stats open the
    /// card's node, with the card's pill. The palette's root is `start`,
    /// and the `Images` card names `images`, so the two targets differ.
    @Test
    func the_title_opens_the_palette_root_and_the_rows_open_the_node() throws {
        let docker = Self.docker
            .replacingOccurrences(of: "nodes:\n", with: "root: start\nnodes:\n")
            .replacingOccurrences(of: "  root: {", with: "  start: {")
        let store = try makeStore(manifest: Self.manifest, palettes: ["docker.yaml": docker])
        let images = try #require(ExtensionCard.all(in: store).first { $0.name == "Images" })

        let title = try #require(images.titleTarget(in: store))
        #expect(title.paletteID == "t/docker")
        #expect(title.node == "start")
        #expect(title.pill.title == "Docker")

        #expect(images.nodeTarget.paletteID == "t/docker")
        #expect(images.nodeTarget.node == "images")
        #expect(images.nodeTarget.pill.title == "Images")
        #expect(title != images.nodeTarget)

        // A store that does not have the palette (the extension was removed)
        // gives no target, and the title opens nothing.
        let other = try makeStore(manifest: "name: Other\ndescription: None\n", palettes: [:])
        #expect(images.titleTarget(in: other) == nil)
    }

    /// A click on a row that enters a node opens the palette on a path
    /// (Ethan, inbox 0969): the root, the card's node, then the row's
    /// screen with the row's exports. A card on the root has no middle
    /// screen. The row is built as the card builds it.
    @Test
    func a_row_click_opens_the_row_screen_under_its_parents() throws {
        let docker = Self.docker
            .replacingOccurrences(
                of: "images: { list: images, action: { copy: . } }",
                with: "images: { list: images, export: { IMAGE: . }, enter: image }\n"
                    + "  image: { items: [{ title: Remove, action: { copy: x } }] }"
            )
        let store = try makeStore(manifest: Self.manifest, palettes: ["docker.yaml": docker])
        let cards = ExtensionCard.all(in: store)
        let images = try #require(cards.first { $0.name == "Images" })
        let containers = try #require(cards.first { $0.name == "Containers" })
        let root = try #require(images.titleTarget(in: store))
        let listing = try #require(store.palette(id: "t/docker")?.nodes["images"]?.listing)

        let state = TestModel.appState()
        let context = PaletteContext(appState: state, projectStore: TestModel.projectStore(state))
        let row = CustomPaletteRow(
            title: "nginx",
            subtitle: nil,
            icon: nil,
            match: ["nginx"],
            exports: ["IMAGE": "nginx"],
            operand: "nginx"
        )
        let item = CustomPaletteScope(target: images.nodeTarget)
            .listedItem(row, at: 0, listing: listing, nodeIcon: nil, context: context)
        guard case let .open(path) = images.click(on: item, option: false, in: store),
              case let .custom(screen) = path.last
        else {
            Issue.record("a row that enters a node opens the palette")
            return
        }
        #expect(path.dropLast() == [.custom(root), .custom(images.nodeTarget)])
        #expect(path.map(\.pill.title) == ["Docker", "Images", "nginx"])
        #expect(screen.node == "image")
        #expect(screen.exports["IMAGE"] == "nginx")

        guard case let .open(rootPath) = containers.click(on: item, option: false, in: store) else {
            Issue.record("a row that enters a node opens the palette")
            return
        }
        #expect(rootPath == [.custom(root), .custom(screen)])

        // A stats card's node is not in the path: its screen only repeats
        // the card's numbers (Ethan, UI review 1073).
        let stats = ExtensionCard(
            id: images.id, runID: images.runID, extensionName: images.extensionName, icon: images.icon,
            name: images.name, paletteID: images.paletteID, node: images.node, interval: images.interval,
            places: images.places, size: .small, template: .stats
        )
        guard case let .open(statsPath) = stats.click(on: item, option: false, in: store) else {
            Issue.record("a stat that enters a node opens the palette")
            return
        }
        #expect(statsPath == [.custom(root), .custom(screen)])

        // ⌥ on a row with no alt: opens the path, as a plain click does.
        guard case let .open(optionPath) = images.click(on: item, option: true, in: store) else {
            Issue.record("⌥ on a row with no alt: opens the palette")
            return
        }
        #expect(optionPath == path)

        // A store with no such palette still opens the row's screen.
        let other = try makeStore(manifest: "name: Other\ndescription: None\n", palettes: [:])
        #expect(images.rowPath(to: .custom(screen), in: other) == [.custom(screen)])
    }

    /// A screen that lists the same things as the root is not in the path
    /// (Ethan, issue 1578): a card of open items under a root of all items
    /// opens a row as root > row, and its count opens the root. A root
    /// that is a menu keeps the card's node.
    @Test
    func a_screen_that_repeats_the_root_is_not_in_the_path() throws {
        let manifest = """
        name: Test
        description: Cards for the tests
        icon: shippingbox
        cards:
          - { name: Open, palette: pulls, node: open, at: { small: { node: count, template: stats } } }
          - { name: Menu, palette: menu, node: open }
        """
        let pulls = """
        name: Pulls
        description: Pull requests
        requires: [gh]
        root: all
        nodes:
          all: { list: all, export: { NUMBER: . }, enter: pull }
          open: { list: open, export: { NUMBER: . }, enter: pull }
          count: { list: count, detail: ., enter: open }
          pull: { items: [{ title: Check Out, action: { copy: x } }] }
        """
        let menu = """
        name: Menu
        description: A menu first
        requires: [gh]
        root: start
        nodes:
          start: { items: [{ title: All, enter: all }] }
          all: { list: all, export: { NUMBER: . }, enter: pull }
          open: { list: open, export: { NUMBER: . }, enter: pull }
          pull: { items: [{ title: Check Out, action: { copy: x } }] }
        """
        let store = try makeStore(manifest: manifest, palettes: ["pulls.yaml": pulls, "menu.yaml": menu])
        let cards = ExtensionCard.all(in: store)
        let open = try #require(cards.first { $0.name == "Open" })
        let root = try #require(open.titleTarget(in: store))
        let pull = PaletteScopeID.custom(open.nodeTarget.entering(
            "pull", pill: PalettePill(title: "#45", icon: nil), adding: ["NUMBER": "45"]
        ))
        #expect(open.rowPath(to: pull, in: store) == [.custom(root), pull])

        let count = open.at(.small)
        let list = PaletteScopeID.custom(count.nodeTarget.entering(
            "open", pill: PalettePill(title: "Pull Requests", icon: nil), adding: [:]
        ))
        #expect(count.rowPath(to: list, in: store) == [.custom(root)])

        let inMenu = try #require(cards.first { $0.name == "Menu" })
        let menuRoot = try #require(inMenu.titleTarget(in: store))
        let menuPull = PaletteScopeID.custom(inMenu.nodeTarget.entering(
            "pull", pill: PalettePill(title: "#45", icon: nil), adding: ["NUMBER": "45"]
        ))
        #expect(inMenu.rowPath(to: menuPull, in: store) == [.custom(menuRoot), .custom(inMenu.nodeTarget), menuPull])
    }

    /// A row's screen with exports is the row's own part of the list, so
    /// it stays, also when its rows enter the node of the root's rows: a
    /// folder of a palette that goes down through folders.
    @Test
    func a_screen_with_exports_stays_in_the_path() throws {
        let manifest = """
        name: Test
        description: Cards for the tests
        icon: shippingbox
        cards:
          - { name: Folders, palette: folders }
        """
        let folders = """
        name: Folders
        description: Folders
        requires: [ls]
        root: top
        nodes:
          top: { list: ls, export: { DIR: . }, enter: dir }
          dir: { list: ls "$DIR", export: { DIR: . }, enter: dir }
        """
        let store = try makeStore(manifest: manifest, palettes: ["folders.yaml": folders])
        let card = try #require(ExtensionCard.all(in: store).first)
        let root = try #require(card.titleTarget(in: store))
        let dir = PaletteScopeID.custom(card.nodeTarget.entering(
            "dir", pill: PalettePill(title: "src", icon: nil), adding: ["DIR": "src"]
        ))
        #expect(card.rowPath(to: dir, in: store) == [.custom(root), dir])
    }

    /// The cards of the repository with the rule of issue 1578: the level
    /// of the card goes when the root lists the same things (GitHub,
    /// Docker, Podman), and stays under a menu (Kubernetes). The row is a
    /// line of the card's output, built as the card builds it, and its
    /// screen has the exports of the row.
    @Test(arguments: [
        (
            "github/Pull Requests",
            #"{"number":45,"url":"https://x/45","title":"Fix","author":"me"}"#,
            true,
            ["NUMBER": "45", "URL": "https://x/45"]
        ),
        (
            "github/Issues",
            #"{"number":45,"url":"https://x/45","title":"Fix","author":"me"}"#,
            true,
            ["NUMBER": "45", "URL": "https://x/45"]
        ),
        ("docker/Containers", #"{"id":"abc","name":"web","image":"nginx","status":"Up"}"#, true, ["CONTAINER": "abc"]),
        ("podman/Containers", #"{"id":"abc","name":"web","image":"nginx","status":"Up"}"#, true, ["CONTAINER": "abc"]),
        ("kubernetes/Pods Not Ready", #"{"name":"web","namespace":"prod","phase":"Pending"}"#, false, ["POD": "web", "NAMESPACE": "prod"]),
    ] as [(String, String, Bool, [String: String])])
    func a_repository_card_opens_a_row_with_the_levels_it_needs(
        id: String, line: String, skipsCard: Bool, exports: [String: String]
    ) throws {
        let store = Self.repositoryStore()
        let card = try #require(ExtensionCard.all(in: store).first { $0.id == id })
        let node = try #require(store.palette(id: card.paletteID)?.nodes[card.node])
        let listing = try #require(node.listing)
        let row = try #require(CustomPaletteRows.parse(output: line, listing: listing).first)
        let state = TestModel.appState()
        let context = PaletteContext(appState: state, projectStore: TestModel.projectStore(state))
        let item = CustomPaletteScope(target: card.nodeTarget)
            .listedItem(row, at: 0, listing: listing, nodeIcon: node.fixedIcon, context: context)
        guard case let .open(path) = card.click(on: item, option: false, in: store),
              case let .custom(screen) = path.last
        else {
            Issue.record("a row of \(id) opens the palette")
            return
        }
        let root = try #require(card.titleTarget(in: store))
        let parents: [PaletteScopeID] = skipsCard ? [.custom(root)] : [.custom(root), .custom(card.nodeTarget)]
        #expect(Array(path.dropLast()) == parents)
        #expect(screen.exports == exports)
    }

    /// The count of a small GitHub card opens the root's list, one level.
    @Test(arguments: ["github/Pull Requests", "github/Issues"])
    func a_github_count_opens_the_root_list(id: String) throws {
        let store = Self.repositoryStore()
        let card = try #require(ExtensionCard.all(in: store).first { $0.id == id }).at(.small)
        #expect(card.template == .stats)
        let palette = try #require(store.palette(id: card.paletteID))
        guard case let .enter(entered) = palette.nodes[card.node]?.listing?.outcome else {
            Issue.record("the count of \(id) enters a screen")
            return
        }
        let root = try #require(card.titleTarget(in: store))
        let screen = PaletteScopeID.custom(card.nodeTarget.entering(
            entered, pill: PalettePill(title: "Pull Requests", icon: nil), adding: [:]
        ))
        #expect(card.rowPath(to: screen, in: store) == [.custom(root)])
    }

    /// A row with only an action runs it, and ⌥ runs a row's `alt:` before
    /// any screen opens, as in the palette.
    @Test
    func a_row_click_runs_an_action_or_the_alt() throws {
        let store = try makeStore(manifest: Self.manifest, palettes: ["docker.yaml": Self.docker])
        let images = try #require(ExtensionCard.all(in: store).first { $0.name == "Images" })
        let action = PaletteItem(id: "row", title: "nginx", subtitle: nil, action: {})
        guard case .action = images.click(on: action, option: false, in: store) else {
            Issue.record("a row with only an action runs it")
            return
        }
        guard case .action = images.click(on: action, option: true, in: store) else {
            Issue.record("⌥ on a row with no alt: runs its action")
            return
        }

        let screen = PaletteScopeID.custom(images.nodeTarget.entering(
            "image", pill: PalettePill(title: "nginx", icon: nil), adding: [:]
        ))
        let both = PaletteItem(
            id: "row", title: "nginx", subtitle: nil, opensScope: screen,
            alt: PaletteAltAction(title: "Copy") {}, action: {}
        )
        guard case .alt = images.click(on: both, option: true, in: store) else {
            Issue.record("⌥ runs the alt: of a row")
            return
        }
    }

    @Test
    func a_card_has_its_place_and_size() throws {
        let manifest = Self.manifest + "\n  - { name: Pods, palette: docker, place: insights, size: large, sizes: [large, medium] }\n"
        let cards = try ExtensionCard.all(in: makeStore(manifest: manifest, palettes: ["docker.yaml": Self.docker]))
        #expect(cards.map(\.places) == [[.screen, .insights], [.screen, .insights], [.insights]])
        #expect(cards.map(\.size) == [.medium, .medium, .large])
        #expect(cards.map(\.offer.sizes) == [CardSize.extensionSizes, CardSize.extensionSizes, [.medium, .large]])
    }

    /// `at:` gives a card another node and template at a size (issue 1365).
    /// The card keeps its id, and each node has its own runs.
    @Test
    func a_card_shows_another_node_at_a_size() throws {
        let manifest = Self.manifest + """

          - name: Count
            palette: docker
            node: images
            at: { small: { node: root, template: list }, large: {} }
            replaces: [{ card: t/Old, size: small }, { card: macterm/git }]
        """
        let cards = try ExtensionCard.all(in: makeStore(manifest: manifest, palettes: ["docker.yaml": Self.docker]))
        let card = try #require(cards.last)
        #expect(card.node == "images")
        #expect(card.at(.small).node == "root")
        #expect(card.at(.small).id == card.id)
        #expect(card.at(.small).runID != card.runID)
        #expect(card.at(.medium) == card)
        #expect(card.at(.large).node == "images", "an empty entry leaves the node of the card")
        #expect(card.offer.replaces == [CardReplacement(card: "t/Old", size: .small), CardReplacement(card: "macterm/git")])
        let plain = try #require(cards.first)
        for size in CardSize.allCases {
            #expect(plain.at(size) == plain, "a card with no at: is the same at every size")
        }
    }

    @Test
    func an_extension_with_a_palette_that_does_not_read_is_not_settled() throws {
        let store = try makeStore(manifest: Self.manifest, palettes: ["docker.yaml": Self.docker, "broken.yaml": "name: ["])
        let read = ExtensionCard.read(store)
        #expect(read.cards.map(\.name) == ["Containers", "Images"], "its cards still show")
        #expect(read.settled.isEmpty, "a file under an edit does not drop its places")
    }

    // MARK: - What a card shows

    @Test
    func a_card_shows_a_spinner_until_its_first_run_ends() {
        #expect(ExtensionCardState().display == .loading)
    }

    @Test
    func a_card_gets_at_most_the_row_limit_and_counts_the_rest() {
        var card = ExtensionCardState()
        let limit = ExtensionCardState.rowLimit
        let rows = (1 ... limit + 2).map { Self.row("c\($0)") }
        card.apply(.rows(rows))
        #expect(card.display == .rows(Array(rows.prefix(limit)), more: 2, problem: nil))
    }

    /// A card always draws its card (Ethan, UI review 0927).
    @Test
    func an_empty_result_draws_a_card_with_one_quiet_line() {
        var card = ExtensionCardState()
        card.apply(.rows([]))
        #expect(card.display == .empty)
        #expect(card.display.problem == nil)
    }

    /// A failed `when:` draws the card with its reason, and hides the rows
    /// of an earlier run: they are of a time when the card applied.
    @Test
    func a_failed_when_draws_a_card_with_its_reason() {
        var card = ExtensionCardState()
        card.apply(.rows([Self.row("api")]))
        card.apply(.unavailable("Docker is not running"))
        #expect(card.display == .problem("Docker is not running"))
        card.apply(.rows([Self.row("web")]))
        #expect(card.display == .rows([Self.row("web")], more: 0, problem: nil))
    }

    /// The rows of a time when the card applied do not come back with a
    /// later failure.
    @Test
    func a_failure_after_a_failed_when_shows_no_old_rows() {
        var card = ExtensionCardState()
        card.apply(.rows([Self.row("api")]))
        card.apply(.unavailable("Docker is not running"))
        card.apply(.failed("daemon down"))
        #expect(card.display == .problem("daemon down"))
    }

    @Test
    func a_failure_keeps_the_old_rows_with_the_error() {
        var card = ExtensionCardState()
        card.apply(.rows([Self.row("api")]))
        card.apply(.failed("daemon down"))
        #expect(card.display == .rows([Self.row("api")], more: 0, problem: "daemon down"))
        card.apply(.rows([Self.row("web")]))
        #expect(card.display == .rows([Self.row("web")], more: 0, problem: nil))
    }

    @Test
    func a_failure_with_no_rows_shows_the_error() {
        var card = ExtensionCardState()
        card.apply(.failed("daemon down"))
        #expect(card.display == .problem("daemon down"))
    }

    /// The title's warning glyph shows for every failed run, with old rows
    /// or with none, so a first run that failed reads as a failure.
    @Test
    func every_failure_puts_its_error_on_the_title() {
        var card = ExtensionCardState()
        card.apply(.failed("daemon down"))
        #expect(card.display.problem == "daemon down")
        card.apply(.rows([Self.row("api")]))
        #expect(card.display.problem == nil)
        card.apply(.needs(["docker"]))
        #expect(card.display.problem == "Needs docker")
        #expect(ExtensionCardState().display.problem == nil)
    }

    @Test
    func a_missing_program_shows_needs() {
        var card = ExtensionCardState()
        card.apply(.needs(["docker"]))
        #expect(card.display == .problem("Needs docker"))
    }

    // MARK: - One run

    private func run(_ fake: FakeRunner, palette text: String = Self.docker) async throws -> ExtensionCardState.Outcome {
        let store = try makeStore(manifest: Self.manifest, palettes: ["docker.yaml": text])
        let card = try #require(ExtensionCard.all(in: store).first)
        let palette = try #require(store.palette(id: card.paletteID))
        return await ExtensionCardRuns.run(
            card, palette: palette, in: (environment: [:], directory: "/tmp"), runner: fake.runner, conditionRunner: fake.runner
        )
    }

    @Test
    func a_run_gives_the_rows_of_the_listing() async throws {
        let fake = FakeRunner()
        fake.outputs = ["containers": Self.ok("api\nweb\n")]
        guard case let .rows(rows) = try await run(fake) else {
            Issue.record("no rows")
            return
        }
        #expect(rows.map(\.title) == ["api", "web"])
    }

    @Test
    func a_passed_when_lists() async throws {
        let fake = FakeRunner()
        fake.outputs = ["containers": Self.ok("api\n"), "up-check": Self.ok("")]
        let palette = Self.docker.replacingOccurrences(of: "requires: [docker]", with: "when: { run: up-check }")
        guard case let .rows(rows) = try await run(fake, palette: palette) else {
            Issue.record("no rows")
            return
        }
        #expect(rows.map(\.title) == ["api"])
    }

    @Test
    func a_failed_when_skips_the_listing() async throws {
        let fake = FakeRunner()
        fake.outputs = ["containers": Self.ok("api\n")]
        let palette = Self.docker.replacingOccurrences(of: "requires: [docker]", with: "when: { run: up-check }")
        #expect(try await run(fake, palette: palette) == .unavailable(CustomPaletteCondition.defaultReason))
        #expect(!fake.commands.contains("containers"))
    }

    /// A card whose node lost its list since the store read it shows an
    /// error, not an empty card.
    @Test
    func a_card_whose_node_has_no_list_fails() async throws {
        let store = try makeStore(manifest: Self.manifest, palettes: ["docker.yaml": Self.docker])
        let read = try #require(ExtensionCard.all(in: store).first)
        let card = ExtensionCard(
            id: read.id, runID: read.runID, extensionName: read.extensionName, icon: read.icon, name: read.name,
            paletteID: read.paletteID, node: "gone", interval: read.interval, places: read.places, size: read.size,
            template: read.template
        )
        let palette = try #require(store.palette(id: card.paletteID))
        let outcome = await ExtensionCardRuns.run(
            card, palette: palette, in: (environment: [:], directory: "/tmp"), runner: FakeRunner().runner,
            conditionRunner: FakeRunner().runner
        )
        #expect(outcome == .failed("node \"gone\" has no list:"))
    }

    @Test
    func a_failed_when_gives_the_reason_of_the_file() async throws {
        let fake = FakeRunner()
        let palette = Self.docker.replacingOccurrences(
            of: "requires: [docker]", with: "when: { run: up-check, unavailable: Docker is not running }"
        )
        #expect(try await run(fake, palette: palette) == .unavailable("Docker is not running"))
    }

    /// A store over the extensions of the repository.
    private static func repositoryStore() -> CustomPaletteStore {
        let extensions = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("extensions", isDirectory: true)
        return CustomPaletteStore(extensionsURL: extensions, hotkeys: .isolated())
    }

    /// A repository card whose `when:` fails draws its card with the
    /// reason of its file (Ethan, UI review 0927), and its listing never
    /// runs. Kubernetes has no `when:`: its listing says "Needs kubectl".
    @Test(arguments: [
        "claude-code/Sessions", "docker/Containers", "podman/Containers", "git/Status", "git/Branches", "git/Worktrees",
        "github/Pull Requests", "github/Issues",
    ])
    func a_repository_card_whose_when_fails_shows_its_reason(id: String) async throws {
        let store = Self.repositoryStore()
        let card = try #require(ExtensionCard.all(in: store).first { $0.id == id })
        let palette = try #require(store.palette(id: card.paletteID))
        let condition = try #require(palette.condition, "the palette has a when:")
        let fake = FakeRunner()
        fake.outputs = [condition.command: CustomPaletteCommandResult(stdout: "", stderr: "", status: 127)]
        let outcome = await ExtensionCardRuns.run(
            card, palette: palette, in: (environment: [:], directory: "/tmp"), runner: fake.runner, conditionRunner: fake.runner
        )
        #expect(condition.reason != CustomPaletteCondition.defaultReason, "the file names its reason")
        #expect(outcome == .unavailable(condition.reason))
        #expect(fake.commands == [condition.command], "only the when: ran")
        var state = ExtensionCardState()
        state.apply(outcome)
        #expect(state.display == .problem(condition.reason))
    }

    /// Runs `command` as a listing does (`sh -o errexit -c`), with only
    /// `bin` before the system folders on the PATH.
    private static func runListing(
        _ command: String, bin: URL, environment: [String: String] = [:]
    ) throws -> (status: Int32, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-o", "errexit", "-c", command]
        process.environment = environment.merging(["PATH": "\(bin.path):/usr/bin:/bin"]) { _, new in new }
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// A folder with one program in it, a script of `body`.
    private static func stubBin(_ name: String, body: String) throws -> URL {
        let bin = TestRunFolder.url.appendingPathComponent("macterm-card-stub-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let file = bin.appendingPathComponent(name)
        try "#!/bin/sh\n\(body)\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return bin
    }

    /// The Pods Not Ready card fails with a reason while the cluster does not
    /// answer, so the card shows it, and exits 127 with no kubectl, so the
    /// card says "Needs kubectl".
    @Test
    func the_pods_not_ready_card_fails_with_a_reason_while_the_cluster_does_not_answer() throws {
        let palette = try #require(Self.repositoryStore().palette(id: "kubernetes/kubernetes"))
        let command = try #require(palette.nodes["not-ready"]?.listing?.command)
        let down = try Self.stubBin("kubectl", body: "exit 1")
        defer { try? FileManager.default.removeItem(at: down) }
        let result = try Self.runListing(command, bin: down)
        #expect(result.status != 0)
        #expect(result.stderr == "The cluster does not answer")
        let empty = try Self.stubBin("other", body: "exit 0")
        defer { try? FileManager.default.removeItem(at: empty) }
        #expect(try Self.runListing(command, bin: empty).status == 127)
    }

    /// A temporary folder where scripts run with a git of no user config.
    private struct GitFolder {
        let url = TestRunFolder.url.appendingPathComponent("macterm-git-card-\(UUID().uuidString)")

        init() throws {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        func remove() {
            try? FileManager.default.removeItem(at: url)
        }

        /// The output of `script`, run as a listing runs. `date` is the date
        /// of its commits, in seconds.
        func sh(_ script: String, date: Int = 1_700_000_000) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-o", "errexit", "-c", script]
            process.currentDirectoryURL = url
            process.environment = [
                "PATH": "/usr/bin:/bin", "HOME": url.path, "GIT_CONFIG_NOSYSTEM": "1",
                "GIT_AUTHOR_NAME": "a", "GIT_AUTHOR_EMAIL": "a@a", "GIT_COMMITTER_NAME": "a", "GIT_COMMITTER_EMAIL": "a@a",
                "GIT_COMMITTER_DATE": "\(date) +0000", "GIT_AUTHOR_DATE": "\(date) +0000",
            ]
            let output = Pipe()
            let errors = Pipe()
            process.standardOutput = output
            process.standardError = errors
            try process.run()
            let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let problem = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            #expect(process.terminationStatus == 0, "\(problem)")
            return text
        }
    }

    /// The Status card of the Git extension takes the place of Macterm's
    /// Git card on the project screen (issue 1368).
    @Test
    func the_git_extension_has_the_status_card() throws {
        let cards = ExtensionCard.all(in: Self.repositoryStore()).filter { $0.id.hasPrefix("git/") }
        #expect(cards.map(\.id) == ["git/Status", "git/Branches", "git/Worktrees"])
        let offer = try #require(cards.first).offer
        #expect(offer.size == .small && offer.sizes == [.small, .medium] && offer.places == [.screen])
        #expect(offer.replaces == [CardReplacement(card: "macterm/git")])
        #expect(!CardOffer.builtIn.contains { $0.id == "macterm/git" && $0.places.contains(.screen) })
    }

    /// The three lines of the Status card: the branch, ahead and behind,
    /// and the count of changed files.
    @Test
    func the_status_card_shows_the_branch_the_counts_and_the_changed_files() throws {
        let command = try #require(Self.repositoryStore().palette(id: "git/branches")?.nodes["status"]?.listing?.command)
        let repo = try GitFolder()
        defer { repo.remove() }
        func lines() throws -> [String] {
            try repo.sh(command).split(separator: "\n").map { line in
                let row = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: String])
                return try #require(row["title"])
            }
        }
        _ = try repo.sh("git init -q -b main . && echo '*' > .git/info/exclude")
        #expect(try lines() == ["main", "No upstream", "No changes"], "no commit yet")

        _ = try repo.sh("echo 1 > a && echo 1 > b && git add -f a b && git commit -q -m one")
        _ = try repo.sh("git branch base && git switch -q -c 'o\"ld' --track base")
        #expect(try lines() == ["o\"ld", "↑0   ↓0", "No changes"])

        // One commit on each side, then a staged, a changed and a new file.
        _ = try repo.sh("git commit -q --allow-empty -m two && git commit -q --allow-empty -m three")
        _ = try repo.sh("git switch -q base && git commit -q --allow-empty -m four && git switch -q -")
        _ = try repo.sh("git mv a c && echo 2 > b && : > .git/info/exclude && echo 1 > 'new file'")
        #expect(try lines() == ["o\"ld", "↑2   ↓1", "3 changed"])

        _ = try repo.sh("git branch -q -D base")
        #expect(try lines()[1] == "No upstream", "an upstream branch that is gone has no counts")

        _ = try repo.sh("git switch -q --detach")
        let commit = try repo.sh("git rev-parse HEAD").prefix(7)
        #expect(try lines() == ["HEAD \(commit)", "No upstream", "3 changed"])
    }

    /// The Branches card lists the local branches, the branch with the
    /// latest commit first.
    /// The detail is the age of the latest commit, or Current for the
    /// branch that is checked out.
    @Test
    func the_branches_card_lists_the_latest_commit_first_and_marks_the_current_one() throws {
        let palette = try #require(Self.repositoryStore().palette(id: "git/branches"))
        let command = try #require(palette.nodes["branches"]?.listing?.command)
        let repo = try GitFolder()
        defer { repo.remove() }
        let now = Int(Date().timeIntervalSince1970)
        func sh(_ script: String, date: Int? = nil) throws -> String {
            try repo.sh(script, date: date ?? now)
        }
        _ = try sh("git init -q -b main && git commit -q --allow-empty -m one", date: now - 3 * 86400)
        _ = try sh("git branch 'o\"ld' && git switch -q -c new && git commit -q --allow-empty -m two", date: now - 2 * 3600)
        _ = try sh("git switch -q main")
        #expect(try sh(command).split(separator: "\n") == [
            #"{"name":"new","detail":"2h"}"#,
            #"{"name":"main","detail":"Current"}"#,
            #"{"name":"o\"ld","detail":"3d"}"#,
        ])
    }

    /// A GitHub card in a folder with no GitHub repository fails with one
    /// short line, so the card shows it (gh.sh).
    /// The small cards ask `gh api`, which puts the field that needs the
    /// repository before the line.
    @Test(arguments: [
        "no git remotes found",
        "none of the git remotes configured for this repository point to a known GitHub host",
        "error parsing \"owner\" value: no git remotes found",
        "set the GH_HOST environment variable to specify which GitHub host to use",
        "error parsing \"owner\" value: set the GH_HOST environment variable to specify which GitHub host to use",
        "error parsing \"owner\" value: none of the git remotes configured for this repository point to a known GitHub host",
    ])
    func a_github_card_with_no_repository_fails_with_one_line(message: String) throws {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("extensions/github", isDirectory: true)
        let bin = try Self.stubBin("gh", body: "echo '\(message)' >&2; exit 1")
        defer { try? FileManager.default.removeItem(at: bin) }
        let result = try Self.runListing(
            "\"$MACTERM_EXTENSION_DIR/gh.sh\" --card pr list",
            bin: bin,
            environment: ["MACTERM_EXTENSION_DIR": folder.path]
        )
        #expect(result.status != 0)
        #expect(result.stderr == "Not a GitHub repository")
    }

    /// The other usual errors of gh are one short line in a card, so that a
    /// small card shows all of it (UI review 1380, `ProjectCardGridTests`
    /// measures the lines). The palette keeps the longer line.
    @Test(arguments: [
        (
            message: "To get started with GitHub CLI, please run:  gh auth login",
            status: 4,
            line: "Not logged in to GitHub. Run gh auth login"
        ),
        (
            message: "HTTP 401: Bad credentials (https://api.github.com/graphql)\nTry authenticating with:  gh auth login",
            status: 1,
            line: "GitHub refused the login. Run gh auth login"
        ),
        (message: "gh: Bad credentials (HTTP 401)", status: 1, line: "GitHub refused the login. Run gh auth login"),
        (
            message: "error connecting to api.github.com\ncheck your internet connection or https://githubstatus.com",
            status: 1,
            line: "Cannot connect to GitHub"
        ),
        (
            message: "Post \"https://api.github.com/graphql\": dial tcp 127.0.0.1:9: connect: connection refused",
            status: 1,
            line: "Cannot connect to GitHub"
        ),
        (
            message: "Post \"https://api.github.com/graphql\": net/http: TLS handshake timeout",
            status: 1,
            line: "Cannot connect to GitHub"
        ),
        (
            message: "GraphQL: Could not resolve to a Repository with the name \"o/r\". (repository)",
            status: 1,
            line: "Repository not found"
        ),
        (message: "gh: Could not resolve to a Repository with the name \"o/r\".", status: 1, line: "Repository not found"),
        (message: "the \"o/r\" repository has disabled issues", status: 1, line: "Issues are turned off"),
        (
            message: "GraphQL: API rate limit exceeded for user ID 1. (repository)",
            status: 1,
            line: "GitHub rate limit reached. Try again later"
        ),
        (
            message: "HTTP 403: You have exceeded a secondary rate limit. (https://api.github.com/graphql)",
            status: 1,
            line: "GitHub rate limit reached. Try again later"
        ),
        (
            message: "GraphQL: Resource protected by organization SAML enforcement. You must grant your OAuth token access. (repository)",
            status: 1,
            line: "No access to this repository"
        ),
        (
            message: "GraphQL: Resource not accessible by personal access token (repository.issues)",
            status: 1,
            line: "The GitHub token lacks a permission"
        ),
        (
            message: "GraphQL: The o organization has enabled OAuth App access restrictions. (repository)",
            status: 1,
            line: "No access to this repository"
        ),
        (
            message: "GraphQL: o forbids access via a personal access token (classic). (repository)",
            status: 1,
            line: "No access to this repository"
        ),
        (message: "HTTP 403: Forbidden (https://api.github.com/graphql)", status: 1, line: "No access to this repository"),
        (message: "HTTP 429: 429 Too Many Requests", status: 1, line: "GitHub rate limit reached. Try again later"),
        (
            message: "none of the git remotes configured for this repository correspond to the GH_HOST environment variable.",
            status: 1,
            line: "No git remote on your GH_HOST"
        ),
        (
            message: "GraphQL: Something went wrong while executing your query.",
            status: 1,
            line: "GitHub has a problem. Try again later"
        ),
        (
            message: "invalid character \"<\" looking for beginning of value",
            status: 1,
            line: "GitHub has a problem. Try again later"
        ),
        (message: "unexpected end of JSON input", status: 1, line: "GitHub has a problem. Try again later"),
        (message: "A new release of gh is available", status: 0, line: "A new release of gh is available"),
        (message: "HTTP 502: Bad Gateway (https://api.github.com/graphql)", status: 1, line: "GitHub has a problem. Try again later"),
        (message: "unknown flag: --json", status: 1, line: "unknown flag: --json"),
    ])
    func a_github_card_gives_a_short_line_for_an_error(message: String, status: Int, line: String) throws {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("extensions/github", isDirectory: true)
        let bin = try Self.stubBin("gh", body: "echo '\(message)' >&2; exit \(status)")
        defer { try? FileManager.default.removeItem(at: bin) }
        func run(_ arguments: String) throws -> (status: Int32, stderr: String) {
            let result = try Self.runListing(
                "\"$MACTERM_EXTENSION_DIR/gh.sh\" \(arguments)",
                bin: bin,
                environment: ["MACTERM_EXTENSION_DIR": folder.path]
            )
            return (result.status, result.stderr)
        }
        let card = try run("--card pr list")
        #expect(card.status == Int32(status))
        #expect(card.stderr == line)
        let palette = try run("pr list")
        #expect(palette.stderr == (status == 4 ? "Not logged in to GitHub. Run gh auth login in a terminal." : message))
    }

    /// Each GitHub card at small asks GitHub for the total count of the open
    /// items of the project's repository in one call, not for a list
    /// (issue 0928). Its filter gives the count as the row's detail, and
    /// no row when the answer has no count.
    @Test(arguments: [
        (palette: "github/pull-requests", field: "pullRequests", label: "Pull Requests"),
        (palette: "github/issues", field: "issues", label: "Issues"),
    ])
    func a_small_github_card_asks_for_the_total_count(palette id: String, field: String, label: String) throws {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("extensions/github", isDirectory: true)
        let palette = try #require(Self.repositoryStore().palette(id: id))
        let node = try #require(palette.nodes["count"])
        let command = try #require(node.listing?.command)
        let arguments = TestRunFolder.url.appendingPathComponent("macterm-gh-args-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: arguments) }
        let bin = try Self.stubBin("gh", body: "printf '%s\\0' \"$@\" > '\(arguments.path)'")
        defer { try? FileManager.default.removeItem(at: bin) }
        let result = try Self.runListing(command, bin: bin, environment: ["MACTERM_EXTENSION_DIR": folder.path])
        #expect(result.status == 0)
        let asked = try String(contentsOf: arguments, encoding: .utf8)
            .split(separator: "\0", omittingEmptySubsequences: false).dropLast().map(String.init)
        #expect(Array(asked.prefix(2)) == ["api", "graphql"])
        #expect(asked.contains { $0.contains("\(field)(states: OPEN) { totalCount }") })
        #expect(asked.contains("owner={owner}"))
        #expect(asked.contains("name={repo}"))
        let jqIndex = try #require(asked.firstIndex(of: "--jq"))
        let filter = asked[jqIndex + 1]
        let count = "{\"data\":{\"repository\":{\"\(field)\":{\"totalCount\":1104}}}}"
        #expect(try Self.jq(filter, count) == "{\"title\":\"\(label)\",\"count\":\"1104\"}")
        #expect(try Self.jq(filter, "{\"data\":{\"repository\":null}}").isEmpty)
        if field == "issues" {
            let off = "{\"data\":{\"repository\":{\"hasIssuesEnabled\":false,\"issues\":{\"totalCount\":0}}}}"
            let failed = try Self.runJQ(filter, off)
            #expect(failed.status != 0 && failed.stdout.isEmpty, "no 0 when issues are turned off")
            #expect(failed.stderr.contains("repository has disabled issues"), "gh.sh knows this line")
        }
        // The label is the card's name, so the card does not draw it twice
        // (`ExtensionCardStats.label`, UI review 1073).
        let card = try #require(ExtensionCard.all(in: Self.repositoryStore()).first { $0.paletteID == id })
        #expect(card.at(.small).node == "count" && card.name == label)
    }

    /// The output of `jq -c` with `filter` on `input`, as `gh --jq` gives it.
    private static func jq(_ filter: String, _ input: String) throws -> String {
        try runJQ(filter, input).stdout
    }

    private static func runJQ(_ filter: String, _ input: String) throws -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/jq")
        process.arguments = ["-c", filter]
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        stdin.fileHandleForWriting.write(Data(input.utf8))
        try stdin.fileHandleForWriting.close()
        let output = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let errors = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, output.trimmingCharacters(in: .whitespacesAndNewlines), errors)
    }

    /// GitHub has one card for each list (issue 1365): the count at small,
    /// the list at the other sizes and in Insights. An arrangement of the
    /// time of the count cards gets it at small in the place of the count.
    @Test
    func github_has_one_card_for_each_list() {
        let cards = ExtensionCard.all(in: Self.repositoryStore()).filter { $0.id.hasPrefix("github/") }
        #expect(cards.map(\.id) == ["github/Pull Requests", "github/Issues"])
        for card in cards {
            #expect(card.node == "open" && card.template == .list)
            #expect(card.at(.small).node == "count" && card.at(.small).template == .stats)
            #expect(card.at(.medium) == card && card.at(.large) == card)
        }
        let old = ["github/Open Issues", "github/Open PRs"]
        let stored = CardArrangement(
            screen: old.enumerated().map {
                .init(card: $0.element, size: .small, cell: CardLattice.Cell(column: $0.offset, row: 0))
            },
            insights: old,
            seen: old + cards.map(\.id) + CardOffer.builtIn.map(\.id)
        )
        let resolved = CardArrangement.resolve(stored: stored, extensionOffers: cards.map(\.offer), settled: ["github"])
        let new = ["github/Issues", "github/Pull Requests"]
        #expect(resolved.screen.map(\.card) == new)
        #expect(resolved.screen.map(\.size) == [.small, .small])
        #expect(resolved.screen.map(\.cell) == stored.screen.map(\.cell))
        #expect(resolved.insights == new)
    }

    /// The Kubernetes card lists only the pods that are not ready, so its
    /// name says so (issue 1599). A placed card of the old name stays in
    /// its cell, at its size.
    @Test
    func the_kubernetes_card_takes_the_place_of_pods() throws {
        let cards = ExtensionCard.all(in: Self.repositoryStore()).filter { $0.id.hasPrefix("kubernetes/") }
        #expect(cards.map(\.id) == ["kubernetes/Pods Not Ready"])
        let card = try #require(cards.first)
        #expect(card.nodeTarget.pill.title == "Pods Not Ready")
        let stored = CardArrangement(
            screen: [.init(card: "kubernetes/Pods", size: .large, cell: CardLattice.Cell(column: 1, row: 0))],
            insights: ["kubernetes/Pods"],
            seen: ["kubernetes/Pods"] + CardOffer.builtIn.map(\.id)
        )
        let resolved = CardArrangement.resolve(stored: stored, extensionOffers: [card.offer], settled: ["kubernetes"])
        #expect(resolved.screen.map(\.card) == [card.id])
        #expect(resolved.screen.map(\.size) == [.large])
        #expect(resolved.screen.map(\.cell) == stored.screen.map(\.cell))
        #expect(resolved.insights == [card.id])
    }

    /// The `when:` of claude-code passes for `claude` on the PATH and for
    /// `claude` in a place of its installer (which `.zshrc` can put on the
    /// PATH, out of reach of a check), and fails with neither.
    @Test
    func the_claude_code_when_finds_claude_where_it_is_installed() throws {
        let palette = try #require(Self.repositoryStore().palette(id: "claude-code/claude-code"))
        let command = try #require(palette.condition?.command)
        let root = TestRunFolder.url.appendingPathComponent("macterm-claude-when-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home")
        let bin = root.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        func placeClaude(in folder: URL) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("claude")
            try "#!/bin/sh\n".write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        func status() throws -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-o", "errexit", "-c", command]
            process.environment = ["HOME": home.path, "PATH": bin.path]
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }
        #expect(try status() != 0, "no claude")
        try placeClaude(in: bin)
        #expect(try status() == 0, "claude on the PATH")
        try FileManager.default.removeItem(at: bin.appendingPathComponent("claude"))
        try placeClaude(in: home.appendingPathComponent(".local/bin"))
        #expect(try status() == 0, "the native installer's place")
        try FileManager.default.removeItem(at: home.appendingPathComponent(".local"))
        try placeClaude(in: home.appendingPathComponent(".claude/local"))
        #expect(try status() == 0, "the local install's place")
    }

    @Test
    func a_failed_listing_names_a_missing_program() async throws {
        let fake = FakeRunner()
        fake.outputs = [
            "containers": CustomPaletteCommandResult(stdout: "", stderr: "docker: command not found", status: 127),
            CustomPaletteRequirements.probe: Self.ok("docker\n"),
        ]
        #expect(try await run(fake) == .needs(["docker"]))
    }

    @Test
    func a_failed_listing_gives_its_error() async throws {
        let fake = FakeRunner()
        fake.outputs = [
            "containers": CustomPaletteCommandResult(stdout: "", stderr: "daemon down", status: 1),
            CustomPaletteRequirements.probe: Self.ok(""),
        ]
        #expect(try await run(fake) == .failed("daemon down"))
    }

    @Test
    func a_run_that_times_out_is_a_failure() async throws {
        let fake = FakeRunner()
        fake.throwsTimeout = true
        #expect(try await run(fake) == .failed("The command did not finish within 30 seconds."))
    }

    // MARK: - One run at a time

    /// A size change restarts the loops of the screen, which cancels their
    /// tasks (issue 1365). The run goes on and gives its rows, and never the
    /// error of a stopped command.
    @Test
    func a_run_ends_with_its_rows_when_its_loop_is_cancelled() async throws {
        let store = try makeStore(manifest: Self.manifest, palettes: ["docker.yaml": Self.docker])
        let card = try #require(ExtensionCard.all(in: store).first)
        let project = Project(name: "api", path: "/tmp", sortOrder: 0)
        let fake = FakeRunner()
        fake.outputs = ["containers": Self.ok("api\n")]
        fake.hold()
        let runner: CustomPaletteCommandRunner = { [run = fake.runner] arguments, environment, directory in
            let result = try await run(arguments, environment, directory)
            try Task.checkCancellation()
            return result
        }
        let runs = ExtensionCardRuns(runner: runner, conditionRunner: runner)
        let loop = Task { await runs.refresh(card, in: project, store: store, isFirst: true) }
        while fake.commands.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        loop.cancel()
        fake.release()
        await loop.value
        guard case let .rows(rows, 0, nil) = runs.card(card, in: project).display else {
            Issue.record("no rows: \(runs.card(card, in: project).display)")
            return
        }
        #expect(rows.map(\.title) == ["api"])
    }

    @Test
    func a_refresh_during_a_run_is_skipped() async throws {
        let store = try makeStore(manifest: Self.manifest, palettes: ["docker.yaml": Self.docker])
        let card = try #require(ExtensionCard.all(in: store).first)
        let project = Project(name: "api", path: "/tmp", sortOrder: 0)
        let fake = FakeRunner()
        fake.outputs = ["containers": Self.ok("api\n")]
        fake.hold()
        let runs = ExtensionCardRuns(runner: fake.runner, conditionRunner: fake.runner)

        let first = Task { await runs.refresh(card, in: project, store: store, isFirst: true) }
        while fake.commands.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        await runs.refresh(card, in: project, store: store, isFirst: true)
        #expect(fake.commands == ["containers"])
        #expect(runs.card(card, in: project).display == .loading)

        fake.release()
        await first.value
        guard case let .rows(rows, 0, nil) = runs.card(card, in: project).display else {
            Issue.record("no rows")
            return
        }
        #expect(rows.map(\.title) == ["api"])

        // The run ended, so the next refresh runs.
        await runs.refresh(card, in: project, store: store, isFirst: true)
        #expect(fake.commands == ["containers", "containers"])
    }

    private struct Stats: View {
        let runs: ExtensionCardRuns
        let card: ExtensionCard
        let project: Project
        var body: some View {
            if case let .rows(rows, _, _) = runs.card(card, in: project).display {
                ExtensionCardStats(rows: rows, cardName: "Counts", size: .medium, pick: { _ in })
            }
        }
    }

    enum Run { case next, first, underWayAtTheReturn }

    /// The first run after a return shows a change that the user did not
    /// see, also when that run started before the return.
    @Test(
        .enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion),
        arguments: [(Run.next, true), (.first, false), (.underWayAtTheReturn, false)]
    )
    func a_count_rolls_only_when_its_card_showed_before_the_run(run: Run, rolls: Bool) async throws {
        let manifest = "name: Test\ndescription: Counts\nicon: number\ncards: [{ name: Counts, palette: counts, template: stats }]\n"
        let palette = """
        name: Counts
        description: Counts
        nodes:
          root: { list: counts, rows: ., title: .title, detail: .detail, action: { copy: .title } }
        """
        let store = try makeStore(manifest: manifest, palettes: ["counts.yaml": palette])
        let card = try #require(ExtensionCard.all(in: store).first)
        let project = Project(name: "api", path: "/tmp", sortOrder: 0)
        let fake = FakeRunner()
        fake.outputs = ["counts": Self.ok(#"[{"title":"Open","detail":"9"}]"#)]
        let runs = ExtensionCardRuns(runner: fake.runner, conditionRunner: fake.runner)
        await runs.refresh(card, in: project, store: store, isFirst: true)
        fake.outputs = ["counts": Self.ok(#"[{"title":"Open","detail":"10"}]"#)]
        var under: Task<Void, Never>?
        if run == .underWayAtTheReturn {
            fake.hold()
            under = Task { await runs.refresh(card, in: project, store: store, isFirst: false) }
            while fake.commands.count < 2 {
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        let between = try await RollingNumberTests.picturesBetween(Stats(runs: runs, card: card, project: project)) {
            Task {
                await runs.refresh(card, in: project, store: store, isFirst: run != .next)
                fake.release()
            }
        }
        await under?.value
        #expect(rolls ? between >= 3 : between <= 1)
    }

    @Test
    func a_run_sees_the_project_and_the_extension_folder() async throws {
        let store = try makeStore(manifest: Self.manifest, palettes: ["docker.yaml": Self.docker])
        let card = try #require(ExtensionCard.all(in: store).first)
        let project = Project(name: "api", path: "/tmp/api", sortOrder: 0)
        let seen = Seen()
        let runner: CustomPaletteCommandRunner = { _, environment, cwd in
            seen.set(environment, cwd)
            return Self.ok("")
        }
        let runs = ExtensionCardRuns(runner: runner, conditionRunner: runner)
        await runs.refresh(card, in: project, store: store, isFirst: true)
        let (environment, cwd) = seen.get()
        #expect(cwd == "/tmp/api")
        #expect(environment[CustomPaletteEnvironment.projectDirectoryKey] == "/tmp/api")
        #expect(environment[CustomPaletteEnvironment.projectNameKey] == "api")
        #expect(environment[MactermExtension.directoryVariable]?.hasSuffix("/extensions/t/") == true)
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var environment: [String: String] = [:]
        private var cwd: String?
        func set(_ environment: [String: String], _ cwd: String?) {
            lock.withLock {
                self.environment = environment
                self.cwd = cwd
            }
        }

        func get() -> ([String: String], String?) {
            lock.withLock { (environment, cwd) }
        }
    }

    // MARK: - When runs happen

    /// Runs the schedule for `ticks` ticks, with `active` saying for each
    /// tick whether the card may run, and returns the ticks that ran and
    /// those whose run was the first of a time when the card shows.
    private func schedule(every interval: Duration, ticks: Int, active: @escaping (Int) -> Bool) async -> (ran: [Int], first: [Int]) {
        var tick = 0
        var ran: [Int] = []
        var first: [Int] = []
        await ExtensionCardSchedule.run(
            every: interval,
            isActive: { active(tick) },
            sleep: { _ in
                tick += 1
                if tick >= ticks { throw CancellationError() }
            },
            refresh: { isFirst in
                ran.append(tick)
                if isFirst { first.append(tick) }
            }
        )
        return (ran, first)
    }

    @Test
    func the_schedule_runs_at_once_and_after_each_interval() async {
        let ran = await schedule(every: .seconds(3), ticks: 10) { _ in true }
        #expect(ran.ran == [0, 3, 6, 9])
        #expect(ran.first == [0])
    }

    @Test
    func the_schedule_runs_nothing_while_it_may_not_run() async {
        let ran = await schedule(every: .seconds(3), ticks: 10) { _ in false }
        #expect(ran.ran.isEmpty)
    }

    /// The window shows only from tick 2 (at launch), and Macterm is in the
    /// background for ticks 4 to 6.
    @Test
    func the_schedule_runs_when_it_may_run_again() async {
        let ran = await schedule(every: .seconds(60), ticks: 10) { tick in tick >= 2 && !(4 ... 6).contains(tick) }
        #expect(ran.ran == [2, 7])
        #expect(ran.first == [2, 7])
    }

    @Test
    func only_a_local_project_with_a_folder_has_cards() {
        #expect(ProjectCardGrid.hasExtensionCards(Project(name: "api", path: "/tmp/api", sortOrder: 0)))
        #expect(!ProjectCardGrid.hasExtensionCards(Project(name: "box", path: "devbox:~/api", sortOrder: 0)))
        #expect(!ProjectCardGrid.hasExtensionCards(Project(name: "notes", path: "", sortOrder: 0)))
    }
}
