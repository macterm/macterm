import SwiftUI

/// The Git card of the project screen (design 021 §4, issue 1074): the
/// branch, ahead and behind, and the count of changed files, at each size.
/// It shows no list of files (Ethan, UI review 1167: too much detail).
///
/// It reads `ProjectGit` itself, not `ProjectMemory`: it needs no Project
/// Insights and no Apple Intelligence, and its reads start no summary.
/// It reads only while its screen is visible (`CardRunGate`):
/// when it shows, when the screen becomes visible again, and for a local
/// project when its git dir changes (`GitDirectoryWatcher`). It has no
/// timer and no click action. A folder that is not a repository, a project
/// with no folder and a host that no server answers for show one short
/// line with the reason. The card never hides.
///
/// It has the box and the title line of an extension card (`CardBox`,
/// Ethan, UI review 1204), with the branch symbol and "Git".
struct GitCard: View {
    let project: Project

    @Environment(AppState.self)
    private var appState
    @Environment(WindowState.self)
    private var windowState: WindowState?
    @State
    private var reader = GitCardReader()

    var body: some View {
        CardBox(accessibilityLabel: GitCardContent.name) {
            CardBoxTitle(name: GitCardContent.name, symbol: GitCardContent.symbol)
        } content: {
            content
        }
        .task(id: project.path) {
            let (appState, windowState) = (appState, windowState)
            await reader.run(for: project) {
                guard let windowState else { return NSApp.isActive }
                return CardRunGate.isOpen(appState.windowRegistry.nsWindow(for: windowState))
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch reader.state {
        case .reading:
            ProgressView()
                .controlSize(.small)
        case let .status(status):
            GitCardStatusView(status: status)
        case let .unavailable(reason):
            GitCardReasonView(reason: reason)
        }
    }
}

/// What the Git card shows. Pure, so that tests check the texts with no
/// view.
enum GitCardContent {
    /// The card's name, in its title line and for VoiceOver.
    static var name: String {
        CardNames.title(of: CardOffer.git.id, extensionCard: nil)
    }

    /// The space between an arrow and its count, and between the ahead
    /// pair and the behind pair (UI review 1230).
    static let arrowGap: CGFloat = 2
    static let pairGap: CGFloat = 12

    /// The symbol of the title line: the branch symbol, so that the branch
    /// line under it needs none and has the full width of the card.
    static let symbol = "arrow.triangle.branch"

    /// The branch, or the commit of a detached HEAD.
    static func branchText(_ status: GitStatus) -> String {
        if let branch = status.branch { return branch }
        if let commit = status.detachedAt { return String(
            localized: "Detached at \(commit)",
            comment: "Git card: a detached HEAD at a commit"
        ) }
        return String(localized: "No branch", comment: "Git card: a repository with no branch")
    }

    /// The accessibility label: the branch, ahead, behind and the number of
    /// changed files.
    static func accessibilityLabel(_ status: GitStatus) -> String {
        let (branch, ahead, behind, changed) = (branchText(status), status.ahead, status.behind, status.changedPaths.count)
        guard status.upstream != nil else {
            return String(
                localized: "Branch \(branch), no upstream branch, changed files: \(changed)",
                comment: "Git card: the accessibility label of a branch with no upstream branch"
            )
        }
        return String(
            localized: "Branch \(branch), \(ahead) ahead, \(behind) behind, changed files: \(changed)",
            comment: "Git card: the accessibility label"
        )
    }
}

/// The Git state of a project, as the card shows it: three lines, each
/// short, so that a small card shows them whole (`GitCardTests`). The
/// branch line has no symbol: the title line has it, so the branch has the
/// full width of the card (UI review 1204 saw `feature/checkout` cut).
struct GitCardStatusView: View {
    let status: GitStatus

    var body: some View {
        // The rows of an extension card: each line has the insets of a row
        // (`ExtensionCardRow.insets`) and the lines touch, so the lines of
        // the Git card and of an extension card beside it are level (UI
        // review 1216).
        VStack(alignment: .leading, spacing: 0) {
            // The font of an extension card's row, so that a short branch
            // name fits a small card (UI review 1204).
            Text(verbatim: GitCardContent.branchText(status))
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(ExtensionCardRow.insets)
            Group {
                counts
                files
            }
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(ExtensionCardRow.insets)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: GitCardContent.accessibilityLabel(status)))
    }

    /// Ahead and behind of the upstream branch.
    @ViewBuilder
    private var counts: some View {
        if status.upstream == nil {
            Text("No upstream", comment: "Git card: the branch has no upstream branch (keep it short)")
        } else {
            // Each arrow close to its number, and a wider space between
            // the two pairs, so that it reads "3 ahead, 1 behind" (UI
            // review 1230). 3-digit counts fit a small card (`GitCardTests`).
            HStack(spacing: GitCardContent.pairGap) {
                count(status.ahead, symbol: "arrow.up")
                count(status.behind, symbol: "arrow.down")
            }
            .monospacedDigit()
        }
    }

    private func count(_ value: Int, symbol: String) -> some View {
        HStack(spacing: GitCardContent.arrowGap) {
            Image(systemName: symbol)
            Text(verbatim: "\(value)")
        }
    }

    @ViewBuilder
    private var files: some View {
        let count = status.changedPaths.count
        if count == 0 {
            Text("No changes", comment: "Git card: a clean working tree (keep it short)")
        } else {
            Text("\(count) changed", comment: "Git card: the count of changed files (keep it short)")
        }
    }
}

/// Why the card has no Git state: one short line in the secondary color,
/// which reads in light mode too (UI review 1167). Its help text is the
/// whole reason, with the host name of a remote project (UI review 1172).
struct GitCardReasonView: View {
    let reason: GitCardReader.Unavailable

    var body: some View {
        CardReasonView(line: reason.line, text: reason.text)
    }
}

/// One short line with the reason why a card has nothing to show (the Git,
/// Disk and Ports cards), and the whole reason as its help text.
struct CardReasonView: View {
    let line: String
    let text: String

    static var notAvailable: String {
        String(localized: "Not available", comment: "Disk and Ports cards: the card has nothing to show here (keep it short)")
    }

    var body: some View {
        Text(verbatim: line)
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .appKitHelp(verbatim: text)
            .accessibilityLabel(Text(verbatim: text))
            .padding(ExtensionCardRow.insets)
    }
}

/// The reads of one Git card. One read at a time: a change in the git dir
/// replaces the read that waits, which debounces a burst (a rebase writes
/// hundreds of times).
@MainActor @Observable
final class GitCardReader {
    enum State: Equatable {
        /// No read answered yet.
        case reading
        case status(GitStatus)
        case unavailable(Unavailable)
    }

    /// Why the card has no Git state: a short line (`line`), and the whole
    /// reason (`text`) as its help text.
    enum Unavailable: Equatable {
        case noFolder
        case noRepository(remote: Bool)
        case noServer(host: String)

        /// The line on the card: short, so that it fits one line of a small
        /// card (UI review 1167). It has no host name, because a long name
        /// was cut (UI review 1172): `text` names the host.
        var line: String {
            switch self {
            case .noFolder:
                String(
                    localized: "No folder",
                    comment: "Git and Disk cards: a project with no folder, such as Scratch Tabs (keep it short)"
                )
            case .noRepository:
                String(localized: "No Git repository", comment: "Git card: the folder is not in a Git repository (keep it short)")
            case .noServer:
                String(
                    localized: "No server",
                    comment: "Git and Disk cards: no Macterm server answers on the host (short; the help text names the host)"
                )
            }
        }

        var text: String {
            switch self {
            case .noFolder:
                String(
                    localized: "This project has no folder.",
                    comment: "Git and Disk cards: a project with no folder, such as Scratch Tabs"
                )
            case .noRepository(remote: false):
                String(localized: "This folder is not in a Git repository, or Git is not installed.")
            case .noRepository(remote: true):
                String(localized: "This folder is not in a Git repository, or Git is not installed on the host.")
            case let .noServer(host):
                String(
                    localized: "No connection to a Macterm server on \(host).",
                    comment: "Git and Disk cards: Macterm cannot read on the host of a remote project"
                )
            }
        }
    }

    private(set) var state = State.reading
    @ObservationIgnored private var pendingRead: Task<Void, Never>?
    /// The project path of the last `run`, and a count of the runs: a run
    /// that ends after the next one started leaves that run's read alone.
    @ObservationIgnored private var path: String?
    @ObservationIgnored private var runs = 0
    @ObservationIgnored private var gate: @MainActor () -> Bool = { false }
    @ObservationIgnored private var wasVisible = false

    /// Reads while `isVisible` is true: at once, again each time that it
    /// becomes true after a time when it was false, and after a change in
    /// the git dir of a local project. A card with no server for its host
    /// also reads again each time that the gate opens. It waits for the
    /// notifications of the gate (`CardRunGate.openingNotifications`, and the
    /// end of Macterm's activation), never on a timer. It ends with the
    /// caller's task.
    func run(for project: Project, isVisible: @escaping @MainActor () -> Bool) async {
        runs += 1
        let run = runs
        if path != project.path { state = .reading }
        path = project.path
        let parsed = ProjectPath.parse(project.path)
        var watcher: GitDirectoryWatcher?
        if case let .local(root)? = parsed {
            watcher = GitDirectoryWatcher(projectRoot: ProjectPath.canonicalLocal(root)) { [weak self] in
                guard isVisible() else { return }
                self?.read(parsed, after: ProjectMemory.gitReadAfterDirectoryChange)
            }
        }
        gate = isVisible
        wasVisible = isVisible()
        if wasVisible { read(parsed) }
        let names = CardRunGate.openingNotifications + [NSApplication.didResignActiveNotification]
        let observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.gateChanged(parsed) }
            }
        }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3600))
        }
        observers.forEach(NotificationCenter.default.removeObserver)
        if run == runs { pendingRead?.cancel() }
        withExtendedLifetime(watcher) {}
    }

    /// A notification of the gate: read when it opened, and again while the
    /// host had no server.
    private func gateChanged(_ path: ProjectPath?) {
        let visible = gate()
        let retries = if case .unavailable(.noServer) = state { true } else { false }
        if visible, !wasVisible || retries { read(path) }
        wasVisible = visible
    }

    private func read(_ path: ProjectPath?, after delay: Duration = .zero) {
        pendingRead?.cancel()
        pendingRead = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            let answer = await Self.read(path)
            guard !Task.isCancelled, let self else { return }
            state = Self.next(after: state, answer: answer)
        }
    }

    /// What one read found.
    enum Answer: Equatable {
        case state(State)
        /// No server answered for the host of a remote project.
        case unreachable(host: String)
    }

    /// The state after a read. A host that no server answers for keeps the
    /// last Git state, so that a flaky link does not blank the card, as in
    /// Project Insights. With no Git state, the card says why.
    static func next(after state: State, answer: Answer) -> State {
        switch answer {
        case let .state(next):
            return next
        case let .unreachable(host):
            if case .status = state { return state }
            return .unavailable(.noServer(host: host))
        }
    }

    private static func read(_ path: ProjectPath?) async -> Answer {
        guard let path else { return .state(.unavailable(.noFolder)) }
        switch path {
        case let .local(root):
            return await .state(ProjectGit.status(at: root).map(State.status) ?? .unavailable(.noRepository(remote: false)))
        case let .remote(_, host, _):
            switch await ProjectGit.remoteStatus(path) {
            case let .read(status?): return .state(.status(status))
            case .read(nil): return .state(.unavailable(.noRepository(remote: true)))
            case .unreachable: return .unreachable(host: host)
            }
        }
    }
}
