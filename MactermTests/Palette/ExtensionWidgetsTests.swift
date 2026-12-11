import Foundation
@testable import Macterm
import Testing

/// The widgets of extensions (design 017): which widgets an installed
/// extension has, what a card shows after each run, one run, and when runs
/// happen. No extension of the repository has `widgets:` yet, so the tests
/// use a test extension of their own.
@MainActor
struct ExtensionWidgetsTests {
    // MARK: - Fixture

    /// A store over one test extension `t` with `manifest` and `palettes`.
    private func makeStore(manifest: String, palettes: [String: String]) throws -> CustomPaletteStore {
        let extensions = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-widget-tests-\(UUID().uuidString)/extensions", isDirectory: true)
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
    description: Widgets for the tests
    icon: shippingbox
    widgets:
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

    // MARK: - Which widgets

    @Test
    func an_extension_lists_its_widgets_in_manifest_order() throws {
        let store = try makeStore(manifest: Self.manifest, palettes: ["docker.yaml": Self.docker])
        let widgets = ExtensionWidget.all(in: store)
        #expect(widgets.map(\.name) == ["Containers", "Images"])
        #expect(widgets.map(\.node) == ["root", "images"])
        #expect(widgets.map(\.paletteID) == ["t/docker", "t/docker"])
        #expect(widgets.map(\.interval) == [.seconds(60), .seconds(300)])
        #expect(widgets.first?.extensionName == "Test")
    }

    @Test
    func an_extension_whose_widget_has_a_problem_has_no_widgets() throws {
        let manifest = Self.manifest + "\n  - { name: Gone, palette: missing }\n"
        let store = try makeStore(manifest: manifest, palettes: ["docker.yaml": Self.docker])
        #expect(ExtensionWidget.all(in: store).isEmpty)
    }

    // MARK: - What a card shows

    @Test
    func a_card_shows_a_spinner_until_its_first_run_ends() {
        #expect(ExtensionWidgetCard().display == .loading)
    }

    @Test
    func a_card_shows_at_most_eight_rows_and_counts_the_rest() {
        var card = ExtensionWidgetCard()
        let rows = (1 ... 10).map { Self.row("c\($0)") }
        card.apply(.rows(rows))
        #expect(card.display == .rows(Array(rows.prefix(8)), more: 2, problem: nil))
    }

    @Test
    func an_empty_result_or_a_failed_when_draws_no_card() {
        var empty = ExtensionWidgetCard()
        empty.apply(.rows([]))
        #expect(empty.display == .none)

        var unavailable = ExtensionWidgetCard()
        unavailable.apply(.rows([Self.row("api")]))
        unavailable.apply(.unavailable)
        #expect(unavailable.display == .none)
    }

    @Test
    func a_failure_keeps_the_old_rows_with_the_error() {
        var card = ExtensionWidgetCard()
        card.apply(.rows([Self.row("api")]))
        card.apply(.failed("daemon down"))
        #expect(card.display == .rows([Self.row("api")], more: 0, problem: "daemon down"))
        card.apply(.rows([Self.row("web")]))
        #expect(card.display == .rows([Self.row("web")], more: 0, problem: nil))
    }

    @Test
    func a_failure_with_no_rows_shows_the_error() {
        var card = ExtensionWidgetCard()
        card.apply(.failed("daemon down"))
        #expect(card.display == .problem("daemon down"))
    }

    /// The title's warning glyph shows for every failed run, with old rows
    /// or with none, so a first run that failed reads as a failure.
    @Test
    func every_failure_puts_its_error_on_the_title() {
        var card = ExtensionWidgetCard()
        card.apply(.failed("daemon down"))
        #expect(card.display.problem == "daemon down")
        card.apply(.rows([Self.row("api")]))
        #expect(card.display.problem == nil)
        card.apply(.needs(["docker"]))
        #expect(card.display.problem == "Needs docker")
        #expect(ExtensionWidgetCard().display.problem == nil)
    }

    @Test
    func a_missing_program_shows_needs() {
        var card = ExtensionWidgetCard()
        card.apply(.needs(["docker"]))
        #expect(card.display == .problem("Needs docker"))
    }

    // MARK: - One run

    private func run(_ fake: FakeRunner, palette text: String = Self.docker) async throws -> ExtensionWidgetCard.Outcome {
        let store = try makeStore(manifest: Self.manifest, palettes: ["docker.yaml": text])
        let widget = try #require(ExtensionWidget.all(in: store).first)
        let palette = try #require(store.palette(id: widget.paletteID))
        return await ExtensionWidgetRuns.run(
            widget, palette: palette, in: (environment: [:], directory: "/tmp"), runner: fake.runner, conditionRunner: fake.runner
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
        let widget = try #require(ExtensionWidget.all(in: store).first)
        let project = Project(name: "api", path: "/tmp", sortOrder: 0)
        let fake = FakeRunner()
        fake.outputs = ["containers": Self.ok("api\n")]
        fake.hold()
        let runs = ExtensionWidgetRuns(runner: fake.runner, conditionRunner: fake.runner)

        let first = Task { await runs.refresh(widget, in: project, store: store) }
        while fake.commands.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        await runs.refresh(widget, in: project, store: store)
        #expect(fake.commands == ["containers"])
        #expect(runs.card(widget, in: project).display == .loading)

        fake.release()
        await first.value
        guard case let .rows(rows, 0, nil) = runs.card(widget, in: project).display else {
            Issue.record("no rows")
            return
        }
        #expect(rows.map(\.title) == ["api"])

        // The run ended, so the next refresh runs.
        await runs.refresh(widget, in: project, store: store)
        #expect(fake.commands == ["containers", "containers"])
    }

    @Test
    func a_run_sees_the_project_and_the_extension_folder() async throws {
        let store = try makeStore(manifest: Self.manifest, palettes: ["docker.yaml": Self.docker])
        let widget = try #require(ExtensionWidget.all(in: store).first)
        let project = Project(name: "api", path: "/tmp/api", sortOrder: 0)
        let seen = Seen()
        let runner: CustomPaletteCommandRunner = { _, environment, cwd in
            seen.set(environment, cwd)
            return Self.ok("")
        }
        let runs = ExtensionWidgetRuns(runner: runner, conditionRunner: runner)
        await runs.refresh(widget, in: project, store: store)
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
    /// tick whether the widget may run, and returns the ticks that ran.
    private func schedule(every interval: Duration, ticks: Int, active: @escaping (Int) -> Bool) async -> [Int] {
        var tick = 0
        var ran: [Int] = []
        await ExtensionWidgetSchedule.run(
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
    func only_a_local_project_with_a_folder_has_widgets() {
        #expect(ExtensionWidgetCards.hasWidgets(Project(name: "api", path: "/tmp/api", sortOrder: 0)))
        #expect(!ExtensionWidgetCards.hasWidgets(Project(name: "box", path: "devbox:~/api", sortOrder: 0)))
        #expect(!ExtensionWidgetCards.hasWidgets(Project(name: "notes", path: "", sortOrder: 0)))
    }
}
