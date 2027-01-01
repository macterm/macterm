import Foundation
import SwiftUI

/// One `cards:` entry of an installed extension, resolved against its
/// palettes (design 017): the palette listing node that a card draws.
struct ExtensionCard: Identifiable, Equatable {
    /// The extension's id and the card's name (design 018 §6): the name of
    /// the card in the arrangement (`CardArrangement`). A change of the
    /// other fields keeps it.
    let id: String
    /// The id and every value of the entry. A changed entry has a new one,
    /// so a card never shows the rows of the entry before it
    /// (`ExtensionCardRuns`).
    private(set) var runID: String
    let extensionName: String
    let icon: PaletteIcon
    let name: String
    /// The id of its palette in `CustomPaletteStore` (`MactermExtension.paletteID`).
    let paletteID: String
    private(set) var node: String
    let interval: Duration
    let places: Set<CardPlace>
    let size: CardSize
    /// The sizes that the user can pick (`sizes:`).
    var sizes: [CardSize] = CardSize.extensionSizes
    private(set) var template: CardTemplate
    /// What it draws at each size that its `at:` names. `node` and
    /// `template` are for the other sizes, and for Project Insights, where
    /// a card has no size.
    var views: [CardSize: SizeView] = [:]
    /// The older cards that it takes the place of (`replaces:`).
    var replaces: [CardReplacement] = []

    struct SizeView: Equatable {
        let node: String
        let template: CardTemplate
    }

    var offer: CardOffer { CardOffer(id: id, places: places, size: size, sizes: sizes, replaces: replaces) }

    /// The card as it is at `size`: with the node and the template of its
    /// `at:`. Everything that draws or runs a card on the project screen or
    /// in the gallery takes this one, so only the node that shows runs. The
    /// two nodes have their own `runID`, so a card never shows the rows of
    /// the other one. Its id, and so its place, is the same.
    func at(_ size: CardSize) -> ExtensionCard {
        guard let view = views[size] else { return self }
        var card = self
        card.node = view.node
        card.template = view.template
        card.runID = "\(runID)/at/\(view.node)/\(view.template.rawValue)"
        return card
    }

    /// Where the card's title goes: the root screen of its palette, with
    /// the palette's own pill (Ethan, inbox 0929, 2026-12-12). From there
    /// the whole palette is one search, also for rows that the card does
    /// not show. nil when the store has no such palette.
    @MainActor
    func titleTarget(in store: CustomPaletteStore) -> CustomPaletteTarget? {
        store.rootTarget(id: paletteID)
    }

    /// The card's node, with the card's name and icon in the pill: the
    /// screen of a list card's rows, where a row does what it does in the
    /// card (design 017 §5).
    var nodeTarget: CustomPaletteTarget {
        CustomPaletteTarget(paletteID: paletteID, node: node, exports: [:], pill: PalettePill(title: name, icon: icon))
    }

    /// The palette screens that a click on a row opens, root first (Ethan,
    /// inbox 0969). The screens are the palette's root, the card's node
    /// when it is not the root, and `screen`, the row's own screen. Back
    /// goes up through them. A stats card's node is not in the path: its
    /// screen only repeats the numbers of the card (Ethan, UI review
    /// 1073).
    ///
    /// A list that the root already shows is not in the path either
    /// (issue 1578). This is a list whose rows enter the node that the
    /// root's rows enter (`CustomPalette.Node.listsSameThings`). So a row
    /// of the GitHub card opens as GitHub Pull Requests > #45, and its
    /// count opens the root. A screen with exports shows the row's own
    /// part of the list (a folder, a deployment), so it always stays. A
    /// root that is a menu keeps every screen. With no palette in the
    /// store, the path is `screen` only.
    @MainActor
    func rowPath(to screen: PaletteScopeID, in store: CustomPaletteStore) -> [PaletteScopeID] {
        guard let root = titleTarget(in: store) else { return [screen] }
        var screens: [PaletteScopeID] = []
        if node != root.node, template != .stats { screens.append(.custom(nodeTarget)) }
        screens.append(screen)
        let palette = store.palette(id: paletteID)
        return [.custom(root)] + screens.filter { !Self.repeats(root, $0, in: palette) }
    }

    /// Whether `screen` is a screen of the palette, under the root, that
    /// shows the root's list again: it has no exports, and it lists the
    /// same things as the root.
    private static func repeats(_ root: CustomPaletteTarget, _ screen: PaletteScopeID, in palette: CustomPalette?) -> Bool {
        guard case let .custom(target) = screen, target.paletteID == root.paletteID, target.node != root.node,
              target.exports.isEmpty, let rootNode = palette?.nodes[root.node], let node = palette?.nodes[target.node]
        else { return false }
        return node.listsSameThings(as: rootNode)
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

    /// What this card shows for `display`. A stats card whose
    /// rows have no number shows what an empty result shows, and the error
    /// of its last run when it has one. A card never hides (Ethan, UI
    /// review 0927).
    func shown(_ display: ExtensionCardState.Display) -> ExtensionCardState.Display {
        guard template == .stats, case let .rows(rows, _, problem) = display, !rows.contains(where: { $0.detail != nil })
        else { return display }
        return problem.map { .problem($0) } ?? .empty
    }

    /// The cards of the installed extensions, by the name of the
    /// extension, then in the order of its `cards:`. An extension whose
    /// manifest does not read, or whose cards have a problem
    /// (`ExtensionManifest.cardProblem`), has none.
    @MainActor
    static func all(in store: CustomPaletteStore) -> [ExtensionCard] {
        read(store).cards
    }

    /// The cards, and the ids of the extensions whose cards read: the
    /// `settled` of `CardArrangement.resolve`. An extension whose cards
    /// do not read is not settled, so a typo does not drop its places.
    @MainActor
    static func read(_ store: CustomPaletteStore) -> (cards: [ExtensionCard], settled: Set<String>) {
        var settled = Set<String>()
        let cards = store.extensions
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .flatMap { installed -> [ExtensionCard] in
                // `macterm/<name>` are Macterm's own cards (`CardOffer`).
                guard installed.id != CardOffer.macterm, let manifest = try? installed.manifest.get() else { return [] }
                var palettes: [String: CustomPalette] = [:]
                let prefix = "\(installed.id)/"
                for id in installed.paletteIDs where id.hasPrefix(prefix) {
                    if let palette = store.palette(id: id) {
                        palettes[String(id.dropFirst(prefix.count))] = palette
                    }
                }
                guard manifest.cardProblem(palettes: palettes) == nil else { return [] }
                // A palette that does not read is not in `palettes`, and its
                // file may be under an edit: the extension is not settled.
                if installed.paletteIDs.count == palettes.count { settled.insert(installed.id) }
                return manifest.cards.enumerated().compactMap { index, card in
                    guard let palette = palettes[card.palette] else { return nil }
                    return ExtensionCard(
                        id: "\(installed.id)/\(card.name)",
                        runID: [
                            installed.id, "\(index)", card.palette, card.node ?? "", card.name, "\(card.interval)",
                            card.cardTemplate.rawValue,
                        ].joined(separator: "/"),
                        extensionName: installed.name,
                        icon: installed.icon,
                        name: card.name,
                        paletteID: "\(installed.id)/\(card.palette)",
                        node: card.node ?? palette.root,
                        interval: .seconds(card.interval),
                        places: card.places,
                        size: card.cardSize,
                        sizes: card.cardSizes,
                        template: card.cardTemplate,
                        views: Dictionary(uniqueKeysWithValues: CardSize.extensionSizes.compactMap { size in
                            guard card.at?[size.rawValue] != nil else { return nil }
                            let shown = card.shown(at: size.rawValue)
                            return (size, SizeView(node: shown.node ?? palette.root, template: shown.cardTemplate))
                        }),
                        replaces: (card.replaces ?? []).map {
                            CardReplacement(card: $0.card, size: $0.size.flatMap(CardSize.init(rawValue:)))
                        }
                    )
                }
            }
        return (cards, settled)
    }
}

/// What a card shows, from the runs so far (design 017 §3). Derived
/// from the last rows and the last run's result, never stored as a display.
struct ExtensionCardState: Equatable {
    /// The rows of the last run that gave rows; nil before the first.
    private(set) var rows: [CustomPaletteRow]?
    /// Why the last run gave no rows: the error, or the missing programs.
    private(set) var problem: String?
    /// The reason of the palette's `when:`, when it failed at the last run.
    private(set) var unavailable: String?

    /// A card gets at most this many rows. The space of the card decides
    /// how many of them show (`ExtensionCardRows`), so this limit is only
    /// a bound on the work of the fit: it is more than the rows of one
    /// line that a large card holds at the smallest text size
    /// (`ProjectCardGridTests`, UI review 1110). A card has no "N More"
    /// row (Ethan, 2026-12-12); the palette has the rest.
    static let rowLimit = 16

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
        /// No rows to keep: the problem in the body. Also the reason of a
        /// failed `when:`. A card is always drawn (Ethan, UI review 0927):
        /// it never hides when it cannot run.
        case problem(String)
        /// The run gave no rows: one quiet line (`emptyText`).
        case empty
    }

    static let emptyText = String(
        localized: "Nothing to show",
        comment: "The one line of an extension card whose command listed no rows"
    )

    mutating func apply(_ outcome: Outcome) {
        switch outcome {
        case let .rows(rows):
            self.rows = rows
            problem = nil
            unavailable = nil
        case let .unavailable(reason):
            // The rows are of a time when the card applied: a later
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
                comment: "A card whose programs are not installed. The value is a list of program names."
            )
            unavailable = nil
        }
    }

    var display: Display {
        // A card that does not apply now shows why.
        if let unavailable { return .problem(unavailable) }
        if let rows, !rows.isEmpty {
            return .rows(Array(rows.prefix(Self.rowLimit)), more: max(0, rows.count - Self.rowLimit), problem: problem)
        }
        if let problem { return .problem(problem) }
        return rows == nil ? .loading : .empty
    }
}

extension ExtensionCardState.Display {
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

/// The runs of the cards: one card state for each card and project, and
/// at most one run at a time for each. Nothing here decides when to run:
/// the project screen calls `refresh` (`ExtensionCardSchedule`).
@MainActor @Observable
final class ExtensionCardRuns {
    struct Key: Hashable {
        let projectID: UUID
        let cardID: String
    }

    private(set) var cards: [Key: ExtensionCardState] = [:]
    @ObservationIgnored private var running: Set<Key> = []
    /// The runs whose rows show with animations off.
    @ObservationIgnored private var still: Set<Key> = []
    @ObservationIgnored private let runner: CustomPaletteCommandRunner
    @ObservationIgnored private let conditionRunner: CustomPaletteCommandRunner

    init(
        runner: @escaping CustomPaletteCommandRunner = CustomPaletteRunner.run,
        conditionRunner: @escaping CustomPaletteCommandRunner = CustomPaletteRunner.checkCondition
    ) {
        self.runner = runner
        self.conditionRunner = conditionRunner
    }

    func card(_ card: ExtensionCard, in project: Project) -> ExtensionCardState {
        cards[Key(projectID: project.id, cardID: card.runID)] ?? ExtensionCardState()
    }

    /// Runs `card` once in `project`, unless a run of it is under way
    /// there: a tick that comes during a run is skipped, never queued.
    ///
    /// The end of the caller's task does not stop a run that started. A
    /// size change of one card starts the loops of all cards again, and a
    /// stopped command would read as a failed one: the card would show a
    /// wrong error until its next `every:`.
    ///
    /// `isFirst` is a run at the start of a time when the card shows. The
    /// user did not see its change, so the numbers do not roll
    /// (`RollingNumberText`). This is also true for a run that is under way
    /// from before.
    func refresh(_ card: ExtensionCard, in project: Project, store: CustomPaletteStore, isFirst: Bool) async {
        let key = Key(projectID: project.id, cardID: card.runID)
        guard let palette = store.palette(id: card.paletteID) else { return }
        if isFirst { still.insert(key) }
        guard !running.contains(key) else { return }
        running.insert(key)
        defer { running.remove(key) }
        var exports: [String: String] = [:]
        if let folder = store.entry(id: card.paletteID)?.extensionDirectory {
            exports[MactermExtension.directoryVariable] = folder.path(percentEncoded: false)
        }
        let place = (
            environment: CustomPaletteEnvironment.make(projectName: project.name, projectDirectory: project.path, exports: exports),
            directory: project.path
        )
        let (runner, conditionRunner) = (runner, conditionRunner)
        let outcome = await Task {
            await Self.run(card, palette: palette, in: place, runner: runner, conditionRunner: conditionRunner)
        }.value
        var transaction = Transaction()
        transaction.disablesAnimations = still.remove(key) != nil
        withTransaction(transaction) { cards[key, default: ExtensionCardState()].apply(outcome) }
    }

    /// One run of a card: the palette's `when:`, then the node's listing
    /// as the palette lists it (`CustomPaletteScope.list`).
    nonisolated static func run(
        _ card: ExtensionCard,
        palette: CustomPalette,
        in place: (environment: [String: String], directory: String),
        runner: @escaping CustomPaletteCommandRunner,
        conditionRunner: @escaping CustomPaletteCommandRunner
    ) async -> ExtensionCardState.Outcome {
        // `cardProblem` refused a card whose node has no list. A file
        // that changed since shows the error of the validator (English).
        guard let listing = palette.nodes[card.node]?.listing else { return .failed("node \"\(card.node)\" has no list:") }
        if let condition = palette.condition {
            let verdicts = await CustomPaletteConditions.evaluate(
                [condition.command], environment: place.environment, currentDirectory: place.directory, runner: conditionRunner
            )
            guard verdicts[condition.command] == true else { return .unavailable(condition.reason) }
        }
        switch await CustomPaletteScope.list(listing, requires: palette.requires, title: card.name, in: place, runner: runner) {
        case let .success(rows): return .rows(rows)
        case let .failure(.missing(programs)): return .needs(programs)
        case let .failure(.listing(failure)): return .failed(failure.detail ?? failure.title)
        }
    }
}

/// When a card runs (design 017 §3): while it may run (`isActive`, the
/// gate of every card, `CardRunGate`), at once, then
/// after each `interval`. It runs again at once when it may run again after
/// a time when it could not: Macterm became active, the window came back.
/// The loop checks each `tick`, so that one loop owns all three triggers.
/// It lives as long as the project screen's task. `refresh` gets true for a
/// run at once, and false for a run after an `interval`.
enum ExtensionCardSchedule {
    static let tick: Duration = .seconds(1)

    @MainActor
    static func run(
        every interval: Duration,
        isActive: @MainActor () -> Bool,
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        refresh: @MainActor (_ isFirst: Bool) async -> Void
    ) async {
        // The time since the last run ended; nil before the first run and
        // while the card may not run.
        var sinceRun: Duration?
        while !Task.isCancelled {
            if isActive() {
                if sinceRun.map({ $0 >= interval }) ?? true {
                    await refresh(sinceRun == nil)
                    sinceRun = .zero
                }
            } else {
                sinceRun = nil
            }
            do { try await sleep(tick) } catch { return }
            sinceRun = sinceRun.map { $0 + tick }
        }
    }

    /// A loop for each of `cards`, each on its own `every:`, until the
    /// caller's task is cancelled. Unstructured tasks, because the compiler
    /// does not check a `@MainActor` task group of this shape.
    @MainActor
    static func run(
        _ cards: [ExtensionCard],
        isActive: @escaping @MainActor () -> Bool,
        refresh: @escaping @MainActor (ExtensionCard, _ isFirst: Bool) async -> Void
    ) async {
        let loops = cards.map { card in
            Task { @MainActor in
                await run(every: card.interval, isActive: isActive) { await refresh(card, $0) }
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
