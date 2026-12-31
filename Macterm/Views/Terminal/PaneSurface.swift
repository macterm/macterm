import AppKit
import CoreGraphics
import Foundation

/// One host's view of one pane: what it shows (`content`, a terminal or a
/// Markdown document) and the state of that host's client of the session.
///
/// The `Pane` is the record: its identity, its session and the runtime state
/// that the session's output decides (titles, foreground, run state, bells).
/// A pane has one surface for each host that draws it, so two windows on one
/// tab show the same pane ids and each has its own view and its own client on
/// the session.
///
/// `SurfaceRegistry` owns the surfaces, keyed by their host and the pane id.
/// The pane holds no view. A surface starts in the incubator; the first host
/// that draws the pane takes it (`SurfaceRegistry.surface(for:in:)`).
@MainActor @Observable
final class PaneSurface: Identifiable {
    let id = UUID()
    @ObservationIgnored
    unowned let pane: Pane
    /// What draws this surface. `.incubator` until a host takes it.
    @ObservationIgnored
    fileprivate(set) var host: SurfaceHost

    /// The window that draws this surface; nil for every other host.
    var windowID: UUID? { host.windowID }

    /// What the pane shows in this host, by its kind. Made with the surface:
    /// a pane never changes from one kind to the other (`Pane.Content`).
    enum Kind {
        case terminal(TerminalContent)
        case document(DocumentContent)
    }

    let kind: Kind

    /// What the pane shows in this host, through the interface that every
    /// host feature uses (previews, the incubator, focus, teardown).
    var content: any PaneContent {
        switch kind {
        case let .terminal(terminal): terminal
        case let .document(document): document
        }
    }

    /// The terminal of a pane with a session; nil for a document.
    var terminal: TerminalContent? {
        if case let .terminal(terminal) = kind { terminal } else { nil }
    }

    /// The document of a pane that shows a Markdown file; nil for a terminal.
    var document: DocumentContent? {
        if case let .document(document) = kind { document } else { nil }
    }

    /// The view of what the pane shows in this host. Nil before the first
    /// draw and after `destroy`.
    var contentView: NSView? { content.view }

    /// Temporary full-pane fill used when a TUI owns this leaf's background in
    /// a split. It has the window opacity when the program only reported its
    /// color (`AdaptiveTerminalChrome.presentation`). Presentation only, never persisted, and a CGColor so the model
    /// stays independent of AppKit and SwiftUI.
    var adaptiveBackgroundColor: CGColor?
    /// The background of the program in the pane, with no transparency. Unlike
    /// `adaptiveBackgroundColor`, it is there also when the program paints at
    /// the window opacity and the pane gets no fill. The dim of an unfocused
    /// split fades toward it. Nil with adaptive background off.
    var programBackgroundColor: CGColor?
    /// What the session's last `lead` message said about this surface's
    /// client: true when its size is the pty's. Nil until the session says,
    /// and again after the channel ended. The session decides leadership
    /// (design 004 §5); the app only reads it.
    private(set) var lead: Bool?

    /// Whether this surface's client drives its session's pty size. Only an
    /// explicit false blurs: a client that the session has not answered yet
    /// counts as the leader, so a new pane never blurs before its attach.
    var isLeader: Bool { lead != false }

    /// A claim went out and the session has not answered since. Stops the
    /// repeated focus reports of one click from sending a claim each.
    @ObservationIgnored
    var claimSent = false

    /// The session's `lead` message for this surface's client, or nil when
    /// the channel ended. The first answer after an attach, and every true,
    /// let the key window claim again (`.terminalSessionLead`): a claim that
    /// went out while the channel was down is lost.
    func receiveLead(_ leader: Bool?) {
        let first = lead == nil
        lead = leader
        claimSent = false
        if let leader, leader || first {
            NotificationCenter.default.post(name: .terminalSessionLead, object: id)
        }
    }

    fileprivate init(pane: Pane, host: SurfaceHost) {
        self.pane = pane
        self.host = host
        kind = pane.sessionName == nil ? .document(DocumentContent(pane: pane)) : .terminal(TerminalContent(pane: pane))
        switch kind {
        case let .terminal(terminal): terminal.surface = self
        case let .document(document): document.surface = self
        }
    }

    /// How far below the top of the pane its scroll bar starts: under the
    /// pills (`PanePillRow`), 0 with none. AppKit adds the height of a find
    /// bar. Only the scroll bar moves, not the terminal or the document.
    @ObservationIgnored
    var scrollerTopInset: CGFloat = 0 {
        didSet {
            guard scrollerTopInset != oldValue else { return }
            terminal?.scrollView?.scrollerInsets.top = scrollerTopInset
            document?.markdownView?.scrollerTopInset = scrollerTopInset
        }
    }

    /// The surface's last frame, taken as it was torn down, for the animated
    /// split layout to slide out in its place (`AnimatedSplitView` ghosts).
    /// Only the model can take it: by the time SwiftUI sees the pane leave the
    /// tree the view is gone. Captured only while `Preferences.animatedSplits`
    /// is on, so the default path pays nothing. Set with a nil image when the
    /// surface never drew, which still marks the pane as closed rather than
    /// merely moved to another tab.
    @ObservationIgnored
    private(set) var closingSnapshot: PanePreview?
    /// The translucent fill that the pane had behind `closingSnapshot`: the
    /// color of a program that painted no cell with it. The picture has no
    /// fill, so without this one the closing pane loses that color.
    @ObservationIgnored
    private(set) var closingFill: CGColor?

    /// Take `closingSnapshot` now, for a pane that leaves the tree whose
    /// surface is torn down later. `destroy` calls it too.
    func captureClosingSnapshot() {
        if Preferences.shared.animatedSplits, closingSnapshot == nil, contentView != nil {
            closingSnapshot = PanePreviewCapture.capture(self, longEdge: nil, fillsBackground: false)
            closingFill = adaptiveBackgroundColor.flatMap { $0.alpha < 0.999 ? $0 : nil }
        }
    }

    /// How long a destroyed surface keeps `closingSnapshot`. The layout reads
    /// it in the SwiftUI update that follows the close, and the ghost then
    /// holds its own reference for the slide. The time is only a margin for
    /// that one update.
    static let closingSnapshotLifetime: TimeInterval = 2

    /// Drop `closingSnapshot`. The snapshot is a copy of the whole frame (68 MB
    /// for a full-screen pane on a 6K display). The registry keeps a
    /// destroyed surface until its next prune, which can be much later, so
    /// `SurfaceRegistry.destroySurfaces` calls this after
    /// `closingSnapshotLifetime`.
    func releaseClosingSnapshot() {
        closingSnapshot = nil
    }

    /// True after `destroy`. A destroyed surface never gets a view again.
    ///
    /// SwiftUI updates the leaf of a pane one more time after the pane left
    /// the tree. If that update made a new view, the callbacks of the view
    /// (`TerminalSurface.configure`) would hold the pane, and the registry
    /// holds the surface that holds the view. The pane, the surface and its
    /// full-frame `closingSnapshot` then stayed in memory until the app quit.
    /// The content reads this flag and makes nothing.
    @ObservationIgnored
    private(set) var isDestroyed = false

    /// Tear down the content and the state of this host's client of the
    /// session. Safe to call more than once.
    func destroy() {
        captureClosingSnapshot()
        isDestroyed = true
        lead = nil
        claimSent = false
        content.destroy()
    }
}

/// What draws a surface. A pane has at most one surface for each host.
enum SurfaceHost: Hashable {
    /// A main window, by its `WindowState.id`.
    case window(UUID)
    /// No host yet: the hidden incubator window, the CLI and the other callers
    /// with no view of their own. The first host that draws the pane takes
    /// this surface.
    case incubator
    /// The quick terminal's panel.
    case quickTerminal
    /// A desktop widget's panel, by the widget's id.
    case widget(UUID)

    var windowID: UUID? {
        if case let .window(id) = self { return id }
        return nil
    }
}

/// The surfaces of every pane, keyed by host and pane id (design 010 §5).
///
/// The pane is the model record and holds no view. Everything that makes,
/// finds or destroys a libghostty view goes through here, so the record can
/// become a value after the model cut-over.
///
/// Each pane's list is in the order that its surfaces came, and is never
/// empty once asked for. The first one is the feed: its callbacks count
/// titles, runs, bells and notifications for the pane, and its exit ends the
/// pane.
@MainActor
final class SurfaceRegistry {
    static let shared = SurfaceRegistry()

    private struct Entry {
        weak var pane: Pane?
        var surfaces: [PaneSurface] = []
        /// The pane has built a view. `Pane.start` is a first-spawn input
        /// (`PaneStartCommand`): a later build — a reconnect, a second
        /// window — attaches an EXISTING session, so the command would run a
        /// second time.
        var hasBuiltView = false
    }

    private var entries: [UUID: Entry] = [:]

    /// The surfaces of `pane`, the feed first. Makes the incubator surface
    /// when the pane has none, so the list is never empty. Makes no view.
    func surfaces(of pane: Pane) -> [PaneSurface] {
        if let existing = entries[pane.id]?.surfaces, !existing.isEmpty { return existing }
        pruneReleasedPanes()
        let first = PaneSurface(pane: pane, host: .incubator)
        entries[pane.id] = Entry(pane: pane, surfaces: [first])
        return [first]
    }

    /// The surface that `host` draws `pane` with. The incubator gets the feed
    /// surface. Any other host first takes the surface that no host has (the
    /// incubator's, the CLI's), else gets a surface of its own, which is a
    /// second client of the same session.
    ///
    /// Makes only the model object. No view and no client exist until the
    /// content's `ensureView`, so a body may call it.
    func surface(for pane: Pane, in host: SurfaceHost) -> PaneSurface {
        let all = surfaces(of: pane)
        if host == .incubator { return all[0] }
        if let existing = all.first(where: { $0.host == host }) { return existing }
        if let free = all.first(where: { $0.host == .incubator }) {
            free.host = host
            return free
        }
        let surface = PaneSurface(pane: pane, host: host)
        entries[pane.id]?.surfaces.append(surface)
        return surface
    }

    /// True when `view` is the view of a pane, or is in it. Makes nothing.
    func isInPane(_ view: NSView) -> Bool {
        entries.values.contains { entry in
            entry.surfaces.contains { surface in surface.contentView.map { view.isDescendant(of: $0) } ?? false }
        }
    }

    /// The surfaces of `pane` that exist now, the feed first. Makes nothing.
    func existingSurfaces(of pane: Pane) -> [PaneSurface] {
        entries[pane.id]?.surfaces ?? []
    }

    /// The surface of `host`, if the pane has one. Makes nothing.
    func existingSurface(for pane: Pane, in host: SurfaceHost) -> PaneSurface? {
        guard let all = entries[pane.id]?.surfaces else { return nil }
        if host == .incubator { return all.first }
        return all.first { $0.host == host }
    }

    /// The surface for the callers with no host in hand (the CLI, intents,
    /// persistence and previews): the one that runs the pane's plain ssh
    /// shell, because only it has the shell's screen and keys
    /// (`Pane.plainShellSurfaceID`); else the one in the key window, else
    /// one in a visible window, else the first that has a view, else the
    /// first.
    func preferredSurface(of pane: Pane) -> PaneSurface {
        let all = surfaces(of: pane)
        let live = all.filter { $0.contentView != nil }
        if let owner = pane.plainShellSurfaceID, let surface = all.first(where: { $0.id == owner }) {
            return surface
        }
        return live.first { $0.contentView?.window?.isKeyWindow == true }
            ?? live.first { $0.contentView?.window?.isVisible == true }
            ?? live.first
            ?? all[0]
    }

    /// The preferred surface's terminal view, if it has one. Nil for a pane
    /// that shows a document. Makes nothing.
    func view(of pane: Pane) -> GhosttyTerminalNSView? {
        guard entries[pane.id] != nil else { return nil }
        return preferredSurface(of: pane).terminal?.nsView
    }

    /// The content of the preferred surface when its picture is zoomed, of
    /// either kind. Makes nothing.
    func zoomedContent(of pane: Pane) -> PaneContent? {
        guard entries[pane.id] != nil else { return nil }
        let content = preferredSurface(of: pane).content
        return content.isZoomed ? content : nil
    }

    /// The preferred surface's view of either kind (a terminal or a Markdown
    /// file). It makes no surface, as `view(of:)`.
    func contentView(of pane: Pane) -> NSView? {
        guard entries[pane.id] != nil else { return nil }
        return preferredSurface(of: pane).contentView
    }

    /// The preferred surface's terminal view, made if it has none. Only for a
    /// pane with a session.
    func ensureView(of pane: Pane) -> GhosttyTerminalNSView {
        guard let terminal = preferredSurface(of: pane).terminal else {
            preconditionFailure("ensureView(of:) needs a pane with a session")
        }
        return terminal.ensureNSView()
    }

    /// A new libghostty view for one of the pane's surfaces.
    func makeView(for pane: Pane) -> GhosttyTerminalNSView {
        _ = surfaces(of: pane)
        let hasBuilt = entries[pane.id]?.hasBuiltView ?? false
        // Every pane's shell learns its own restart-stable address so
        // `macterm` invoked inside it can self-target (`MACTERM_SESSION`).
        // Injected at spawn, which means a reattached shell keeps the
        // value from its original spawn — correct, because the session name
        // is persisted verbatim and survives restarts (pane UUIDs don't).
        // Our value wins over a layout-declared duplicate: this is identity,
        // not configuration.
        var mergedEnv = pane.env ?? [:]
        mergedEnv["MACTERM_SESSION"] = pane.sessionName
        let view = GhosttyTerminalNSView(
            paneID: pane.id,
            workingDirectory: pane.projectPath,
            sessionName: pane.sessionName ?? "",
            start: hasBuilt ? nil : pane.start,
            shell: pane.shell,
            env: mergedEnv,
            remoteSpec: pane.remoteSpec
        )
        entries[pane.id]?.hasBuiltView = true
        return view
    }

    /// Give up every surface of window `windowID`. A pane keeps its last
    /// surface, which goes back to the incubator, so a warm view survives a
    /// closed window.
    func releaseSurfaces(ofWindow windowID: UUID) {
        for entry in entries.values where entry.pane != nil {
            for surface in entry.surfaces where surface.host == .window(windowID) {
                if entries[surface.pane.id]?.surfaces.count == 1 {
                    surface.host = .incubator
                } else {
                    retire(surface)
                }
            }
        }
        pruneReleasedPanes()
    }

    /// Destroy and drop one surface while another remains. A client that goes
    /// ends only its own channel: the session is the pane's, never the
    /// surface's.
    func retire(_ surface: PaneSurface) {
        let pane = surface.pane
        guard var all = entries[pane.id]?.surfaces, all.count > 1,
              let index = all.firstIndex(where: { $0 === surface })
        else { return }
        surface.captureClosingSnapshot()
        all.remove(at: index)
        entries[pane.id]?.surfaces = all
        // Deferred: a retire can come from inside a SwiftUI update while the
        // view is still in a hierarchy.
        DispatchQueue.main.async { surface.destroy() }
    }

    /// Tear down every surface's view of `pane` and null out its callbacks.
    /// Call when the pane leaves the tree for good, or for a remote reconnect.
    /// Safe to call more than once. The surfaces stay, with no view.
    func destroySurfaces(of pane: Pane) {
        let all = entries[pane.id]?.surfaces ?? []
        pane.surfacesWillTearDown(hadView: all.contains { $0.terminal?.nsView != nil })
        for surface in all {
            surface.destroy()
        }
        pruneReleasedPanes()
        // The pane is usually still alive here, so the prune above keeps its
        // entry. Come back when the ghost has its snapshot: free the frame
        // copies and drop the entry of a pane that is gone.
        guard !all.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + PaneSurface.closingSnapshotLifetime) { [weak self] in
            for surface in all {
                surface.releaseClosingSnapshot()
            }
            self?.pruneReleasedPanes()
        }
    }

    /// Drop the entries of panes that are gone, with their surfaces and
    /// views. A pane that leaves the tree has its surfaces destroyed first;
    /// this frees what is left, so no view outlives its pane for long. Runs
    /// when an entry is made, and after each teardown and window release.
    private func pruneReleasedPanes() {
        let released = entries.filter { $0.value.pane == nil }
        guard !released.isEmpty else { return }
        for entry in released.values {
            entry.surfaces.forEach { $0.destroy() }
        }
        entries = entries.filter { $0.value.pane != nil }
    }
}

extension Pane {
    /// Whether closing this pane must be confirmed first because a foreground
    /// program is running. Every busy-close guard reads it, through
    /// `AppState.judgeClose` for a pane in a project. For a plain shell (a
    /// host with no server) under `confirm-close-surface = true`,
    /// `judgeClose` asks the host first, and the host's answer replaces it.
    ///
    /// The verdict itself is `ForegroundPolicy.needsConfirmClose` — a pure
    /// function over the pane's sample, so the local/remote asymmetry lives
    /// in exactly one tested place. This wrapper just feeds it the live
    /// surface signal. Nothing runs in a pane with no session, so it never
    /// asks, also for `always`.
    var needsConfirmClose: Bool {
        guard sessionName != nil else { return false }
        let view = SurfaceRegistry.shared.view(of: self)
        return ForegroundPolicy.needsConfirmClose(
            sample: foregroundSample,
            executionState: executionState,
            // The screen that a v1 client replays has no prompt marks, so
            // the surface would read an idle shell as busy.
            isRemote: isRemote || runsV1Session,
            confirmClose: GhosttyApp.shared.confirmCloseSurface,
            surfaceBusy: view.map { view in { view.needsConfirmQuit() } }
        )
    }

    /// Returns a local pane's cwd. Remote cwd values omit the host, so remote
    /// panes return nil.
    /// A pane that shows a local Markdown file gives the file's folder, so a
    /// split from it starts its shell beside the file (design/019 §2).
    func liveLocalWorkingDirectory() -> String? {
        guard !isRemote else { return nil }
        if markdownFile != nil {
            // What's New is in the app: a split from it starts where a new
            // tab of its project starts (home for the pinned project).
            guard !showsWhatsNew else { return nil }
            return localMarkdownURL.map { $0.deletingLastPathComponent().path(percentEncoded: false) }
                .map(ProjectPath.normalizedForStorage)
        }
        return SurfaceRegistry.shared.view(of: self)?.currentPwd
            ?? ProcessInspector.foregroundWorkingDirectory(forPane: self)
    }
}
