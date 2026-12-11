import Foundation

/// One `widgets:` entry of an installed extension, resolved against its
/// palettes (design 017): the palette listing node that a card draws.
struct ExtensionWidget: Identifiable, Equatable {
    /// The extension, the index in `widgets:` and every value of the entry.
    let id: String
    let extensionName: String
    let icon: PaletteIcon
    let name: String
    /// The id of its palette in `CustomPaletteStore` (`MactermExtension.paletteID`).
    let paletteID: String
    let node: String
    let interval: Duration

    /// The widgets of the installed extensions, by the name of the
    /// extension, then in the order of its `widgets:`. An extension whose
    /// manifest does not read, or whose widgets have a problem
    /// (`ExtensionManifest.widgetProblem`), has none.
    @MainActor
    static func all(in store: CustomPaletteStore) -> [ExtensionWidget] {
        store.extensions
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .flatMap { installed -> [ExtensionWidget] in
                guard let manifest = try? installed.manifest.get(), !manifest.widgets.isEmpty else { return [] }
                var palettes: [String: CustomPalette] = [:]
                let prefix = "\(installed.id)/"
                for id in installed.paletteIDs where id.hasPrefix(prefix) {
                    if let palette = store.palette(id: id) {
                        palettes[String(id.dropFirst(prefix.count))] = palette
                    }
                }
                guard manifest.widgetProblem(palettes: palettes) == nil else { return [] }
                return manifest.widgets.enumerated().compactMap { index, widget in
                    guard let palette = palettes[widget.palette] else { return nil }
                    // A changed entry is a new widget, so a card never shows
                    // the rows of the entry that was at its place before.
                    return ExtensionWidget(
                        id: "\(installed.id)/\(index)/\(widget.palette)/\(widget.node ?? "")/\(widget.name)/\(widget.interval)",
                        extensionName: installed.name,
                        icon: installed.icon,
                        name: widget.name,
                        paletteID: "\(installed.id)/\(widget.palette)",
                        node: widget.node ?? palette.root,
                        interval: .seconds(widget.interval)
                    )
                }
            }
    }
}

/// What a widget's card shows, from the runs so far (design 017 §3). Derived
/// from the last rows and the last run's result, never stored as a display.
struct ExtensionWidgetCard: Equatable {
    /// The rows of the last run that gave rows; nil before the first.
    private(set) var rows: [CustomPaletteRow]?
    /// Why the last run gave no rows: the error, or the missing programs.
    private(set) var problem: String?
    /// The palette's `when:` failed at the last run.
    private(set) var unavailable = false

    /// A card shows at most this many rows; more is the "N More" row.
    static let rowLimit = 8

    enum Outcome: Equatable {
        case rows([CustomPaletteRow])
        /// The palette's `when:` failed.
        case unavailable
        case failed(String)
        /// Programs of `requires:` that are not on the PATH.
        case needs([String])
    }

    enum Display: Equatable {
        /// The first run is under way: the title and a spinner.
        case loading
        /// The rows, the count of rows past `rowLimit`, and the problem of
        /// the last run, if it failed after an earlier run gave the rows.
        case rows([CustomPaletteRow], more: Int, problem: String?)
        /// No rows to keep: the problem in one line.
        case problem(String)
        /// No card: an empty result, or the `when:` failed.
        case none
    }

    mutating func apply(_ outcome: Outcome) {
        switch outcome {
        case let .rows(rows):
            self.rows = rows
            problem = nil
            unavailable = false
        case .unavailable:
            problem = nil
            unavailable = true
        case let .failed(message):
            problem = message
            unavailable = false
        case let .needs(missing):
            problem = String(
                localized: "Needs \(missing.joined(separator: ", "))",
                comment: "A widget card whose programs are not installed. The value is a list of program names."
            )
            unavailable = false
        }
    }

    var display: Display {
        if unavailable { return .none }
        if let rows, !rows.isEmpty {
            return .rows(Array(rows.prefix(Self.rowLimit)), more: max(0, rows.count - Self.rowLimit), problem: problem)
        }
        if let problem { return .problem(problem) }
        return rows == nil ? .loading : .none
    }
}

extension ExtensionWidgetCard.Display {
    /// The error of the last run, with old rows or with none.
    var problem: String? {
        switch self {
        case let .rows(_, _, problem): problem
        case let .problem(problem): problem
        case .loading,
             .none: nil
        }
    }
}

/// The runs of the widgets: one card state for each widget and project, and
/// at most one run at a time for each. Nothing here decides when to run:
/// the project screen calls `refresh` (`ExtensionWidgetSchedule`).
@MainActor @Observable
final class ExtensionWidgetRuns {
    struct Key: Hashable {
        let projectID: UUID
        let widgetID: String
    }

    private(set) var cards: [Key: ExtensionWidgetCard] = [:]
    @ObservationIgnored private var running: Set<Key> = []
    @ObservationIgnored private let runner: CustomPaletteCommandRunner
    @ObservationIgnored private let conditionRunner: CustomPaletteCommandRunner

    init(
        runner: @escaping CustomPaletteCommandRunner = CustomPaletteRunner.run,
        conditionRunner: @escaping CustomPaletteCommandRunner = CustomPaletteRunner.checkCondition
    ) {
        self.runner = runner
        self.conditionRunner = conditionRunner
    }

    func card(_ widget: ExtensionWidget, in project: Project) -> ExtensionWidgetCard {
        cards[Key(projectID: project.id, widgetID: widget.id)] ?? ExtensionWidgetCard()
    }

    /// Runs `widget` once in `project`, unless a run of it is under way
    /// there: a tick that comes during a run is skipped, never queued.
    func refresh(_ widget: ExtensionWidget, in project: Project, store: CustomPaletteStore) async {
        let key = Key(projectID: project.id, widgetID: widget.id)
        guard !running.contains(key), let palette = store.palette(id: widget.paletteID) else { return }
        running.insert(key)
        defer { running.remove(key) }
        var exports: [String: String] = [:]
        if let folder = store.entry(id: widget.paletteID)?.extensionDirectory {
            exports[MactermExtension.directoryVariable] = folder.path(percentEncoded: false)
        }
        let outcome = await Self.run(
            widget,
            palette: palette,
            in: (
                environment: CustomPaletteEnvironment.make(projectName: project.name, projectDirectory: project.path, exports: exports),
                directory: project.path
            ),
            runner: runner,
            conditionRunner: conditionRunner
        )
        cards[key, default: ExtensionWidgetCard()].apply(outcome)
    }

    /// One run of a widget: the palette's `when:`, then the node's listing
    /// as the palette lists it (`CustomPaletteScope.list`).
    nonisolated static func run(
        _ widget: ExtensionWidget,
        palette: CustomPalette,
        in place: (environment: [String: String], directory: String),
        runner: @escaping CustomPaletteCommandRunner,
        conditionRunner: @escaping CustomPaletteCommandRunner
    ) async -> ExtensionWidgetCard.Outcome {
        // `widgetProblem` refused a widget whose node has no list. A file
        // that changed since shows no card.
        guard let listing = palette.nodes[widget.node]?.listing else { return .rows([]) }
        if let condition = palette.condition {
            let verdicts = await CustomPaletteConditions.evaluate(
                [condition.command], environment: place.environment, currentDirectory: place.directory, runner: conditionRunner
            )
            guard verdicts[condition.command] == true else { return .unavailable }
        }
        switch await CustomPaletteScope.list(listing, requires: palette.requires, title: widget.name, in: place, runner: runner) {
        case let .success(rows): return .rows(rows)
        case let .failure(.missing(programs)): return .needs(programs)
        case let .failure(.listing(failure)): return .failed(failure.detail ?? failure.title)
        }
    }
}

/// When a widget runs (design 017 §3): while it may run (`isActive`:
/// Macterm is the active app and the window is on screen), at once, then
/// after each `interval`. It runs again at once when it may run again after
/// a time when it could not: Macterm became active, the window came back.
/// The loop checks each `tick`, so that one loop owns all three triggers.
/// It lives as long as the project screen's task.
enum ExtensionWidgetSchedule {
    static let tick: Duration = .seconds(1)

    @MainActor
    static func run(
        every interval: Duration,
        isActive: @MainActor () -> Bool,
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        refresh: @MainActor () async -> Void
    ) async {
        // The time since the last run ended; nil before the first run and
        // while the widget may not run.
        var sinceRun: Duration?
        while !Task.isCancelled {
            if isActive() {
                if sinceRun.map({ $0 >= interval }) ?? true {
                    await refresh()
                    sinceRun = .zero
                }
            } else {
                sinceRun = nil
            }
            do { try await sleep(tick) } catch { return }
            sinceRun = sinceRun.map { $0 + tick }
        }
    }

    /// A loop for each of `widgets`, each on its own `every:`, until the
    /// caller's task is cancelled. Unstructured tasks, because the compiler
    /// does not check a `@MainActor` task group of this shape.
    @MainActor
    static func run(
        _ widgets: [ExtensionWidget],
        isActive: @escaping @MainActor () -> Bool,
        refresh: @escaping @MainActor (ExtensionWidget) async -> Void
    ) async {
        let loops = widgets.map { widget in
            Task { @MainActor in
                await run(every: widget.interval, isActive: isActive) { await refresh(widget) }
            }
        }
        await withTaskCancellationHandler {
            for loop in loops {
                await loop.value
            }
        } onCancel: {
            loops.forEach { $0.cancel() }
        }
    }
}
