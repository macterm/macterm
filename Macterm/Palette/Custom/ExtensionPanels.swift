import Foundation

/// One `panels:` entry of an installed extension, resolved against its
/// palettes (design 017): the palette listing node that a card draws.
struct ExtensionPanel: Identifiable, Equatable {
    /// The extension's id and the panel's name (design 018 §6): the name of
    /// the panel in the arrangement (`PanelArrangement`). A change of the
    /// other fields keeps it.
    let id: String
    /// The id and every value of the entry. A changed entry has a new one,
    /// so a card never shows the rows of the entry before it
    /// (`ExtensionPanelRuns`).
    let runID: String
    let extensionName: String
    let icon: PaletteIcon
    let name: String
    /// The id of its palette in `CustomPaletteStore` (`MactermExtension.paletteID`).
    let paletteID: String
    let node: String
    let interval: Duration
    let places: Set<PanelPlace>
    let size: PanelSize
    let template: PanelTemplate

    var offer: PanelOffer { PanelOffer(id: id, places: places, size: size) }

    /// Where the panel's title goes: the root screen of its palette, with
    /// the palette's own pill (Ethan, inbox 0929, 2026-12-12). From there
    /// the whole palette is one search, also for rows that the panel does
    /// not show. nil when the store has no such palette.
    @MainActor
    func titleTarget(in store: CustomPaletteStore) -> CustomPaletteTarget? {
        store.rootTarget(id: paletteID)
    }

    /// Where the panel's rows and stats go: the panel's node, with the
    /// panel's name and icon in the pill. A row there does what it does in
    /// the panel (design 017 §5).
    var nodeTarget: CustomPaletteTarget {
        CustomPaletteTarget(paletteID: paletteID, node: node, exports: [:], pill: PalettePill(title: name, icon: icon))
    }

    /// The palette screens that a click on a row opens, root first (Ethan,
    /// inbox 0969). The screens are the palette's root, the panel's node
    /// when it is not the root, and `screen`, the row's own screen. Back
    /// goes up through them. With no palette in the store, the path is
    /// `screen` only.
    @MainActor
    func rowPath(to screen: PaletteScopeID, in store: CustomPaletteStore) -> [PaletteScopeID] {
        guard let root = titleTarget(in: store) else { return [screen] }
        var path: [PaletteScopeID] = [.custom(root)]
        if node != root.node { path.append(.custom(nodeTarget)) }
        return path + [screen]
    }

    /// What a click on a row does, in the palette's order (design 017 §5):
    /// with ⌥, the row's `alt:`; a row that enters a node opens the palette
    /// on `rowPath`; else the row's action runs.
    enum RowClick {
        case alt(PaletteAltAction)
        case open([PaletteScopeID])
        case action
    }

    @MainActor
    func click(on item: PaletteItem, option: Bool, in store: CustomPaletteStore) -> RowClick {
        if option, let alt = item.alt { return .alt(alt) }
        if let screen = item.opensScope { return .open(rowPath(to: screen, in: store)) }
        return .action
    }

    /// What the card of this panel shows for `display`. A stats panel whose
    /// rows have no number shows what an empty result shows, and the error
    /// of its last run when it has one. A panel never hides (Ethan, UI
    /// review 0927).
    func shown(_ display: ExtensionPanelCard.Display) -> ExtensionPanelCard.Display {
        guard template == .stats, case let .rows(rows, _, problem) = display, !rows.contains(where: { $0.detail != nil })
        else { return display }
        return problem.map { .problem($0) } ?? .empty
    }

    /// The panels of the installed extensions, by the name of the
    /// extension, then in the order of its `panels:`. An extension whose
    /// manifest does not read, or whose panels have a problem
    /// (`ExtensionManifest.panelProblem`), has none.
    @MainActor
    static func all(in store: CustomPaletteStore) -> [ExtensionPanel] {
        read(store).panels
    }

    /// The panels, and the ids of the extensions whose panels read: the
    /// `settled` of `PanelArrangement.resolve`. An extension whose panels
    /// do not read is not settled, so a typo does not drop its places.
    @MainActor
    static func read(_ store: CustomPaletteStore) -> (panels: [ExtensionPanel], settled: Set<String>) {
        var settled = Set<String>()
        let panels = store.extensions
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .flatMap { installed -> [ExtensionPanel] in
                // `macterm/<name>` are Macterm's own panels (`PanelOffer`).
                guard installed.id != PanelOffer.macterm, let manifest = try? installed.manifest.get() else { return [] }
                var palettes: [String: CustomPalette] = [:]
                let prefix = "\(installed.id)/"
                for id in installed.paletteIDs where id.hasPrefix(prefix) {
                    if let palette = store.palette(id: id) {
                        palettes[String(id.dropFirst(prefix.count))] = palette
                    }
                }
                guard manifest.panelProblem(palettes: palettes) == nil else { return [] }
                // A palette that does not read is not in `palettes`, and its
                // file may be under an edit: the extension is not settled.
                if installed.paletteIDs.count == palettes.count { settled.insert(installed.id) }
                return manifest.panels.enumerated().compactMap { index, panel in
                    guard let palette = palettes[panel.palette] else { return nil }
                    return ExtensionPanel(
                        id: "\(installed.id)/\(panel.name)",
                        runID: [
                            installed.id, "\(index)", panel.palette, panel.node ?? "", panel.name, "\(panel.interval)",
                            panel.panelTemplate.rawValue,
                        ].joined(separator: "/"),
                        extensionName: installed.name,
                        icon: installed.icon,
                        name: panel.name,
                        paletteID: "\(installed.id)/\(panel.palette)",
                        node: panel.node ?? palette.root,
                        interval: .seconds(panel.interval),
                        places: panel.places,
                        size: panel.panelSize,
                        template: panel.panelTemplate
                    )
                }
            }
        return (panels, settled)
    }
}

/// What a panel's card shows, from the runs so far (design 017 §3). Derived
/// from the last rows and the last run's result, never stored as a display.
struct ExtensionPanelCard: Equatable {
    /// The rows of the last run that gave rows; nil before the first.
    private(set) var rows: [CustomPaletteRow]?
    /// Why the last run gave no rows: the error, or the missing programs.
    private(set) var problem: String?
    /// The reason of the palette's `when:`, when it failed at the last run.
    private(set) var unavailable: String?

    /// A card shows at most this many rows: the rows of one line that a
    /// large panel holds (`ProjectPanelGridTests`). A panel has no "N More"
    /// row (Ethan, 2026-12-12); the palette has the rest.
    static let rowLimit = 8

    enum Outcome: Equatable {
        case rows([CustomPaletteRow])
        /// The palette's `when:` failed, with its reason.
        case unavailable(String)
        case failed(String)
        /// Programs of `requires:` that are not on the PATH.
        case needs([String])
    }

    enum Display: Equatable {
        /// The first run is under way: the title, and a spinner in the body.
        case loading
        /// The rows, the count of rows past `rowLimit`, and the problem of
        /// the last run, if it failed after an earlier run gave the rows.
        case rows([CustomPaletteRow], more: Int, problem: String?)
        /// No rows to keep: the problem in one line. Also the reason of a
        /// failed `when:`. A panel is always drawn (Ethan, UI review 0927):
        /// it never hides when it cannot run.
        case problem(String)
        /// The run gave no rows: one quiet line (`emptyText`).
        case empty
    }

    static let emptyText = String(
        localized: "Nothing to show",
        comment: "The one line of an extension panel whose command listed no rows"
    )

    mutating func apply(_ outcome: Outcome) {
        switch outcome {
        case let .rows(rows):
            self.rows = rows
            problem = nil
            unavailable = nil
        case let .unavailable(reason):
            // The rows are of a time when the panel applied: a later
            // failure must not show them again.
            rows = nil
            problem = nil
            unavailable = reason
        case let .failed(message):
            problem = message
            unavailable = nil
        case let .needs(missing):
            problem = String(
                localized: "Needs \(missing.joined(separator: ", "))",
                comment: "A panel card whose programs are not installed. The value is a list of program names."
            )
            unavailable = nil
        }
    }

    var display: Display {
        // A panel that does not apply now shows why.
        if let unavailable { return .problem(unavailable) }
        if let rows, !rows.isEmpty {
            return .rows(Array(rows.prefix(Self.rowLimit)), more: max(0, rows.count - Self.rowLimit), problem: problem)
        }
        if let problem { return .problem(problem) }
        return rows == nil ? .loading : .empty
    }
}

extension ExtensionPanelCard.Display {
    /// The error of the last run, with old rows or with none.
    var problem: String? {
        switch self {
        case let .rows(_, _, problem): problem
        case let .problem(problem): problem
        case .empty,
             .loading: nil
        }
    }
}

/// The runs of the panels: one card state for each panel and project, and
/// at most one run at a time for each. Nothing here decides when to run:
/// the project screen calls `refresh` (`ExtensionPanelSchedule`).
@MainActor @Observable
final class ExtensionPanelRuns {
    struct Key: Hashable {
        let projectID: UUID
        let panelID: String
    }

    private(set) var cards: [Key: ExtensionPanelCard] = [:]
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

    func card(_ panel: ExtensionPanel, in project: Project) -> ExtensionPanelCard {
        cards[Key(projectID: project.id, panelID: panel.runID)] ?? ExtensionPanelCard()
    }

    /// Runs `panel` once in `project`, unless a run of it is under way
    /// there: a tick that comes during a run is skipped, never queued.
    func refresh(_ panel: ExtensionPanel, in project: Project, store: CustomPaletteStore) async {
        let key = Key(projectID: project.id, panelID: panel.runID)
        guard !running.contains(key), let palette = store.palette(id: panel.paletteID) else { return }
        running.insert(key)
        defer { running.remove(key) }
        var exports: [String: String] = [:]
        if let folder = store.entry(id: panel.paletteID)?.extensionDirectory {
            exports[MactermExtension.directoryVariable] = folder.path(percentEncoded: false)
        }
        let outcome = await Self.run(
            panel,
            palette: palette,
            in: (
                environment: CustomPaletteEnvironment.make(projectName: project.name, projectDirectory: project.path, exports: exports),
                directory: project.path
            ),
            runner: runner,
            conditionRunner: conditionRunner
        )
        cards[key, default: ExtensionPanelCard()].apply(outcome)
    }

    /// One run of a panel: the palette's `when:`, then the node's listing
    /// as the palette lists it (`CustomPaletteScope.list`).
    nonisolated static func run(
        _ panel: ExtensionPanel,
        palette: CustomPalette,
        in place: (environment: [String: String], directory: String),
        runner: @escaping CustomPaletteCommandRunner,
        conditionRunner: @escaping CustomPaletteCommandRunner
    ) async -> ExtensionPanelCard.Outcome {
        // `panelProblem` refused a panel whose node has no list. A file
        // that changed since shows the error of the validator (English).
        guard let listing = palette.nodes[panel.node]?.listing else { return .failed("node \"\(panel.node)\" has no list:") }
        if let condition = palette.condition {
            let verdicts = await CustomPaletteConditions.evaluate(
                [condition.command], environment: place.environment, currentDirectory: place.directory, runner: conditionRunner
            )
            guard verdicts[condition.command] == true else { return .unavailable(condition.reason) }
        }
        switch await CustomPaletteScope.list(listing, requires: palette.requires, title: panel.name, in: place, runner: runner) {
        case let .success(rows): return .rows(rows)
        case let .failure(.missing(programs)): return .needs(programs)
        case let .failure(.listing(failure)): return .failed(failure.detail ?? failure.title)
        }
    }
}

/// When a panel runs (design 017 §3): while it may run (`isActive`:
/// Macterm is the active app and the window is on screen), at once, then
/// after each `interval`. It runs again at once when it may run again after
/// a time when it could not: Macterm became active, the window came back.
/// The loop checks each `tick`, so that one loop owns all three triggers.
/// It lives as long as the project screen's task.
enum ExtensionPanelSchedule {
    static let tick: Duration = .seconds(1)

    @MainActor
    static func run(
        every interval: Duration,
        isActive: @MainActor () -> Bool,
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        refresh: @MainActor () async -> Void
    ) async {
        // The time since the last run ended; nil before the first run and
        // while the panel may not run.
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

    /// A loop for each of `panels`, each on its own `every:`, until the
    /// caller's task is cancelled. Unstructured tasks, because the compiler
    /// does not check a `@MainActor` task group of this shape.
    @MainActor
    static func run(
        _ panels: [ExtensionPanel],
        isActive: @escaping @MainActor () -> Bool,
        refresh: @escaping @MainActor (ExtensionPanel) async -> Void
    ) async {
        let loops = panels.map { panel in
            Task { @MainActor in
                await run(every: panel.interval, isActive: isActive) { await refresh(panel) }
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
