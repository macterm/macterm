import Foundation

/// An alternate screen of the command palette: one search over one kind of
/// thing, entered from a root item or straight from its `AppCommand`. The
/// screens showing form a stack (`WindowState.paletteStack`), drawn as a
/// row of pills above the input — one per frame, the current one last —
/// so a screen can open another and the way back stays visible. Backspace
/// on an empty query or Escape pop one frame; clicking a pill pops back to
/// it; running an item closes the palette as usual.
///
/// A new built-in scope is a case here, with its pill, plus a class
/// conforming to `PaletteScope` in `Palette/Scopes/`; an `AppCommand` opens
/// it by returning the case from `paletteScope`, which is what turns its
/// palette row into a way in rather than a command. Built-in scopes are
/// Swift because their listings are in-process reads (the keychain, the
/// project's tree) that a shell command could only approximate
/// slowly or not at all.
/// A custom palette (`CustomPaletteFile`, a YAML file of nodes) is the one
/// `.custom` case, its screens told apart by `CustomPaletteTarget`. A screen
/// that asks for a value is the one `.input` case (`InputPaletteScope`).
enum PaletteScopeID: Hashable {
    case passwords
    case files
    /// New Remote Project, step 1: the hosts of the ssh config
    /// (`RemoteHostsPaletteScope`). The step of a command of the Projects
    /// category, so it is not in `builtIn`.
    case remoteHosts
    /// A screen of a custom palette (`CustomPaletteFile`): its file, node,
    /// the values exported above it and the pill naming it.
    case custom(CustomPaletteTarget)
    /// A screen that asks for one value (`PaletteInput`).
    case input(PaletteInput)
    /// The projects that these nodes, projects or tabs, can move to
    /// (`MoveToProjectPaletteScope`). The nodes are the selected rows, so
    /// the pill counts them as the row's title does.
    case moveToProject([SidebarItem])

    /// The screens Macterm ships.
    static let builtIn: [PaletteScopeID] = [.passwords, .files]

    /// What the scope's pill says and shows — also the icon of the row that
    /// opens it, so the row reads as a place to go rather than a thing to do.
    var pill: PalettePill {
        switch self {
        case .passwords: PalettePill(title: AppCommand.passwordManager.title, icon: "key.fill")
        case .files: PalettePill(title: AppCommand.files.title, icon: "doc.text.magnifyingglass")
        case .remoteHosts: PalettePill(title: AppCommand.newRemoteProject.title, icon: RemoteHostsPaletteScope.icon)
        case let .custom(target): target.pill
        case let .input(input): input.pill
        case let .moveToProject(items): PalettePill(title: AppCommand.moveToProjectTitle(for: items), icon: "folder")
        }
    }

    /// What the screen is for, starting with a verb, never what picking a
    /// row does (a screen's rows can do more than one thing): the subtitle
    /// of the palette row that opens it, and its line in Settings →
    /// Palettes.
    var summary: String {
        switch self {
        case .passwords: String(localized: "Manage passwords")
        case .files: String(localized: "Browse files and folders in this project")
        case .remoteHosts: String(localized: "Add a folder on an ssh host as a project")
        case .custom,
             .moveToProject: ""
        case let .input(input): input.summary
        }
    }

    /// The command that opens a built-in screen — its title, chord and menu
    /// item. A custom palette has none: its chord is `PaletteHotkeys`'.
    var command: AppCommand? {
        switch self {
        case .passwords: .passwordManager
        case .files: .files
        case .remoteHosts: .newRemoteProject
        case .custom,
             .input: nil
        case let .moveToProject(items): Self.moveCommand(for: items)
        }
    }

    /// The command of the Move to Project screen for `items`: Move Project
    /// into Project for projects only, else Move Tab to Project.
    private static func moveCommand(for items: [SidebarItem]) -> AppCommand {
        items.contains(where: \.isTab) ? .moveToProject : .moveProjectToProject
    }

    /// Whether a close keeps this screen for the next open
    /// (`WindowState.keepPaletteForNextOpen`). An input screen (a rename, a
    /// folder, a pending value) and a move of rows are about a tab, a pane
    /// or a set of rows that can be gone by then, so they fail closed.
    var keepsAcrossClose: Bool {
        switch self {
        case .passwords,
             .files,
             .remoteHosts,
             .custom: true
        case .input,
             .moveToProject: false
        }
    }

    @MainActor
    func makeScope() -> any PaletteScope {
        switch self {
        case .passwords: PasswordPaletteScope()
        case .files: FilesPaletteScope()
        case .remoteHosts: RemoteHostsPaletteScope()
        case let .custom(target): CustomPaletteScope(target: target)
        case let .input(input): InputPaletteScope(input: input)
        case let .moveToProject(items): MoveToProjectPaletteScope(items: items)
        }
    }
}

/// A pill in the breadcrumb above the input: a frame's name and glyph. An
/// input screen's pill has no glyph (`PaletteInput.pill`).
struct PalettePill: Hashable {
    let title: String
    let icon: PaletteIcon?

    init(title: String, icon: PaletteIcon? = nil) {
        self.title = title
        self.icon = icon
    }
}

/// A listing in flight: what the scope is waiting on, shown with a spinner
/// in the results while the screen has no rows yet, and in the input's
/// trailing edge while it refreshes rows already up.
struct PaletteLoading: Equatable {
    let message: String
    /// The names of the project that the Files screen indexes, or nil. The
    /// notice then draws the message with a chevron between the names
    /// (`ProjectPathText`); `message` keeps the plain form.
    var indexedProject: [String]?

    /// The message of the Files screen while it indexes the project of
    /// `names`.
    static func indexing(_ names: [String]) -> PaletteLoading {
        PaletteLoading(
            message: String(localized: "Indexing \(Project.displayPathText(names))…"),
            indexedProject: names
        )
    }
}

/// A listing that failed — a command not found, exiting non-zero, or
/// printing something that isn't the shape asked for. Shown as the
/// palette's one notice, centered, above any rows an earlier listing left,
/// with Retry (`PaletteScope.retry`, also ⌘R). `detail` is the reason as the
/// user can act on it: the command's stderr, or where the output stopped
/// parsing.
///
/// A failure that is not `retryable` is a refusal: an input screen's value
/// that is not allowed (`InputPaletteScope`). It shows as the same notice,
/// with no Retry, because the user acts on it by changing the text.
struct PaletteFailure: Error, Equatable {
    let title: String
    let detail: String?
    let retryable: Bool

    init(title: String, detail: String? = nil, retryable: Bool = true) {
        self.title = title
        self.detail = detail
        self.retryable = retryable
    }
}

/// One screen's logic. A scope is a class so a frame can keep it for as
/// long as it is on the stack: a scope whose listing takes time (a command's
/// output) loads it once in `activate`, reports `loading` meanwhile, caches
/// the rows and filters them per keystroke in `sections` — a custom
/// palette's listing, and Files' index of the project. Passwords reads
/// live, in-process state and needs none of that.
@MainActor
protocol PaletteScope: AnyObject {
    var placeholder: String { get }
    /// The text of the field when the screen comes to the top of the
    /// stack: empty for a search, the value for an input screen.
    var initialQuery: String { get }
    /// Every section for `query`, in display order. Unlike the root's merged
    /// search, a scope keeps its own sections while searching — its
    /// matches, then whatever it offers to do with the text typed.
    func sections(for query: PaletteQuery, context: PaletteContext) -> [PaletteSection]

    /// A listing in flight, nil when nothing is. Read after every
    /// `onChange` the scope reports and on every `sections` call.
    var loading: PaletteLoading? { get }
    /// The last listing's failure, nil when it succeeded or none has run.
    /// Cleared when a retry starts.
    var failure: PaletteFailure? { get }
    /// Run the listing again after a failure — the failure row's button and
    /// ⌘R. Nothing for a scope that never fails.
    func retry()
    /// The frame has become the screen showing. Start any listing here and
    /// call `onChange` (on the main actor) whenever `loading` or what
    /// `sections` would return has changed, so the palette redraws. Called
    /// again whenever the frame becomes the top of the stack, so it must be
    /// idempotent — a listing already loaded or in flight is left alone.
    func activate(context: PaletteContext, onChange: @escaping @MainActor () -> Void)
    /// The frame has left the stack: cancel anything in flight.
    func deactivate()
}

extension PaletteScope {
    var initialQuery: String { "" }
    var loading: PaletteLoading? { nil }
    var failure: PaletteFailure? { nil }
    func retry() {}
    func activate(context _: PaletteContext, onChange _: @escaping @MainActor () -> Void) {}
    func deactivate() {}
}

/// A screen on the palette's stack: which scope, the pill naming it, and
/// the scope instance that lives as long as the frame does. Two frames of
/// one scope can be on the stack at once (a nested palette entered through
/// two selections), so identity is the frame's own token, not the scope.
@MainActor
struct PaletteFrame: Equatable, Identifiable {
    let id = UUID()
    let scopeID: PaletteScopeID
    let pill: PalettePill
    let scope: any PaletteScope

    /// A frame for `scopeID`, named by its own pill unless `pill` says
    /// otherwise — a nested screen is named by the row that opened it.
    /// `scope` stands in for the one `scopeID` would make (tests).
    init(_ scopeID: PaletteScopeID, pill: PalettePill? = nil, scope: (any PaletteScope)? = nil) {
        self.scopeID = scopeID
        self.pill = pill ?? scopeID.pill
        self.scope = scope ?? scopeID.makeScope()
    }

    nonisolated static func == (lhs: PaletteFrame, rhs: PaletteFrame) -> Bool {
        lhs.id == rhs.id
    }
}
