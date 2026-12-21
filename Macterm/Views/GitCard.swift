import SwiftUI

/// The Git card of the project screen (design 021 §4, issue 1074): the
/// branch, ahead and behind, and the changed files. A small card shows the
/// branch, ahead and behind, and the count of changed files. A medium card
/// adds the first changed files that fit, and a large card shows up to
/// `GitCardContent.largeFileLimit`. A last line counts the files that do
/// not show. Stacked at the full width, a small card shows what a medium
/// one does.
///
/// It reads `ProjectGit` itself, not `ProjectMemory`: it needs no Project
/// Insights and no Apple Intelligence, and its reads start no summary.
/// It reads only while its screen is visible (`CardRunGate`):
/// when it shows, when the screen becomes visible again, and for a local
/// project when its git dir changes (`GitDirectoryWatcher`). It has no
/// timer and no click action. A folder that is not a repository, a project
/// with no folder and a host that no server answers for show one quiet
/// line with the reason. The card never hides.
struct GitCard: View {
    let project: Project
    let size: CardSize
    let onLattice: Bool

    @Environment(AppState.self)
    private var appState
    @Environment(WindowState.self)
    private var windowState: WindowState?
    @State
    private var reader = GitCardReader()

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 4)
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
            GitCardStatusView(status: status, fileLimit: GitCardContent.fileLimit(size: size, onLattice: onLattice))
        case let .unavailable(reason):
            Text(verbatim: reason.text)
                .font(.callout)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// What the Git card shows. Pure, so that tests check the sizes and the
/// texts with no view.
enum GitCardContent {
    /// The most changed files that a large card shows.
    static let largeFileLimit = 10

    /// The most changed files that a card of `size` shows: none on a small
    /// card, as many as fit on a medium one (nil), and up to
    /// `largeFileLimit` on a large one. Stacked at the full width, a small
    /// card shows what a medium one does.
    static func fileLimit(size: CardSize, onLattice: Bool) -> Int? {
        switch size {
        case .small: onLattice ? 0 : nil
        case .medium,
             .wide: nil
        case .large: largeFileLimit
        }
    }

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

/// The Git state of a project, as the card shows it.
struct GitCardStatusView: View {
    let status: GitStatus
    /// `GitCardContent.fileLimit`: nil shows as many as fit.
    let fileLimit: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: ExtensionCardMetrics.titleGap) {
            Label {
                Text(verbatim: GitCardContent.branchText(status))
                    .lineLimit(1)
                    .truncationMode(.middle)
            } icon: {
                Image(systemName: "arrow.triangle.branch")
                    .foregroundStyle(.secondary)
            }
            .font(.headline)
            counts
            files
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: GitCardContent.accessibilityLabel(status)))
    }

    /// Ahead and behind of the upstream branch.
    @ViewBuilder
    private var counts: some View {
        if status.upstream == nil {
            Text("No upstream branch", comment: "Git card: the branch has no upstream branch")
                .foregroundStyle(.tertiary)
        } else {
            HStack(spacing: 12) {
                Label { Text(verbatim: "\(status.ahead)") } icon: { Image(systemName: "arrow.up") }
                Label { Text(verbatim: "\(status.behind)") } icon: { Image(systemName: "arrow.down") }
            }
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var files: some View {
        let paths = status.changedPaths
        if paths.isEmpty {
            Text("No changed files", comment: "Git card: a clean working tree")
                .foregroundStyle(.tertiary)
        } else if fileLimit == 0 {
            Text("Changed files: \(paths.count)", comment: "Git card: the count of changed files")
                .foregroundStyle(.secondary)
        } else {
            // A medium card holds fewer files than a large one, so the large
            // limit also bounds the lists that `ViewThatFits` makes.
            let most = min(paths.count, fileLimit ?? GitCardContent.largeFileLimit)
            // The longest list that fits (`ViewThatFits`), as the rows of an
            // extension card.
            ViewThatFits(in: .vertical) {
                ForEach(Array(stride(from: most, through: 0, by: -1)), id: \.self) { count in
                    list(paths, count: count)
                }
            }
        }
    }

    /// The first `count` paths, then the count of the rest.
    private func list(_ paths: [String], count: Int) -> some View {
        VStack(alignment: .leading, spacing: ExtensionCardMetrics.subtitleGap) {
            ForEach(Array(paths.prefix(count).enumerated()), id: \.offset) { _, path in
                Text(verbatim: path)
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if paths.count > count {
                Text("\(paths.count - count) more", comment: "Git card: the count of changed files that do not show")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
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

    /// Why the card has no Git state. Each case is one quiet line.
    enum Unavailable: Equatable {
        case noFolder
        case noRepository(remote: Bool)
        case noServer(host: String)

        var text: String {
            switch self {
            case .noFolder:
                String(localized: "This project has no folder.", comment: "Git card: a project with no folder, such as Scratch Tabs")
            case .noRepository(remote: false):
                String(localized: "This folder is not in a Git repository, or Git is not installed.")
            case .noRepository(remote: true):
                String(localized: "This folder is not in a Git repository, or Git is not installed on the host.")
            case let .noServer(host):
                String(
                    localized: "No connection to a Macterm server on \(host).",
                    comment: "Git card: Macterm cannot read Git on the host of a remote project"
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
