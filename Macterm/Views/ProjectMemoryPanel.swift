import SwiftUI

/// The size of the Project Insights panel. These values are outside the
/// panel, which is macOS 26 only, so that the card gallery can use them.
enum InsightsPanelMetrics {
    static let width: CGFloat = 320
    /// The panel's padding.
    static let padding: CGFloat = 16
    /// The width of a card: the panel's column.
    static let contentWidth = width - 2 * padding
    /// The space between two cards.
    static let cardSpacing: CGFloat = 20
}

/// The project memory panel: a floating Liquid Glass panel on the trailing
/// side of the window, over the terminal (the side sheet of Maps, mirrored).
/// It says where the user left off in the window's project, its git state,
/// and offers the next commands to run.
///
/// The panel is a list of cards in the order of the arrangement (design
/// 018 §4, `CardArrangement.insights`): Macterm's own sections (Summary,
/// Suggested, Git, Recent) and the extension cards for Insights. Edit Cards
/// is the same mode as on the project screen: drag to move, (−) to remove,
/// (+) for the card gallery, and Done.
///
/// Macterm's sections come from `ProjectMemory`: the command log and the git
/// state. macOS 26 and later only, as the whole feature is.
@available(macOS 26.0, *)
struct ProjectMemoryPanel: View {
    let project: Project

    @Environment(AppState.self)
    private var appState
    @Environment(ProjectStore.self)
    private var projectStore
    @Environment(WindowState.self)
    private var windowState
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    /// The height of each card, for the place of a drop.
    @State
    private var heights: [String: CGFloat] = [:]
    @State
    private var showsGallery = false
    /// The card that the user drags in edit mode, and how far down. A
    /// gesture state, so a cancelled drag leaves nothing behind.
    @GestureState
    private var drag: CardListDrag?

    private struct CardListDrag: Equatable {
        let card: String
        let translation: CGFloat
    }

    /// The space of the list: a drag measures in it, not in the card that
    /// moves while the drag goes on.
    private static let space = "ProjectInsightsCards"

    static let width = InsightsPanelMetrics.width
    /// The panel's padding.
    static let panelPadding = InsightsPanelMetrics.padding

    /// The failure card's corner: the rows are cards like it.
    static let rowCornerRadius: CGFloat = 12
    static let recentLimit = 8
    /// How often the git state is read again while the panel is up and
    /// Macterm is active: a file saved in an editor inside a pane is no
    /// finished command.
    static let gitRefreshInterval: Duration = .seconds(15)

    private var memory: ProjectMemory { .shared }
    private var summarizer: ProjectMemorySummarizer { .shared }
    private var entries: [MemoryEntry] { memory.store.loadedEntries(for: project.id) }
    private var git: GitStatus? { memory.git[project.id] }

    var body: some View {
        let cards = ProjectCardGrid.screen(for: project, appState: appState, window: windowState)
        let isEditing = windowState.cardEdit?.projectID == project.id
        ScrollView {
            VStack(alignment: .leading, spacing: InsightsPanelMetrics.cardSpacing) {
                header
                content(cards, isEditing: isEditing)
            }
            .padding(Self.panelPadding)
        }
        .scrollIndicators(.never)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isEditing {
                CardScreenBar(
                    buttons: .editing,
                    // The project screen's Done has Escape when it shows.
                    escapeEnds: !windowState.isCommandPaletteVisible && !showsProjectScreen,
                    customize: {},
                    add: { showsGallery = true },
                    done: { appState.endEditingCards(in: windowState) }
                )
            }
        }
        .frame(width: Self.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .glassPanel(cornerRadius: GlassPanelMetrics.sidePanelCornerRadius)
        .padding(GlassPanelMetrics.sidePanelInset)
        .sheet(isPresented: $showsGallery) {
            CardGallery(
                project: project,
                place: .insights,
                installed: ProjectCardGrid.hasExtensionCards(project) ? cards.installed : [],
                present: Set(cards.editable.insights)
            ) { offer, _ in
                appState.editCards(in: windowState) { $0.addToInsights(offer) }
            }
        }
        .extensionCardRuns(running(cards), for: project)
        // The edit ends with a switch to another project or tab, and when
        // the panel closes while the window shows no project screen.
        .onChange(of: project.id) { appState.endEditingCardsIfHidden(in: windowState) }
        .onChange(of: appState.selectedTab(for: project.id, in: windowState)?.id) {
            appState.endEditingCards(in: windowState)
        }
        .onDisappear { appState.endEditingCardsIfHidden(in: windowState) }
        .task(id: project.id) {
            memory.store.prepare(project.id)
            // The stored summary, for the paragraph. Nothing is written
            // here: a summary is written after a quiet period, at once for
            // a project with none (its first Git read), or by the button.
            summarizer.prepare(projectID: project.id)
            // Git changes that no command in this project makes (another
            // app, an editor in a pane) show up with no button: the panel
            // reads the state while it is up, and the task ends with it.
            while !Task.isCancelled {
                if NSApp.isActive { memory.refreshGit(project.id) }
                try? await Task.sleep(for: Self.gitRefreshInterval)
            }
        }
        .task(id: project.id) {
            // A local repository tells the panel when its git dir changes,
            // so a switch made anywhere moves the highlight at once
            // (`GitDirectoryWatcher`). The watch lives as long as the task.
            guard case let .local(path)? = ProjectPath.parse(project.path) else { return }
            let projectID = project.id
            let watcher = GitDirectoryWatcher(projectRoot: ProjectPath.canonicalLocal(path)) { [memory] in
                memory.refreshGit(projectID, after: ProjectMemory.gitReadAfterDirectoryChange)
            }
            guard watcher != nil else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3600))
            }
            withExtendedLifetime(watcher) {}
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Back from another app, where the user may have committed or
            // saved files.
            memory.refreshGit(project.id)
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            projectIcon
            ProjectPathText.text(SidebarTree.names(of: project, in: projectStore))
                .font(.title2.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
    }

    /// The project's row icon in the sidebar: the folder, in the color tag,
    /// at the sidebar's icon size.
    private var projectIcon: some View {
        TabRowIcon(symbol: "folder", index: 1)
            .foregroundStyle(project.color.map { AnyShapeStyle($0.color) } ?? AnyShapeStyle(.secondary))
    }

    // MARK: - Cards

    /// Whether the window shows the project screen of this project.
    private var showsProjectScreen: Bool {
        appState.projectWithCards(in: windowState)?.id == project.id
    }

    /// The extension cards that the panel runs: its own, but not those that
    /// the project screen of the window runs already, so a card has one loop.
    private func running(_ cards: ProjectCardGrid.Screen) -> [ExtensionCard] {
        let onScreen = showsProjectScreen ? Set(cards.running.map(\.id)) : []
        return cards.insights.filter { !onScreen.contains($0) }.compactMap { cards.extensionCards[$0] }
    }

    /// The cards in the order that they draw: while a drag goes on, the
    /// dragged card is at the place of its drop.
    private func order(_ shown: [String]) -> [String] {
        guard let drag, shown.contains(drag.card) else { return shown }
        let index = dropIndex(of: drag.card, translation: drag.translation, in: shown)
        var others = shown.filter { $0 != drag.card }
        others.insert(drag.card, at: min(index, others.count))
        return others
    }

    private func dropIndex(of card: String, translation: CGFloat, in shown: [String]) -> Int {
        CardArrangement.insightsDropIndex(
            of: card,
            translation: translation,
            in: shown,
            heights: heights,
            spacing: InsightsPanelMetrics.cardSpacing
        )
    }

    @ViewBuilder
    private func content(_ cards: ProjectCardGrid.Screen, isEditing: Bool) -> some View {
        let summary = ProjectMemorySummary(entries: entries)
        let actions = memory.suggestedActions(projectID: project.id, entries: entries)
        // The line says why the Summary is empty: no command and no Git state.
        // Git state fills the space, as the summary does from it. Before the
        // first read answers, the state is not known: show nothing.
        let showsGitOnlyNote = ProjectMemorySummary.showsGitOnlyNote(
            hasCommands: summary.lastActivity != nil,
            hasGitStateOrUnknown: git != nil || !memory.gitAnswered.contains(project.id)
        )
        let gates = InsightsSectionGates(
            summaryEnabled: summaryEnabled,
            showsGitOnlyNote: showsGitOnlyNote,
            hasUnresolvedFailure: summary.unresolvedFailure != nil,
            hasSuggestions: !actions.isEmpty,
            isRemote: project.isRemote,
            gitAnsweredOrReading: memory.gitAnswered.contains(project.id) || memory.readingGit.contains(project.id),
            hasEntries: !entries.isEmpty
        )
        let sections = Sections(summary: summary, actions: actions, showsGitOnlyNote: showsGitOnlyNote, gates: gates)
        // Edit Cards draws each card, so the user can move and remove a
        // section that has nothing to say now.
        let shown = isEditing ? cards.insights : cards.insights.filter(gates.draws)
        let drawn = order(shown)
        VStack(alignment: .leading, spacing: InsightsPanelMetrics.cardSpacing) {
            ForEach(drawn, id: \.self) { id in
                let isBuiltIn = CardOffer.owner(of: id) == CardOffer.macterm
                card(id, extensionCard: cards.extensionCards[id], sections: sections)
                    // Macterm's sections draw no box: the outline of edit
                    // mode needs room around their text.
                    .padding(isEditing && isBuiltIn ? 8 : 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // `disabled` also stops VoiceOver and the keyboard.
                    .disabled(isEditing)
                    .allowsHitTesting(!isEditing)
                    .contentShape(.rect)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        // A write of the same height would draw the panel again.
                        if heights[id] != height { heights[id] = height }
                    }
                    .gesture(dragGesture(for: id, shown: shown), including: isEditing ? .all : .subviews)
                    .contextMenu { menu(for: id, shown: shown, isEditing: isEditing) }
                    .modifier(CardEditChrome(
                        isEditing: isEditing,
                        isBuiltIn: isBuiltIn,
                        title: CardNames.title(of: id, extensionCard: cards.extensionCards[id]),
                        remove: { remove(id) }
                    ))
                    .zIndex(drag?.card == id ? 1 : 0)
            }
        }
        .coordinateSpace(.named(Self.space))
        .animation(drag != nil && !reduceMotion ? .snappy(duration: 0.2) : nil, value: drawn)
    }

    /// What Macterm's own sections show, read once for each draw.
    private struct Sections {
        let summary: ProjectMemorySummary
        let actions: [QuickAction]
        let showsGitOnlyNote: Bool
        let gates: InsightsSectionGates
    }

    /// One card: a section of Macterm, or an extension card at the width of
    /// the column with the rows that it has (at most 8). A section with
    /// nothing to say shows its name only, in edit mode.
    @ViewBuilder
    private func card(_ id: String, extensionCard: ExtensionCard?, sections: Sections) -> some View {
        if let extensionCard {
            ExtensionCardView(card: extensionCard, project: project, rowStyle: .full, statsSize: .medium)
        } else if !sections.gates.draws(id) {
            Text(verbatim: CardNames.title(of: id, extensionCard: nil))
                .font(.headline)
                .foregroundStyle(.secondary)
        } else {
            switch id {
            case CardOffer.summary.id:
                leftOffSection(sections.summary, showsGitOnlyNote: sections.showsGitOnlyNote)
            case CardOffer.suggested.id:
                section(String(localized: "Suggested")) {
                    VStack(spacing: 6) {
                        ForEach(sections.actions) { action in
                            actionRow(action)
                        }
                    }
                }
            case CardOffer.git.id:
                gitSection
            case CardOffer.recent.id:
                section(String(localized: "Recent")) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(entries.suffix(Self.recentLimit).reversed()) { entry in
                            recentRow(entry)
                        }
                    }
                }
            default:
                EmptyView()
            }
        }
    }

    private func dragGesture(for card: String, shown: [String]) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
            .updating($drag) { value, drag, _ in drag = CardListDrag(card: card, translation: value.translation.height) }
            .onEnded { value in
                let index = dropIndex(of: card, translation: value.translation.height, in: shown)
                appState.editCards(in: windowState) { $0.moveInInsights(card, to: index, among: shown) }
            }
    }

    @ViewBuilder
    private func menu(for card: String, shown: [String], isEditing: Bool) -> some View {
        if isEditing {
            ForEach([CardMoveDirection.up, .down], id: \.self) { direction in
                let index = CardArrangement.insightsIndex(of: card, moved: direction, among: shown)
                Button(direction.title) {
                    guard let index else { return }
                    appState.editCards(in: windowState) { $0.moveInInsights(card, to: index, among: shown) }
                }
                .disabled(index == nil)
            }
            Divider()
        } else {
            Button("Edit Cards") { appState.beginEditingCards(in: windowState) }
            Divider()
        }
        Button("Remove Card") { remove(card) }
    }

    private func remove(_ card: String) {
        appState.removeCard(card, from: .insights, of: project, in: windowState)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: title)
                .font(.headline)
            content()
        }
    }

    /// The Summary section: the model's paragraph or button, the git-only
    /// line or the failure card (`InsightsSectionGates.summary`).
    private func leftOffSection(_ summary: ProjectMemorySummary, showsGitOnlyNote: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            // The header row carries the reload button, so the body is the
            // paragraph alone.
            HStack(alignment: .firstTextBaseline) {
                Text("Summary")
                    .font(.headline)
                Spacer(minLength: 0)
                summaryButton
            }
            VStack(alignment: .leading, spacing: 10) {
                summaryParagraph
                if showsGitOnlyNote {
                    Text("Summary is only available in a git repository.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if let failure = summary.unresolvedFailure {
                    ProjectMemoryFailureCard(entry: failure)
                }
            }
        }
    }

    /// The model's paragraph, only where it can run, with the button that
    /// writes it again. With no summary yet, the button writes the first.
    @ViewBuilder
    private var summaryParagraph: some View {
        if summaryEnabled {
            let state = summarizer.state(for: project.id)
            switch state.phase {
            case .idle:
                EmptyView()
            case .failed where state.text.isEmpty:
                Text("The summary could not be written.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .failed:
                EmptyView()
            case .waiting where state.text.isEmpty:
                Text("Summarizing…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .waiting,
                 .streaming,
                 .done:
                // The model writes inline Markdown: backticks round commands
                // and files. Drawn, as Explain Output draws its reply.
                Text(ExplainPopoverView.rendered(state.text))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
    }

    /// The summary needs something to say: a command in the log, or a Git
    /// state that shows work, which is what a project shows before its
    /// first command (`ProjectMemoryDigest` is nil with neither).
    private var summaryEnabled: Bool {
        ProjectMemorySummarizer.isEnabled
            && (!entries.isEmpty || memory.git[project.id].map(ProjectMemoryDigest.gitShowsWork) == true)
    }

    /// The reload button of the Summary header: a spinner while the model
    /// writes, else the button, which writes the first summary too.
    @ViewBuilder
    private var summaryButton: some View {
        if summaryEnabled {
            let state = summarizer.state(for: project.id)
            if state.phase == .waiting || state.phase == .streaming {
                ProgressView().controlSize(.mini)
            } else {
                let title = state.phase == .done ? String(localized: "Summarize Again") : String(localized: "Summarize")
                Button(title, systemImage: "arrow.clockwise") { writeSummary() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help(title)
            }
        }
    }

    private func writeSummary() {
        Task { await memory.writeSummary(project.id, force: true) }
    }

    private func actionRow(_ action: QuickAction) -> some View {
        Button {
            ProjectMemoryActions.run(action, in: project, appState: appState, projects: projectStore.projects)
        } label: {
            HStack(spacing: 10) {
                // One glyph for every row: the rows are commands, and the
                // Summary says which one failed.
                Image(systemName: "terminal")
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    // A command's middle is its distinctive part; the
                    // reason is a sentence and reads from its start.
                    Text(verbatim: action.title)
                        .font(.callout.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let subtitle = action.subtitle {
                        Text(ExplainPopoverView.rendered(subtitle))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardRow(cornerRadius: Self.rowCornerRadius)
        }
        .buttonStyle(RowButtonStyle())
        .help(action.command)
    }

    // MARK: - Git

    private var gitSection: some View {
        section(String(localized: "Git")) {
            if let git {
                gitDetails(git)
            } else if memory.readingGit.contains(project.id) {
                ProgressView().controlSize(.small)
            } else if project.isRemote {
                gitNote(String(localized: "This folder is not in a Git repository, or Git is not installed on the host."))
            } else {
                gitNote(String(localized: "This folder is not in a Git repository, or Git is not installed."))
            }
        }
    }

    private func gitNote(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
    }

    private func gitDetails(_ git: GitStatus) -> some View {
        // The card is the branches, with the current one highlighted: no
        // branch line and no counts line above them.
        VStack(alignment: .leading, spacing: 8) {
            if git.branches.isEmpty {
                Text("No branches yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 6) {
                    ForEach(git.branches, id: \.name) { branch in
                        branchRow(branch, isCurrent: branch.name == git.branch)
                    }
                }
            }
        }
    }

    /// A branch with its latest commit's age, as a card row like the
    /// Suggested ones. The current branch is a row like the others, with the
    /// accent as its fill and a bold name; one style for every row keeps the
    /// ages in line. A click goes to the branch in the current pane: `cd`
    /// typed for a branch that a worktree has checked out, or `git switch`
    /// for a branch with none, so the switch is on the screen and in the
    /// shell's history.
    private func branchRow(_ branch: GitStatus.Branch, isCurrent: Bool) -> some View {
        Button {
            switchTo(branch, isCurrent: isCurrent)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                // The same glyph, in the same color, on every row: the
                // row's highlight alone marks the current branch. A check
                // read as "done".
                Image(systemName: "arrow.triangle.branch")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(verbatim: branch.name)
                    .font(.caption.monospaced().weight(isCurrent ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(branch.lastCommit.formatted(.relative(presentation: .named)))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardRow(cornerRadius: Self.rowCornerRadius, isHighlighted: isCurrent)
        }
        .buttonStyle(RowButtonStyle())
        .help(branchHelp(branch, isCurrent: isCurrent))
    }

    /// A branch row types into the current pane: `cd` to the worktree that
    /// has the branch checked out, or `git switch` for a branch with none.
    /// Local and remote alike, because the line goes to the shell that is
    /// up, wherever it runs. The branch name is typed as git reported it;
    /// a worktree path with a quote or a newline cannot be typed safely.
    private func switchTo(_ branch: GitStatus.Branch, isCurrent _: Bool) {
        let line: String
        if let worktree = branch.worktree {
            guard !worktree.contains("\""), !worktree.contains("\n") else {
                appState.presentToast(String(localized: "Macterm cannot type the path of that worktree."))
                return
            }
            line = "cd \"\(worktree)\""
        } else {
            line = "git switch \(branch.name)"
        }
        ProjectMemoryActions.type(line, in: project, appState: appState)
        // A remote shell may report no command end, and a remote git dir
        // has no watch: read the state when the switch should be done.
        memory.refreshGit(project.id, after: .seconds(1))
    }

    private func branchHelp(_ branch: GitStatus.Branch, isCurrent _: Bool) -> String {
        if let worktree = branch.worktree {
            return String(localized: "Go to the worktree at \(worktree) in this pane")
        }
        return String(localized: "Switch to \(branch.name) in this pane")
    }

    // MARK: - Recent

    private func recentRow(_ entry: MemoryEntry) -> some View {
        Button {
            guard let command = entry.command else { return }
            ProjectMemoryActions.run(
                command: command,
                directory: entry.directory,
                in: project,
                appState: appState,
                projects: projectStore.projects
            )
        } label: {
            HStack(spacing: 6) {
                outcomeGlyph(entry.outcome)
                Text(verbatim: entry.command ?? String(localized: "Unknown command"))
                    .font(.caption.monospaced())
                    .foregroundStyle(entry.command == nil ? .tertiary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(entry.finishedAt.formatted(.relative(presentation: .named)))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(entry.command == nil || entry.command.map(MemoryCommand.isMasked) == true)
        .help(recentHelp(entry))
    }

    private func recentHelp(_ entry: MemoryEntry) -> String {
        guard let command = entry.command else { return "" }
        if MemoryCommand.isMasked(command) {
            return String(localized: "This command had a secret. Macterm cannot run it again.")
        }
        return String(localized: "Run \(command) again in a new split")
    }

    @ViewBuilder
    private func outcomeGlyph(_ outcome: MemoryEntry.Outcome) -> some View {
        switch outcome {
        case .success:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failure:
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        case .unknown:
            Image(systemName: "circle").foregroundStyle(.tertiary)
        }
    }
}

private extension View {
    /// A row of the panel as a button body: a flat card like the failure
    /// card, in the quaternary fill, or in the accent color when
    /// `isHighlighted` (the current branch).
    func cardRow(cornerRadius: CGFloat, isHighlighted: Bool = false) -> some View {
        padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                isHighlighted ? AnyShapeStyle(Color.accentColor.opacity(0.2)) : AnyShapeStyle(.quaternary),
                in: .rect(cornerRadius: cornerRadius)
            )
            .contentShape(.rect(cornerRadius: cornerRadius))
    }
}

/// A card row dims while pressed; the plain style gives no sign of a press.
private struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// The failure card of the panel: the command, its exit code and the end of
/// its output tail (`ProjectMemorySummary.unresolvedFailure`).
@available(macOS 26.0, *)
struct ProjectMemoryFailureCard: View {
    let entry: MemoryEntry

    static let padding: CGFloat = 10
    /// The rows of the tail: the card stays this tall.
    static let tailRows = 6
    /// The cells on one row of the tail: the card's text width over the
    /// advance of the font that `.caption.monospaced()` resolves to,
    /// measured.
    static let tailColumns: Int = {
        let size = NSFont.preferredFont(forTextStyle: .caption1).pointSize
        let font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        let advance = ("0" as NSString).size(withAttributes: [.font: font]).width
        let textWidth = ProjectMemoryPanel.width - 2 * ProjectMemoryPanel.panelPadding - 2 * padding
        return max(1, Int(textWidth / advance))
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                Text(verbatim: entry.command ?? "")
                    .font(.callout.monospaced())
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            if let code = entry.exitCode {
                Text("Failed with exit code \(code)")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if let tail = entry.failureTail {
                // The end of the tail: the error is the last line. The text
                // already fits the card's rows (`MemoryEntry.cardTail`), so
                // no `lineLimit` cuts the end of it.
                Text(verbatim: MemoryEntry.cardTail(tail, rows: Self.tailRows, columns: Self.tailColumns))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .padding(Self.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.12), in: .rect(cornerRadius: ProjectMemoryPanel.rowCornerRadius))
    }
}
