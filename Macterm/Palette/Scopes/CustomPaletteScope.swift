import AppKit
import Foundation

/// One screen of a custom palette: which palette, which node, what the rows
/// above exported, and the pill naming it — the row that was picked to get
/// here. Two frames of one node under different selections are different
/// targets, which is what lets `Pods` be reached from the root and from a
/// namespace alike.
struct CustomPaletteTarget: Hashable {
    let paletteID: String
    let node: String
    let exports: [String: String]
    let pill: PalettePill

    func entering(_ node: String, pill: PalettePill, adding exports: [String: String]) -> CustomPaletteTarget {
        CustomPaletteTarget(
            paletteID: paletteID,
            node: node,
            exports: self.exports.merging(exports) { _, new in new },
            pill: pill
        )
    }
}

/// A custom palette's screen (`CustomPaletteFile`). A menu node lists its
/// items at once; a listing node runs its command once on `activate`, in
/// `sh -o errexit` or its `#!` interpreter (`CustomPaletteScript`) with the
/// target's exports in the environment, reports `loading` meanwhile, keeps
/// the rows and filters them per
/// keystroke. A command that fails — not found, non-zero, output that isn't
/// the shape asked for — becomes `failure`, retried with ⌘R.
///
/// A listing with `query: true` also runs again for the typed text
/// (`MACTERM_QUERY`), `queryPause` after the last keystroke, so the search
/// finds items that the first run did not list (Ethan, issue 0901). The
/// run's new rows join the first rows, and the search reads them all; the
/// run's rows that this search does not match follow, in the command's
/// order. A run for older text is cancelled, and its rows never show.
/// While a run waits, the screen searches the rows it has. A run shows
/// `loading` only while no row is on the screen or after `slowQuery`. A
/// failed run is `failure`. ⌘R runs it again, and other text starts a run
/// for that text.
@MainActor
final class CustomPaletteScope: PaletteScope {
    let target: CustomPaletteTarget
    private let runner: CustomPaletteCommandRunner
    private let conditionRunner: CustomPaletteCommandRunner

    /// The first listing or the palette's check in flight.
    private var listingLoading: PaletteLoading?
    /// The first listing's failure, or the palette's.
    private var listingFailure: PaletteFailure?

    var loading: PaletteLoading? {
        if let listingLoading { return listingLoading }
        guard let pending = pendingQuery, !showsRows || pending.isSlow else { return nil }
        return PaletteLoading(message: String(localized: "Searching \(target.pill.title)…"))
    }

    var failure: PaletteFailure? { listingFailure ?? queryFailure?.failure }

    /// How long the typing must pause before a `query: true` listing runs
    /// for the text.
    static let queryPause: Duration = .milliseconds(300)
    /// How long a run for the text can take before the field shows a
    /// spinner over the rows.
    static let slowQuery: Duration = .seconds(1)

    /// The run for the typed text that is waiting for the pause or running.
    private var pendingQuery: PendingQuery?
    /// The rows of the last run for typed text, and that text.
    private var queryRows: QueryRows?
    /// The last run for typed text failed, and that text. A run for other
    /// text clears it.
    private var queryFailure: (text: String, failure: PaletteFailure)?
    /// Whether the last `sections` showed any row.
    private var showsRows = false

    /// The first rows and the rows that a run for `text` added, searched
    /// together. A row of the run that the first rows have is not added.
    private struct QueryRows {
        let text: String
        let rows: [CustomPaletteRow]
        /// The indices in `rows` of the added rows, in the command's order.
        let added: Range<Int>
        let search: SearchSession

        init(text: String, first: [CustomPaletteRow], run: [CustomPaletteRow]) {
            self.text = text
            let added = run.filter { !first.contains($0) }
            rows = first + added
            self.added = first.count ..< rows.count
            search = SearchSession(index: SearchIndex(rows.map(\.match)))
        }
    }

    private struct PendingQuery {
        let text: String
        let task: Task<Void, Never>
        var isSlow = false
    }

    private var rows: [CustomPaletteRow]? {
        didSet { rowSearch = rows.map { SearchSession(index: SearchIndex($0.map(\.match))) } }
    }

    /// The listing's rows prepared for search once, when they arrive: a
    /// listing can be thousands of lines, and each keystroke then only
    /// searches — only the last matches, when it narrows the query.
    private var rowSearch: SearchSession?
    private var task: Task<Void, Never>?
    private var onChange: (@MainActor () -> Void)?
    private var context: PaletteContext?

    /// The `when:` checks running (`CustomPaletteCondition`): the palette's
    /// own on its root, then its items'.
    private var checks: Task<Void, Never>?
    /// While the palette's own check runs on its root, nothing is shown: a
    /// palette that can't be used now says why rather than listing.
    private var gated = false
    /// The items' checks, by command — each run once per screen, however
    /// many items share it.
    private var itemVerdicts: [String: Bool] = [:]
    /// Whether this screen has started its checks and listing: once per
    /// frame, so returning to it restarts nothing; ⌘R starts them again.
    private var begun = false

    init(
        target: CustomPaletteTarget,
        runner: @escaping CustomPaletteCommandRunner = CustomPaletteRunner.run,
        conditionRunner: @escaping CustomPaletteCommandRunner = CustomPaletteRunner.checkCondition
    ) {
        self.target = target
        self.runner = runner
        self.conditionRunner = conditionRunner
    }

    private func palette(_ context: PaletteContext) -> CustomPalette? {
        context.appState.customPalettes.palette(id: target.paletteID)
    }

    private func node(_ context: PaletteContext) -> CustomPalette.Node? {
        palette(context)?.nodes[target.node]
    }

    var placeholder: String {
        if let context, let placeholder = node(context)?.placeholder { return placeholder }
        return String(localized: "Search \(target.pill.title)...")
    }

    func activate(context: PaletteContext, onChange: @escaping @MainActor () -> Void) {
        self.context = context
        self.onChange = onChange
        guard fileReads(context), !begun else { return }
        begun = true
        begin()
    }

    /// On the palette's root, its own `when:` first; then the items' checks
    /// and the listing, side by side.
    private func begin() {
        guard let context, let palette = palette(context) else { return }
        guard target.node == palette.root, let condition = palette.condition else { return proceed() }
        let (environment, cwd) = Self.commandContext(for: target, context: context)
        let runner = conditionRunner
        gated = true
        listingLoading = PaletteLoading(message: String(localized: "Checking \(palette.name)…"))
        onChange?()
        checks = Task { @MainActor [weak self] in
            let verdicts = await CustomPaletteConditions.evaluate(
                [condition.command], environment: environment, currentDirectory: cwd, runner: runner
            )
            guard let self, !Task.isCancelled else { return }
            checks = nil
            listingLoading = nil
            gated = false
            if verdicts[condition.command] == true {
                proceed()
            } else {
                listingFailure = PaletteFailure(
                    title: String(localized: "\(palette.name) is not available"),
                    detail: condition.reason
                )
                onChange?()
            }
        }
    }

    private func proceed() {
        startItemChecks()
        if let context, node(context)?.listing != nil {
            startListing()
        } else {
            onChange?()
        }
    }

    /// The items' `when:` checks, each distinct command once. An item is
    /// usable until its check says otherwise.
    private func startItemChecks() {
        guard let context, let node = node(context) else { return }
        let commands = Set(node.items.compactMap(\.condition?.command))
        guard !commands.isEmpty else { return }
        let (environment, cwd) = Self.commandContext(for: target, context: context)
        let runner = conditionRunner
        checks = Task { @MainActor [weak self] in
            let verdicts = await CustomPaletteConditions.evaluate(
                commands, environment: environment, currentDirectory: cwd, runner: runner
            )
            guard let self, !Task.isCancelled else { return }
            checks = nil
            itemVerdicts = verdicts
            onChange?()
        }
    }

    /// Whether the palette's file read: a file that didn't is this screen's
    /// `failure`, named after the file with the validator's diagnosis, so
    /// entering a broken palette shows what is wrong with it.
    private func fileReads(_ context: PaletteContext) -> Bool {
        guard let entry = context.appState.customPalettes.entry(id: target.paletteID) else {
            listingFailure = PaletteFailure(title: String(localized: "This palette's file is gone"), detail: nil)
            return false
        }
        if let error = entry.failure {
            listingFailure = PaletteFailure(
                title: String(localized: "Cannot read \(entry.fileURL.lastPathComponent)"),
                detail: error.localizedDescription
            )
            return false
        }
        return true
    }

    func deactivate() {
        task?.cancel()
        task = nil
        checks?.cancel()
        checks = nil
        pendingQuery?.task.cancel()
        pendingQuery = nil
    }

    /// ⌘R and Retry. After a failed run for the typed text, only the run
    /// for the text runs again. Else the file is read again and the first
    /// listing runs. When the field has text, a run for it follows.
    func retry() {
        // A failed run for the typed text runs again; the next `sections`
        // starts it.
        if listingFailure == nil, queryFailure != nil {
            queryFailure = nil
            onChange?()
            return
        }
        guard task == nil, checks == nil else { return }
        listingFailure = nil
        // The first rows change, so a run for the typed text runs again.
        pendingQuery?.task.cancel()
        pendingQuery = nil
        queryRows = nil
        queryFailure = nil
        itemVerdicts = [:]
        // The file may have been fixed since: read it again before deciding
        // what there is to check and list.
        guard let context else { return }
        context.appState.customPalettes.reload()
        guard fileReads(context) else {
            onChange?()
            return
        }
        begun = true
        begin()
    }

    private func startListing() {
        guard let context, let palette = palette(context), let listing = palette.nodes[target.node]?.listing else { return }
        let (environment, cwd) = Self.commandContext(for: target, context: context)
        let requires = palette.requires
        let runner = runner
        let title = target.pill.title
        listingLoading = PaletteLoading(message: String(localized: "Listing \(title)…"))
        onChange?()
        task = Task { @MainActor [weak self] in
            let outcome: Result<[CustomPaletteRow], PaletteFailure> = switch await Self.list(
                listing, requires: requires, title: title, in: (environment, cwd), runner: runner
            ) {
            case let .success(rows): .success(rows)
            case let .failure(.listing(failure)): .failure(failure)
            case let .failure(.missing(programs)): .failure(PaletteFailure(
                    title: String(localized: "Cannot list \(title)"),
                    detail: CustomPaletteRequirements.message(missing: programs)
                ))
            }
            guard let self, !Task.isCancelled else { return }
            self.task = nil
            self.listingLoading = nil
            switch outcome {
            case let .success(rows): self.rows = rows
            case let .failure(failure): self.listingFailure = failure
            }
            self.onChange?()
        }
    }

    /// Keep the run for the typed text in step with `text`: none for an
    /// empty field, else one run for the text after `queryPause`. A run for
    /// other text is cancelled, and a task that ends after a newer text
    /// came drops its rows.
    private func followQuery(_ text: String, listing: CustomPalette.Listing) {
        if let pending = pendingQuery, pending.text != text {
            pending.task.cancel()
            pendingQuery = nil
        }
        guard !text.isEmpty else {
            queryRows = nil
            queryFailure = nil
            return
        }
        // Running for it, done for it, or failed for it (⌘R runs it again).
        guard pendingQuery == nil, queryRows?.text != text, queryFailure?.text != text else { return }
        queryFailure = nil
        guard let context, let palette = palette(context) else { return }
        var (environment, cwd) = Self.commandContext(for: target, context: context)
        environment[CustomPaletteEnvironment.queryKey] = text
        let requires = palette.requires
        let runner = runner
        let title = target.pill.title
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.queryPause)
            guard !Task.isCancelled else { return }
            let slow = Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.slowQuery)
                guard let self, !Task.isCancelled, pendingQuery?.text == text else { return }
                pendingQuery?.isSlow = true
                onChange?()
            }
            defer { slow.cancel() }
            let outcome = await Self.list(listing, requires: requires, title: title, in: (environment, cwd), runner: runner)
            guard let self, !Task.isCancelled, pendingQuery?.text == text else { return }
            pendingQuery = nil
            switch outcome {
            case let .success(rows):
                queryRows = QueryRows(text: text, first: self.rows ?? [], run: rows)
            case let .failure(.listing(failure)):
                queryFailure = (text, failure)
            case let .failure(.missing(programs)):
                queryFailure = (text, PaletteFailure(
                    title: String(localized: "Cannot list \(title)"),
                    detail: CustomPaletteRequirements.message(missing: programs)
                ))
            }
            onChange?()
        }
        pendingQuery = PendingQuery(text: text, task: task)
    }

    /// Why a listing gave no rows: its own failure, or the programs of
    /// `requires:` that are not on the PATH.
    enum ListFailure: Error, Equatable {
        case listing(PaletteFailure)
        case missing([String])
    }

    /// One run of a listing: the command, its rows, and only after a failed
    /// command the probe of `requires:`. The palette's screen and a
    /// card (`ExtensionCardRuns`) both list through this.
    nonisolated static func list(
        _ listing: CustomPalette.Listing,
        requires: [String],
        title: String,
        in place: (environment: [String: String], directory: String),
        runner: @escaping CustomPaletteCommandRunner
    ) async -> Result<[CustomPaletteRow], ListFailure> {
        var (environment, directory) = place
        // A `query: true` listing always has the variable: empty on a run
        // for no text, the palette's and a card's first run.
        if listing.query, environment[CustomPaletteEnvironment.queryKey] == nil {
            environment[CustomPaletteEnvironment.queryKey] = ""
        }
        let invocation = CustomPaletteScript.invocation(of: listing.command)
        do {
            let result = try await runner(invocation.line, environment.merging(invocation.environment) { _, new in new }, directory)
            switch await rows(from: result, listing: listing, title: title) {
            case let .success(rows):
                return .success(rows)
            case let .failure(failure):
                if result.status != 0 {
                    let missing = await CustomPaletteRequirements.missing(
                        requires, environment: environment, currentDirectory: directory, runner: runner
                    )
                    if !missing.isEmpty { return .failure(.missing(missing)) }
                }
                return .failure(.listing(failure))
            }
        } catch is CustomPaletteRunner.TimedOut {
            return .failure(.listing(PaletteFailure(
                title: String(localized: "Cannot list \(title)"),
                detail: String(
                    localized: "The command did not finish within \(CustomPaletteRunner.timeout.components.seconds) seconds."
                )
            )))
        } catch {
            return .failure(.listing(PaletteFailure(title: String(localized: "Cannot list \(title)"), detail: error.localizedDescription)))
        }
    }

    /// The rows a command's result yields, or why it yields none. Pure:
    /// `CustomPaletteScopeTests` drives every shape through it.
    static func rows(
        from result: CustomPaletteCommandResult,
        listing: CustomPalette.Listing,
        title: String
    ) -> Result<[CustomPaletteRow], PaletteFailure> {
        let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.status == 0 else {
            return .failure(PaletteFailure(
                title: String(localized: "Cannot list \(title)"),
                detail: stderr.isEmpty ? String(localized: "The command exited with status \(result.status).") : stderr
            ))
        }
        do {
            return try .success(CustomPaletteRows.parse(output: result.stdout, listing: listing))
        } catch let failure as CustomPaletteRows.Failure {
            let detail = switch failure {
            case let .notJSON(reason): String(localized: "Output is not JSON: \(reason)")
            case let .rowsNotFound(path): String(localized: "Nothing at rows: \(path) in the output")
            case let .rowsNotAnArray(path): String(localized: "rows: \(path) is not an array")
            case let .plainOutputWithRowsPath(path): String(localized: "rows: \(path) names a path, but the output is not JSON")
            }
            return .failure(PaletteFailure(
                title: String(localized: "Cannot read \(title)"),
                detail: stderr.isEmpty ? detail : "\(detail)\n\(stderr)"
            ))
        } catch {
            return .failure(PaletteFailure(title: String(localized: "Cannot read \(title)"), detail: error.localizedDescription))
        }
    }

    func sections(for query: PaletteQuery, context: PaletteContext) -> [PaletteSection] {
        self.context = context
        guard fileReads(context), !gated, let palette = palette(context) else { return [] }
        guard let node = palette.nodes[target.node] else {
            // The palette's notice, as every message of a screen. ⌘R reads
            // the file again.
            listingFailure = listingFailure ?? PaletteFailure(
                title: String(localized: "No node named \(target.node)"),
                detail: String(localized: "Check the palette's file")
            )
            return []
        }
        let search = SearchQuery(query.trimmed)
        let written: [PaletteItem] = node.items.enumerated().compactMap { index, entry in
            guard let match = Search.match(search, fields: [entry.title, entry.subtitle].compactMap(\.self)) else { return nil }
            // Every value in a written item is literal, so a `copy:`,
            // `open:` or `cwd:` operand is the action's own text.
            return item(Row(
                id: "menu:\(index)",
                title: entry.title,
                subtitle: entry.subtitle,
                icon: entry.icon ?? node.fixedIcon,
                exports: entry.exports,
                outcome: entry.outcome,
                operand: entry.outcome.literalOperand,
                alt: entry.alt,
                altOperand: entry.alt.flatMap { CustomPaletteOutcome.perform($0.action).literalOperand },
                unavailable: entry.condition.flatMap { itemVerdicts[$0.command] == false ? $0.reason : nil }
            ), context: context).with(match)
        }
        let listed: [PaletteItem] = node.listing.map { listing in
            guard let rows, let rowSearch else { return [] }
            let text = query.trimmed
            if listing.query { followQuery(text, listing: listing) }
            // The rows that a run for this text, or for the start of it,
            // added to the first rows; else the first rows.
            let base = listing.query && !text.isEmpty
                ? queryRows.flatMap { text.hasPrefix($0.text) ? $0 : nil } : nil
            let (shown, session) = base.map { ($0.rows, $0.search) } ?? (rows, rowSearch)
            let found: [(index: Int, score: Int32)] = search.isEmpty
                ? shown.indices.map { ($0, 0) }
                : session.search(text).map { ($0.index, $0.score) }
            let matched = found.map { index, score in
                let row = shown[index]
                // Highlights are offsets in the first field matched, which
                // is the title unless the row's `match:` leads with another.
                let highlights = !search.isEmpty && row.match.first == row.title
                    ? session.index.highlights(search, at: index) : []
                return listedItem(row, at: index, listing: listing, nodeIcon: node.fixedIcon, context: context)
                    .with(score: -Int(score), highlights: highlights)
            }
            // The command found the rest of its rows by text that this
            // search does not read (a body, a word form): after the
            // matches, in the command's order.
            guard let base, base.text == text else { return matched }
            let matchedIndices = Set(found.map(\.index))
            return matched + base.added.filter { !matchedIndices.contains($0) }.map { index in
                listedItem(shown[index], at: index, listing: listing, nodeIcon: node.fixedIcon, context: context)
                    .with(score: index, highlights: [])
            }
        } ?? []
        let items = written + listed
        showsRows = !items.isEmpty
        // Empty, the listing's own order; searching, best match first.
        let ranked = query.isEmpty ? items : items.rankedByScore()
        return ranked.isEmpty ? [] : [PaletteSection(header: nil, items: ranked)]
    }

    /// A listing's row as the palette row: what it shows and what a pick
    /// does. A card draws its rows from this too, so a card row does
    /// what the same palette row does (design 017 §5).
    func listedItem(
        _ row: CustomPaletteRow,
        at index: Int,
        listing: CustomPalette.Listing,
        nodeIcon: String?,
        context: PaletteContext
    ) -> PaletteItem {
        item(Row(
            id: "row:\(index)",
            title: row.title,
            subtitle: row.subtitle,
            icon: row.icon ?? nodeIcon,
            exports: row.exports,
            outcome: listing.outcome,
            operand: row.operand,
            alt: listing.alt,
            altOperand: row.altOperand,
            detail: row.detail,
            state: row.state
        ), context: context)
    }

    /// What a menu item and a listing row have in common once resolved:
    /// everything a palette row is built from.
    private struct Row {
        let id: String
        let title: String
        let subtitle: String?
        let icon: String?
        let exports: [String: String]
        let outcome: CustomPaletteOutcome
        let operand: String?
        let alt: CustomPaletteAlt?
        let altOperand: String?
        var detail: String?
        var state: PaletteRowState?
        /// Why the row can't be used now (its `when:` failed): muted, with
        /// this in place of its subtitle.
        var unavailable: String?
    }

    private func item(_ row: Row, context: PaletteContext) -> PaletteItem {
        let subtitle = row.unavailable ?? row.subtitle
        let isEnabled = row.unavailable == nil
        let exports = target.exports.merging(row.exports) { _, new in new }
            .merging(Self.extensionExports(paletteID: target.paletteID, context: context)) { _, new in new }
        let alt = row.alt.map { alt in
            PaletteAltAction(title: alt.title) { [
                appState = context.appState,
                projects = context.projectStore.projects,
                altOperand = row.altOperand
            ] in
                CustomPaletteActions.perform(alt.action, operand: altOperand, exports: exports, appState: appState, projects: projects)
            }
        }
        let entry = context.appState.customPalettes.entry(id: target.paletteID)
        let icon = entry?.icon(row.icon)
        switch row.outcome {
        case let .enter(node):
            // The pill shows the icon that the row draws (a pull request's
            // state), else the `icon:` of the node that it enters, else the
            // pill of this frame. An icon file with no good copy gives no icon.
            let named = row.icon ?? palette(context)?.nodes[node]?.fixedIcon
            let nextIcon = named == nil ? target.pill.icon : entry?.icon(named)
            let next = target.entering(node, pill: PalettePill(title: row.title, icon: nextIcon), adding: row.exports)
            var item = PaletteItem(
                id: "\(target.node)/\(row.id)",
                title: row.title,
                subtitle: subtitle,
                isEnabled: isEnabled,
                opensScope: .custom(next),
                icon: icon,
                alt: alt,
                detail: row.detail,
                state: row.state,
                action: {}
            )
            // A row that names an icon file with no good copy draws no icon,
            // not the icon of the pill that it opens (`ExtensionIconFiles.icon`).
            if row.icon != nil, icon == nil { item.icon = nil }
            return item
        case let .perform(action):
            let operand = row.operand
            return PaletteItem(
                id: "\(target.node)/\(row.id)",
                title: row.title,
                subtitle: subtitle,
                isEnabled: isEnabled,
                icon: icon,
                alt: alt,
                detail: row.detail,
                state: row.state,
                action: { [appState = context.appState, projects = context.projectStore.projects] in
                    CustomPaletteActions.perform(action, operand: operand, exports: exports, appState: appState, projects: projects)
                }
            )
        }
    }

    // MARK: - Context

    static func projectDirectory(_ context: PaletteContext) -> String? {
        guard let projectID = context.appState.activeProjectID,
              let project = context.projectStore.projects.first(where: { $0.id == projectID }),
              !project.isRemote
        else { return nil }
        return project.path
    }

    /// Where a listing or a check runs: the target's environment, in the
    /// project's directory — a remote project's or the pinned tabs' on this
    /// Mac, in the home folder rather than the app's own `/`.
    static func commandContext(for target: CustomPaletteTarget, context: PaletteContext) -> ([String: String], String) {
        commandContext(
            exports: target.exports.merging(extensionExports(paletteID: target.paletteID, context: context)) { _, new in new },
            context: context
        )
    }

    /// An installed extension's folder, as `MACTERM_EXTENSION_DIR` — a
    /// reserved export, so no palette's own can collide with it.
    static func extensionExports(paletteID: String, context: PaletteContext) -> [String: String] {
        guard let folder = context.appState.customPalettes.entry(id: paletteID)?.extensionDirectory else { return [:] }
        return [MactermExtension.directoryVariable: folder.path(percentEncoded: false)]
    }

    static func commandContext(exports: [String: String], context: PaletteContext) -> ([String: String], String) {
        (
            environment(exports: exports, context: context),
            projectDirectory(context) ?? FileManager.default.homeDirectoryForCurrentUser.path
        )
    }

    static func environment(for target: CustomPaletteTarget, context: PaletteContext) -> [String: String] {
        environment(exports: target.exports, context: context)
    }

    static func environment(exports: [String: String], context: PaletteContext) -> [String: String] {
        let project = context.appState.activeProjectID.flatMap { id in context.projectStore.projects.first { $0.id == id } }
        return CustomPaletteEnvironment.make(
            projectName: project?.name,
            projectDirectory: projectDirectory(context),
            exports: exports
        )
    }
}

private extension CustomPaletteOutcome {
    /// A written item's `copy:`, `open:` or `cwd:` text, which is literal.
    var literalOperand: String? {
        switch self {
        case let .perform(.copy(text)),
             let .perform(.open(text)),
             let .perform(.run(_, _, text?)): text
        case .perform(.run),
             .enter: nil
        }
    }
}

/// What a custom palette's row does when picked, after the palette closes.
@MainActor
enum CustomPaletteActions {
    static func perform(
        _ action: CustomPaletteAction,
        operand: String?,
        exports: [String: String],
        appState: AppState,
        projects: [Project]
    ) {
        switch action {
        case let .run(command, place, cwd):
            guard let projectID = appState.activeProjectID else {
                appState.presentToast(String(localized: "No project to run in"))
                return
            }
            // A pinned tab belongs to no project. A tab born in the pinned
            // project would be pinned itself, so the command always splits
            // beside the focused pane there, as a clicked text file does.
            if appState.showsPinnedRecords(projectID) {
                guard let pane = appState.focusedPane(for: projectID) else {
                    appState.presentToast(String(localized: "No pane to run beside"))
                    return
                }
                if command != nil, pane.isRemote {
                    refuseRemoteExtensionRun(appState)
                    return
                }
                let env = CustomPaletteEnvironment.make(projectName: nil, projectDirectory: nil, exports: exports)
                let start = command.map(PaneStartCommand.wrapped)
                let direction = SplitDirection.auto(for: SurfaceRegistry.shared.view(of: pane)?.bounds.size ?? .zero)
                if cwd != nil {
                    guard let directory = directory(operand, base: PinnedTabs.fallbackRoot, appState: appState) else { return }
                    appState.splitPane(
                        pane.id,
                        direction: direction,
                        projectID: projectID,
                        command: start,
                        env: env,
                        newPaneWorkingDirectory: directory
                    )
                } else {
                    appState.splitPane(
                        pane.id,
                        direction: direction,
                        projectID: projectID,
                        projectDirectory: PinnedTabs.fallbackRoot,
                        command: start,
                        env: env
                    )
                }
                return
            }
            guard let project = projects.first(where: { $0.id == projectID }) else {
                appState.presentToast(String(localized: "No project to run in"))
                return
            }
            let env = CustomPaletteEnvironment.make(
                projectName: project.name,
                projectDirectory: project.isRemote ? nil : project.path,
                exports: exports
            )
            let start = command.map(PaneStartCommand.wrapped)
            if cwd != nil {
                // A `cwd:` is a directory on this Mac, where every listing
                // runs. A remote project's terminals are on the host.
                guard !project.isRemote else {
                    appState.presentToast(String(localized: "A remote project cannot open a directory on this Mac"))
                    return
                }
                guard let directory = directory(operand, base: project.path, appState: appState) else { return }
                if place == .split, let pane = appState.focusedPane(for: projectID) {
                    let split = appState.splitPane(
                        pane.id,
                        direction: .auto(for: SurfaceRegistry.shared.view(of: pane)?.bounds.size ?? .zero),
                        projectID: projectID,
                        command: start,
                        env: env,
                        newPaneWorkingDirectory: directory
                    )
                    show(split, appState: appState)
                } else {
                    appState.createTab(projectID: projectID, projects: projects, workingDirectory: directory, command: start, env: env)
                }
                return
            }
            if command != nil, project.isRemote {
                refuseRemoteExtensionRun(appState)
                return
            }
            switch place {
            case .tab:
                appState.createTab(projectID: projectID, projects: projects, command: start, env: env)
            case .split:
                if let pane = appState.focusedPane(for: projectID) {
                    let split = appState.splitPane(
                        pane.id,
                        direction: .auto(for: SurfaceRegistry.shared.view(of: pane)?.bounds.size ?? .zero),
                        projectID: projectID,
                        projectDirectory: project.path,
                        command: start,
                        env: env
                    )
                    show(split, appState: appState)
                } else {
                    appState.createTab(projectID: projectID, projects: projects, command: start, env: env)
                }
            }
        case .copy:
            guard let operand else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(operand, forType: .string)
        case .open:
            guard let operand else { return }
            if let url = URL(string: operand), url.scheme != nil {
                NSWorkspace.shared.open(url)
            } else {
                NSWorkspace.shared.open(fileURL(operand, appState: appState, projects: projects))
            }
        }
    }

    /// Shows the pane that a split made. A split shows no tab
    /// (`AppState.splitPane`), so a command that a card or the palette ran on
    /// the project screen went to a pane that the window did not show, and
    /// nothing seemed to happen (UI review 1403). A new tab shows by itself.
    private static func show(_ pane: UUID?, appState: AppState) {
        guard let pane, appState.keyWindowShowsProjectScreen, let place = appState.model.locate(pane: pane) else { return }
        appState.selectTab(place.tab.id, projectID: place.projectID)
    }

    /// An extension's lists, checks and exports are of this Mac. A remote
    /// pane would type the command on the host with no environment.
    private static func refuseRemoteExtensionRun(_ appState: AppState) {
        appState.presentToast(String(localized: "A remote project cannot run an extension's command"))
    }

    /// A `cwd:` as an existing directory: `~` expanded, a relative path
    /// against `base`. nil, with a toast that says why, when the row names
    /// none or the directory is not there.
    static func directory(_ operand: String?, base: String, appState: AppState) -> String? {
        guard let operand, !operand.isEmpty else {
            appState.presentToast(String(localized: "The row has no directory"))
            return nil
        }
        let path = operand.hasPrefix("/") || operand.hasPrefix("~")
            ? ProjectPath.canonicalLocal(operand)
            : ProjectPath.canonicalLocal(ProjectPath.canonicalLocal(base) + "/" + operand)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            appState.presentToast(String(localized: "No directory at \(path)"))
            return nil
        }
        return path
    }

    /// An `open:` path as a file URL: a relative one (`git ls-files`'s
    /// `src/main.swift`) against the active local project, where the
    /// listing that printed it ran, else the home folder — never the app's
    /// own `/`.
    static func fileURL(_ operand: String, appState: AppState, projects: [Project]) -> URL {
        let path = (operand as NSString).expandingTildeInPath
        guard !path.hasPrefix("/") else { return URL(fileURLWithPath: path) }
        let project = appState.activeProjectID.flatMap { id in projects.first { $0.id == id } }
        let base = project.flatMap { $0.isRemote ? nil : $0.path } ?? FileManager.default.homeDirectoryForCurrentUser.path
        return URL(fileURLWithPath: base, isDirectory: true).appendingPathComponent(path).standardizedFileURL
    }
}
