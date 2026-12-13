import Foundation
@testable import Macterm
import Testing

/// The panels of extensions (design 017): which panels an installed
/// extension has, what a card shows after each run, one run, and when runs
/// happen. No extension of the repository has `panels:` yet, so the tests
/// use a test extension of their own.
@MainActor
struct ExtensionPanelsTests {
    // MARK: - Fixture

    /// A store over one test extension `t` with `manifest` and `palettes`.
    private func makeStore(manifest: String, palettes: [String: String]) throws -> CustomPaletteStore {
        let extensions = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-panel-tests-\(UUID().uuidString)/extensions", isDirectory: true)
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
    description: Panels for the tests
    icon: shippingbox
    panels:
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

    // MARK: - Which panels

    @Test
    func an_extension_lists_its_panels_in_manifest_order() throws {
        let store = try makeStore(manifest: Self.manifest, palettes: ["docker.yaml": Self.docker])
        let panels = ExtensionPanel.all(in: store)
        #expect(panels.map(\.name) == ["Containers", "Images"])
        #expect(panels.map(\.node) == ["root", "images"])
        #expect(panels.map(\.paletteID) == ["t/docker", "t/docker"])
        #expect(panels.map(\.interval) == [.seconds(60), .seconds(300)])
        #expect(panels.first?.extensionName == "Test")
    }

    @Test
    func an_extension_whose_panel_has_a_problem_has_no_panels() throws {
        let manifest = Self.manifest + "\n  - { name: Gone, palette: missing }\n"
        let store = try makeStore(manifest: manifest, palettes: ["docker.yaml": Self.docker])
        #expect(ExtensionPanel.all(in: store).isEmpty)
        #expect(ExtensionPanel.read(store).settled.isEmpty, "its places in panels.yaml stay")
    }

    /// The arrangement names a panel by the extension and the name (design
    /// 018 §6), so a changed `every:` keeps its place. The runs key a card
    /// by every field, so a changed entry never shows the rows before it.
    @Test
    func a_panel_is_named_by_its_extension_and_its_name() throws {
        let store = try makeStore(manifest: Self.manifest, palettes: ["docker.yaml": Self.docker])
        let panels = ExtensionPanel.all(in: store)
        #expect(panels.map(\.id) == ["t/Containers", "t/Images"])
        #expect(ExtensionPanel.read(store).settled == ["t"])

        let changed = Self.manifest.replacingOccurrences(of: "every: 5m", with: "every: 2m")
        let other = try ExtensionPanel.all(in: makeStore(manifest: changed, palettes: ["docker.yaml": Self.docker]))
        #expect(other.map(\.id) == panels.map(\.id))
        #expect(other[1].runID != panels[1].runID)
        #expect(other[0].runID == panels[0].runID)
    }

    /// The title opens the root screen of the panel's palette, with the
    /// palette's pill (Ethan, inbox 0929). The rows and the stats open the
    /// panel's node, with the panel's pill. The palette's root is `start`,
    /// and the `Images` panel names `images`, so the two targets differ.
    @Test
    func the_title_opens_the_palette_root_and_the_rows_open_the_node() throws {
        let docker = Self.docker
            .replacingOccurrences(of: "nodes:\n", with: "root: start\nnodes:\n")
            .replacingOccurrences(of: "  root: {", with: "  start: {")
        let store = try makeStore(manifest: Self.manifest, palettes: ["docker.yaml": docker])
        let images = try #require(ExtensionPanel.all(in: store).first { $0.name == "Images" })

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
    /// (Ethan, inbox 0969): the root, the panel's node, then the row's
    /// screen with the row's exports. A panel on the root has no middle
    /// screen. The row is built as the panel builds it.
    @Test
    func a_row_click_opens_the_row_screen_under_its_parents() throws {
        let docker = Self.docker
            .replacingOccurrences(
                of: "images: { list: images, action: { copy: . } }",
                with: "images: { list: images, export: { IMAGE: . }, enter: image }\n"
                    + "  image: { items: [{ title: Remove, action: { copy: x } }] }"
            )
        let store = try makeStore(manifest: Self.manifest, palettes: ["docker.yaml": docker])
        let panels = ExtensionPanel.all(in: store)
        let images = try #require(panels.first { $0.name == "Images" })
        let containers = try #require(panels.first { $0.name == "Containers" })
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

    /// A row with only an action runs it, and ⌥ runs a row's `alt:` before
    /// any screen opens, as in the palette.
    @Test
    func a_row_click_runs_an_action_or_the_alt() throws {
        let store = try makeStore(manifest: Self.manifest, palettes: ["docker.yaml": Self.docker])
        let images = try #require(ExtensionPanel.all(in: store).first { $0.name == "Images" })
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
    func a_panel_has_its_place_and_size() throws {
        let manifest = Self.manifest + "\n  - { name: Pods, palette: docker, place: insights, size: large }\n"
        let panels = try ExtensionPanel.all(in: makeStore(manifest: manifest, palettes: ["docker.yaml": Self.docker]))
        #expect(panels.map(\.places) == [[.screen, .insights], [.screen, .insights], [.insights]])
        #expect(panels.map(\.size) == [.medium, .medium, .large])
    }

    @Test
    func an_extension_with_a_palette_that_does_not_read_is_not_settled() throws {
        let store = try makeStore(manifest: Self.manifest, palettes: ["docker.yaml": Self.docker, "broken.yaml": "name: ["])
        let read = ExtensionPanel.read(store)
        #expect(read.panels.map(\.name) == ["Containers", "Images"], "its panels still show")
        #expect(read.settled.isEmpty, "a file under an edit does not drop its places")
    }

    // MARK: - What a card shows

    @Test
    func a_card_shows_a_spinner_until_its_first_run_ends() {
        #expect(ExtensionPanelCard().display == .loading)
    }

    @Test
    func a_card_shows_at_most_eight_rows_and_counts_the_rest() {
        var card = ExtensionPanelCard()
        let rows = (1 ... 10).map { Self.row("c\($0)") }
        card.apply(.rows(rows))
        #expect(card.display == .rows(Array(rows.prefix(8)), more: 2, problem: nil))
    }

    @Test
    func an_empty_result_or_a_failed_when_draws_no_card() {
        var empty = ExtensionPanelCard()
        empty.apply(.rows([]))
        #expect(empty.display == .none)

        var unavailable = ExtensionPanelCard()
        unavailable.apply(.rows([Self.row("api")]))
        unavailable.apply(.unavailable)
        #expect(unavailable.display == .none)
    }

    @Test
    func a_failure_keeps_the_old_rows_with_the_error() {
        var card = ExtensionPanelCard()
        card.apply(.rows([Self.row("api")]))
        card.apply(.failed("daemon down"))
        #expect(card.display == .rows([Self.row("api")], more: 0, problem: "daemon down"))
        card.apply(.rows([Self.row("web")]))
        #expect(card.display == .rows([Self.row("web")], more: 0, problem: nil))
    }

    @Test
    func a_failure_with_no_rows_shows_the_error() {
        var card = ExtensionPanelCard()
        card.apply(.failed("daemon down"))
        #expect(card.display == .problem("daemon down"))
    }

    /// The title's warning glyph shows for every failed run, with old rows
    /// or with none, so a first run that failed reads as a failure.
    @Test
    func every_failure_puts_its_error_on_the_title() {
        var card = ExtensionPanelCard()
        card.apply(.failed("daemon down"))
        #expect(card.display.problem == "daemon down")
        card.apply(.rows([Self.row("api")]))
        #expect(card.display.problem == nil)
        card.apply(.needs(["docker"]))
        #expect(card.display.problem == "Needs docker")
        #expect(ExtensionPanelCard().display.problem == nil)
    }

    @Test
    func a_missing_program_shows_needs() {
        var card = ExtensionPanelCard()
        card.apply(.needs(["docker"]))
        #expect(card.display == .problem("Needs docker"))
    }

    // MARK: - One run

    private func run(_ fake: FakeRunner, palette text: String = Self.docker) async throws -> ExtensionPanelCard.Outcome {
        let store = try makeStore(manifest: Self.manifest, palettes: ["docker.yaml": text])
        let panel = try #require(ExtensionPanel.all(in: store).first)
        let palette = try #require(store.palette(id: panel.paletteID))
        return await ExtensionPanelRuns.run(
            panel, palette: palette, in: (environment: [:], directory: "/tmp"), runner: fake.runner, conditionRunner: fake.runner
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
        #expect(try await run(fake, palette: palette) == .unavailable)
        #expect(!fake.commands.contains("containers"))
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

    @Test
    func a_refresh_during_a_run_is_skipped() async throws {
        let store = try makeStore(manifest: Self.manifest, palettes: ["docker.yaml": Self.docker])
        let panel = try #require(ExtensionPanel.all(in: store).first)
        let project = Project(name: "api", path: "/tmp", sortOrder: 0)
        let fake = FakeRunner()
        fake.outputs = ["containers": Self.ok("api\n")]
        fake.hold()
        let runs = ExtensionPanelRuns(runner: fake.runner, conditionRunner: fake.runner)

        let first = Task { await runs.refresh(panel, in: project, store: store) }
        while fake.commands.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        await runs.refresh(panel, in: project, store: store)
        #expect(fake.commands == ["containers"])
        #expect(runs.card(panel, in: project).display == .loading)

        fake.release()
        await first.value
        guard case let .rows(rows, 0, nil) = runs.card(panel, in: project).display else {
            Issue.record("no rows")
            return
        }
        #expect(rows.map(\.title) == ["api"])

        // The run ended, so the next refresh runs.
        await runs.refresh(panel, in: project, store: store)
        #expect(fake.commands == ["containers", "containers"])
    }

    @Test
    func a_run_sees_the_project_and_the_extension_folder() async throws {
        let store = try makeStore(manifest: Self.manifest, palettes: ["docker.yaml": Self.docker])
        let panel = try #require(ExtensionPanel.all(in: store).first)
        let project = Project(name: "api", path: "/tmp/api", sortOrder: 0)
        let seen = Seen()
        let runner: CustomPaletteCommandRunner = { _, environment, cwd in
            seen.set(environment, cwd)
            return Self.ok("")
        }
        let runs = ExtensionPanelRuns(runner: runner, conditionRunner: runner)
        await runs.refresh(panel, in: project, store: store)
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
    /// tick whether the panel may run, and returns the ticks that ran.
    private func schedule(every interval: Duration, ticks: Int, active: @escaping (Int) -> Bool) async -> [Int] {
        var tick = 0
        var ran: [Int] = []
        await ExtensionPanelSchedule.run(
            every: interval,
            isActive: { active(tick) },
            sleep: { _ in
                tick += 1
                if tick >= ticks { throw CancellationError() }
            },
            refresh: { ran.append(tick) }
        )
        return ran
    }

    @Test
    func the_schedule_runs_at_once_and_after_each_interval() async {
        let ran = await schedule(every: .seconds(3), ticks: 10) { _ in true }
        #expect(ran == [0, 3, 6, 9])
    }

    @Test
    func the_schedule_runs_nothing_while_it_may_not_run() async {
        let ran = await schedule(every: .seconds(3), ticks: 10) { _ in false }
        #expect(ran.isEmpty)
    }

    /// The window shows only from tick 2 (at launch), and Macterm is in the
    /// background for ticks 4 to 6.
    @Test
    func the_schedule_runs_when_it_may_run_again() async {
        let ran = await schedule(every: .seconds(60), ticks: 10) { tick in tick >= 2 && !(4 ... 6).contains(tick) }
        #expect(ran == [2, 7])
    }

    @Test
    func only_a_local_project_with_a_folder_has_panels() {
        #expect(ProjectPanelGrid.hasExtensionPanels(Project(name: "api", path: "/tmp/api", sortOrder: 0)))
        #expect(!ProjectPanelGrid.hasExtensionPanels(Project(name: "box", path: "devbox:~/api", sortOrder: 0)))
        #expect(!ProjectPanelGrid.hasExtensionPanels(Project(name: "notes", path: "", sortOrder: 0)))
    }
}
