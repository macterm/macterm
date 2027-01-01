import AppKit
import SwiftUI

extension EnvironmentValues {
    /// What draws the panes below: a window, the quick terminal or a widget.
    @Entry var paneHost: SurfaceHost = .incubator
    /// The writer of the model whose panes are below: a divider drag sends
    /// its ratio through it (`split.ratio`).
    @Entry var modelWriter: ModelWriter?
}

struct TerminalPane: View {
    let pane: Pane
    /// This host's view of the pane: its own view and its own client of the
    /// session.
    let surface: PaneSurface
    /// The terminal of `surface`: its search, copy mode and read-only state.
    let terminal: TerminalContent
    let focused: Bool
    let isZoomed: Bool
    /// Dimmed because another pane drives this session's size (#345).
    var isNonLeaderMirror = false
    let onFocus: () -> Void
    let onProcessExit: () -> Void
    let onAdaptiveBackgroundChange: (CGColor?) -> Void
    let onSplitRequest: (SplitDirection, SplitPosition) -> Void
    let onZoomRequest: () -> Void
    @Environment(AppState.self)
    private var appState: AppState?
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    var body: some View {
        // A plain ssh shell (a host with no server) runs in one surface only,
        // and no window can take it. The other surfaces show a notice in
        // place of the terminal, from the first frame, also in the key
        // window.
        let plainShellElsewhere = pane.plainShellRunsElsewhere(than: surface.id)
        // The search bar sits above the terminal surface in a VStack, so showing
        // it pushes the terminal content down rather than overlaying it.
        VStack(spacing: 0) {
            if terminal.searchState.isVisible {
                TerminalSearchBar(
                    searchState: terminal.searchState,
                    onNavigateNext: { terminal.nsView?.navigateSearch(direction: .next) },
                    onNavigatePrevious: { terminal.nsView?.navigateSearch(direction: .previous) },
                    onClose: {
                        guard let view = terminal.nsView else { return }
                        view.endSearch()
                        // Return focus to the terminal so typing resumes without
                        // a click. Closing the search bar removes it from the
                        // VStack — a reshape — so route through FocusRestoration
                        // rather than a bare makeFirstResponder that races the
                        // NSView's window re-attachment.
                        FocusRestoration.restoreFocus(to: pane.id, finder: { pane }, in: view.window)
                    }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            TerminalSurface(
                pane: pane,
                surface: surface,
                terminal: terminal,
                focused: focused,
                isZoomed: isZoomed,
                isNonLeaderMirror: isNonLeaderMirror,
                // Read here (not just passed through) so the observation
                // dependency registers: an orphaned-with-no-host bump must
                // re-render this subtree — see TerminalContent.reattachTick.
                reattachTick: terminal.reattachTick,
                onFocus: onFocus,
                onProcessExit: onProcessExit,
                onAdaptiveBackgroundChange: onAdaptiveBackgroundChange,
                onSplitRequest: onSplitRequest,
                onZoomRequest: onZoomRequest
            )
            .opacity(plainShellElsewhere ? 0 : 1)
            .overlay {
                if plainShellElsewhere {
                    StandAsideNotice(
                        title: String(localized: "Showing in another window"),
                        detail: String(
                            localized: "The host has no Macterm server, so this shell runs in one window only.",
                            comment: "Under 'Showing in another window', in a pane whose ssh shell runs in another window"
                        )
                    )
                    .allowsHitTesting(false)
                }
            }
            // Overlays anchor to the surface, not the VStack, so the search
            // bar (above) never shifts them.
            .overlay(alignment: .bottomLeading) {
                if let url = terminal.hoverURL {
                    LinkHoverBanner(url: url)
                }
            }
            .overlay(alignment: .topTrailing) {
                // The pane's badges, one row in the trailing corner, in this
                // order from the left: Read-Only, Copy Mode, Outdated, Zoomed,
                // Reconnecting or Connection Lost, the lock, then the program
                // status. The Zoomed pill is here too, not on the tab: a
                // zoomed pane is the only pane on screen, and one row cannot
                // overlap itself.
                HStack(spacing: 6) {
                    // Read-Only pill: libghostty sends no input to the pty.
                    // A click turns read-only off.
                    if terminal.isReadOnly {
                        ModePill(
                            title: String(localized: "Read-Only"),
                            systemImage: "eye",
                            help: String(localized: "Turn off read-only")
                        ) { [weak terminal] in
                            terminal?.nsView?.sendBindingAction("toggle_readonly")
                        }
                    }
                    // Copy-mode pill: the pane's keys move the selection, not
                    // the shell. The Zoomed pill's chrome, since both are
                    // modes that one click leaves. Per pane, since the mode is.
                    // A change of the mode (Copy Mode to Visual) changes the
                    // title of the same pill, so an open pill changes its
                    // text and its width in place.
                    if let label = terminal.copyModeLabel {
                        ModePill(
                            title: label,
                            systemImage: "character.cursor.ibeam",
                            help: String(localized: "Leave copy mode"),
                            peeksOnChange: true
                        ) { [weak terminal] in
                            terminal?.nsView?.copyMode.exit()
                        }
                        .transition(.opacity)
                    }
                    // Outdated-session pill: the session runs older session
                    // code than the app, or runs from a file that an update
                    // deleted (`SessionBuild`), or is a v1 session that this
                    // launch keeps. A click restarts it, and asks first when a
                    // program runs.
                    if let appState, appState.showsOutdatedSessionBadge(pane) {
                        ModePill(
                            title: String(localized: "Outdated"),
                            systemImage: "arrow.triangle.2.circlepath",
                            help: appState.outdatedSessionHelp(pane)
                        ) { [weak appState, weak pane] in
                            guard let appState, let pane else { return }
                            appState.requestRestartSession(of: pane)
                        }
                    }
                    if isZoomed {
                        ZoomIndicator(onExit: onZoomRequest)
                            .transition(.opacity)
                    }
                    // A remote pane whose connection stopped or failed, whose
                    // roaming link is quiet, or whose first connect after a
                    // restart is slow: one badge
                    // for every reason, and a click does nothing. While a try
                    // runs it says so; the app tries again by itself, and a
                    // key connects at once.
                    if let badge = pane.remoteLinkBadge {
                        RemoteLinkPill(badge: badge)
                            .transition(.opacity)
                    }
                    // Secure-input badge: the OS is shielding keystrokes for
                    // this pane's password prompt (or the global toggle).
                    // Focus-scoped, so at most one pane shows it.
                    if focused, SecureInput.shared.enabled, GhosttyApp.shared.secureInputIndication {
                        SecureInputBadge()
                    }
                    // The status of the program in the pane, with the symbol
                    // of the tab's badge.
                    if let badge = pane.pillBadge {
                        ProgramStatusPill(badge: badge, status: pane.programStatus)
                            .transition(.opacity)
                    }
                }
                .modifier(PanePillRow(surface: surface))
                // The row's place in the corner animates too, so that no
                // badge jumps when the remote-link or copy-mode badge comes
                // or goes.
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .animation(reduceMotion ? nil : PaletteMotion.animation, value: pane.remoteLinkBadge)
                .animation(reduceMotion ? nil : PaletteMotion.animation, value: terminal.copyModeLabel)
                .animation(reduceMotion ? nil : PaletteMotion.animation, value: pane.pillBadge)
                // A new message or progress changes the width of the program
                // status pill, which always shows its title.
                .animation(reduceMotion ? nil : PaletteMotion.animation, value: pane.pillBadge.map {
                    ProgramStatusPill.title(badge: $0, status: pane.programStatus)
                })
            }
        }
        .background {
            if let color = surface.adaptiveBackgroundColor {
                Color(cgColor: color)
            }
        }
    }
}

/// Safari-style link preview shown while the mouse hovers an OSC 8 / detected
/// URL in the terminal (`GHOSTTY_ACTION_MOUSE_OVER_LINK`). Invisible and
/// bidirectional characters are spelled out (`UntrustedURL`), so an OSC 8
/// target can't show as something it isn't.
private struct LinkHoverBanner: View {
    let url: String

    var body: some View {
        Text(verbatim: UntrustedURL.escapingUnsafeCharacters(url))
            .font(.caption)
            .lineLimit(1)
            .truncationMode(.middle)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
            .frame(maxWidth: 480, alignment: .leading)
            .padding(6)
            .allowsHitTesting(false)
    }
}

/// The chrome and the place of the badge row of a pane, a terminal or a
/// document. The glass pills of one row share one `GlassEffectContainer`, so
/// that they sample what is behind them as one. The scroll bar of the pane
/// starts under the row, so the row covers no part of it.
struct PanePillRow: ViewModifier {
    /// The space from the row to each edge of the pane.
    static let edgePadding: CGFloat = 8
    /// The space from the row to the scroll bar under it.
    static let scrollerGap: CGFloat = 4

    /// How far below the top of the pane the scroll bar starts, for a row of
    /// this height. A row with no pill has no height, and the scroll bar then
    /// has the full height of the pane.
    static func scrollerInset(rowHeight: CGFloat) -> CGFloat {
        rowHeight > 0 ? edgePadding + rowHeight + scrollerGap : 0
    }

    /// The surface whose scroll bar is under the row.
    let surface: PaneSurface

    /// The height of a bar that the pane draws over its own top: the find bar
    /// of a document. The search bar of a terminal is not in the overlay of
    /// the row, so it needs none.
    var barHeight: CGFloat = 0

    func body(content: Content) -> some View {
        chrome(content)
            .onGeometryChange(for: Measure.self) { [id = surface.id] in
                Measure(surface: id, height: $0.size.height)
            } action: {
                surface.scrollerTopInset = Self.scrollerInset(rowHeight: $0.height)
            }
            .padding(Self.edgePadding)
            .padding(.top, barHeight)
    }

    /// The height of the row, with the surface that it is for: another surface
    /// in the same view gets its inset too.
    private struct Measure: Equatable {
        let surface: PaneSurface.ID
        let height: CGFloat
    }

    @ViewBuilder
    private func chrome(_ content: Content) -> some View {
        if #available(macOS 26.0, *), WindowAppearance.glassSupported {
            GlassEffectContainer(spacing: 0) { content }
        } else {
            content
        }
    }
}

/// The badge of a remote pane whose connection is lost. One pill for both
/// states, so that a change of state animates in place.
struct RemoteLinkPill: View {
    let badge: Pane.RemoteLinkBadge

    var body: some View {
        StatusPill(title: badge.title) {
            switch badge {
            case .reconnecting:
                ProgressView().controlSize(.mini)
            case .lost:
                Image(systemName: "network.slash")
            }
        }
    }
}

extension Pane.RemoteLinkBadge {
    var title: String {
        switch self {
        case .reconnecting:
            String(
                localized: "Reconnecting",
                comment: "The badge of a remote pane while a try to connect again runs"
            )
        case .lost:
            String(
                localized: "Connection Lost",
                comment: "The badge of a remote pane whose connection stopped or failed"
            )
        }
    }
}

/// The status of the program in a pane (`Pane.pillBadge`), as a pill with
/// the symbol of the tab's badge. The pill shows a `working` or `blocked`
/// OSC 7501 record, an OSC 9;4 report, an unseen result or new output. A
/// plain command that runs gives none.
///
/// The pill always shows its title (Ethan, ui-review 0766): the program's
/// message, with its progress, from the record that gives the badge
/// (`PaneProgramStatus`). With no message, the title is the name of the
/// state.
struct ProgramStatusPill: View {
    let badge: ProgramBadge
    let status: PaneProgramStatus?

    var body: some View {
        StatusPill(
            title: Self.title(badge: badge, status: status),
            showsTitle: true,
            accessibilityLabel: Self.accessibilityLabel(badge: badge, status: status)
        ) {
            if let symbol = badge.symbolName {
                Image(systemName: symbol).foregroundStyle(badge.color ?? .primary)
            } else {
                ProgressView().controlSize(.mini)
            }
        }
    }

    /// The record that gives the badge. A `done` or `failed` badge comes
    /// from the run, not from a record.
    static func record(badge: ProgramBadge, status: PaneProgramStatus?) -> PaneProgramStatus? {
        switch badge {
        case .blocked: status?.state == .blocked ? status : nil
        case .working: status?.state == .working ? status : nil
        case .done,
             .failed,
             .output: nil
        }
    }

    static func title(badge: ProgramBadge, status: PaneProgramStatus?) -> String {
        let record = record(badge: badge, status: status)
        let message = record?.message.flatMap { $0.isEmpty ? nil : $0 } ?? stateTitle(badge)
        guard let progress = record?.progress else { return message }
        let percent = (Double(min(progress, 100)) / 100).formatted(.percent)
        return String(
            localized: "pane.programStatus.progress",
            defaultValue: "\(message) \(percent)",
            comment: "The title of a pane's program status pill: the program's message, then its progress as a percent"
        )
    }

    static func accessibilityLabel(badge: ProgramBadge, status: PaneProgramStatus?) -> String {
        let state = stateTitle(badge)
        let title = title(badge: badge, status: status)
        guard title != state else { return state }
        return String(
            localized: "pane.programStatus.accessibility",
            defaultValue: "\(state), \(title)",
            comment: "The VoiceOver label of a pane's program status pill: the state, then the program's message"
        )
    }

    static func stateTitle(_ badge: ProgramBadge) -> String {
        switch badge {
        case .working:
            String(
                localized: "pane.programStatus.running",
                defaultValue: "Running",
                comment: "The pill of a pane while a command or a program runs. A state"
            )
        case .done:
            String(
                localized: "pane.programStatus.done",
                defaultValue: "Done",
                comment: "The pill of a pane whose command or program finished. A state, not a button"
            )
        case .failed:
            String(
                localized: "pane.programStatus.failed",
                defaultValue: "Failed",
                comment: "The pill of a pane whose command or program failed. A state"
            )
        case .blocked(.permission):
            String(localized: "Needs Permission", comment: "The pill of a pane whose program waits for the user to allow an action")
        case .blocked(.question):
            String(localized: "Needs Answer", comment: "The pill of a pane whose program waits for an answer from the user")
        case .blocked(.auth):
            String(localized: "Needs Sign-In", comment: "The pill of a pane whose program waits for the user to sign in")
        case .blocked(.unknown),
             .blocked(nil):
            String(localized: "Needs Input", comment: "The pill of a pane whose program waits for the user")
        case .output:
            String(
                localized: "pane.programStatus.output",
                defaultValue: "New Output",
                comment: "The pill of a pane whose program printed while the user did not look at it. A state"
            )
        }
    }
}

/// Lock badge shown while secure keyboard input is active for the focused
/// pane (`macos-secure-input-indication`), in the chrome of the other badges.
struct SecureInputBadge: View {
    var body: some View {
        StatusPill(title: String(
            localized: "Secure Input",
            comment: "The title of the lock badge of a pane while secure keyboard input is on"
        )) {
            Image(systemName: "lock.fill")
        }
        // The pill takes no clicks, so AppKit shows no tooltip. VoiceOver
        // reads this hint after the title.
        .accessibilityHint(Text("Secure keyboard input is active"))
    }
}

/// The real terminal NSView, hosted via NSViewRepresentable.
/// The NSView itself is owned by its `TerminalContent` (`SurfaceRegistry`) — this representable just returns the
/// stored instance so SwiftUI lifecycle events (tab switches, split reshapes)
/// don't destroy the underlying ghostty surface.
private struct TerminalSurface: NSViewRepresentable {
    let pane: Pane
    let surface: PaneSurface
    let terminal: TerminalContent
    let focused: Bool
    let isZoomed: Bool
    /// Another pane drives this session's pty size (#345), so this surface's
    /// frame is laid out for foreign geometry.
    let isNonLeaderMirror: Bool
    /// Changes force `updateNSView` after an orphaned-with-no-host event.
    let reattachTick: Int
    let onFocus: () -> Void
    let onProcessExit: () -> Void
    let onAdaptiveBackgroundChange: (CGColor?) -> Void
    let onSplitRequest: (SplitDirection, SplitPosition) -> Void
    let onZoomRequest: () -> Void

    /// Optional on purpose: the quick terminal's hosting view has no AppState
    /// in its environment, and its one tab has no rename UI anyway — the
    /// tab-title actions just no-op there.
    @Environment(AppState.self) private var appState: AppState?
    /// Optional for the same reason; only a clicked file link reads it, for
    /// the project directory a split or tab starts in.
    @Environment(ProjectStore.self) private var projectStore: ProjectStore?

    final class Coordinator {
        var wasFocused = false
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    /// Dumb container SwiftUI owns outright. The pane's shared scroll view is
    /// OUR subview of it, re-parented explicitly — never handed to SwiftUI as
    /// the representable's view itself. Handing it over directly broke on
    /// drag-and-drop reorders (#227): a tree reshape remounts the split view,
    /// SwiftUI builds the new hierarchy (adopting the shared NSView) BEFORE
    /// tearing down the old one, and the old teardown then yanks the view out
    /// of its NEW superview — the pane went blank, teardown-order dependent.
    /// With a disposable container per representable identity, a late yank
    /// only ever kills an empty container, and `attach` re-asserts parentage.
    /// The host also claims the scroll view when IT enters the window — the
    /// scroll-side orphan heal is window-gated, so without this trigger an
    /// orphaning that lands before the new host is windowed stayed blank
    /// until the next `updateNSView`.
    final class ScrollHostView: NSView {
        weak var scroll: SurfaceScrollView?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Claim UNCONDITIONALLY (and correct `reattachHost`): SwiftUI can
            // create several transient hosts for one pane during a remount,
            // and the order of make/update calls says nothing about which
            // one survives. Landing in the window is the survival signal —
            // discarded hosts never get here.
            guard window != nil, let scroll else { return }
            scroll.reattachHost = self
            scroll.adopt(into: self)
        }

        /// SwiftUI moves a pane through the frame of the superview. A swap of
        /// two panes of the same size changes only its origin, and no view
        /// inside hears of it.
        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSView.frameDidChangeNotification, object: nil)
            guard let superview else { return }
            center.addObserver(self, selector: #selector(placeDidChange), name: NSView.frameDidChangeNotification, object: superview)
        }

        @objc
        private func placeDidChange() {
            AdaptiveTerminalChrome.shared.panesDidMove(in: window)
        }
    }

    func makeNSView(context: Context) -> ScrollHostView {
        let host = ScrollHostView()
        // The pane is gone (`PaneSurface.isDestroyed`): an empty container.
        guard !surface.isDestroyed else { return host }
        let scroll = terminal.ensureScrollView()
        attach(scroll, to: host)
        let view = terminal.ensureNSView()
        configure(view)
        // Defer surface creation until the view is actually in a window — the
        // Metal layer needs a non-zero size to initialize. The re-attach also
        // runs after the whole SwiftUI transaction, so it repairs the
        // teardown-order yank described on `ScrollHostView`.
        DispatchQueue.main.async { [surface] in
            attach(scroll, to: host)
            if view.surface == nil, view.window != nil {
                view.createSurface()
            }
            if focused {
                AdaptiveTerminalChrome.shared.focusDidChange(to: view)
                // Not `in: view.window`: the host may not be in the window yet
                // (see restoreFocusWhenAttached).
                FocusRestoration.restoreFocusWhenAttached(surface) { [weak view] in view?.isFocused == true }
            }
        }
        context.coordinator.wasFocused = focused
        return host
    }

    /// Re-parent the pane's shared scroll view into `host` (idempotent). Also
    /// covers the `SurfaceIncubator` case — the pane may have been warmed in a
    /// never-shown window, and a view can't live in two superviews. Skipped
    /// while `host` is off-window so a dying container can't steal the view.
    private func attach(_ scroll: SurfaceScrollView, to host: ScrollHostView) {
        host.scroll = scroll
        scroll.onOrphaned = { [weak terminal] in terminal?.requestReattach() }
        // Adopt (and point `reattachHost` at this host) only when the host is
        // already in the window, or the scroll has no home at all. A host
        // that is off-window while the scroll lives elsewhere must NOT
        // redirect `reattachHost`: SwiftUI creates transient extra hosts
        // during a remount and the last make/update is not necessarily the
        // survivor — the survivor claims the scroll (and corrects the
        // pointer) in `ScrollHostView.viewDidMoveToWindow`.
        guard host.window != nil || scroll.superview == nil else { return }
        scroll.reattachHost = host
        scroll.adopt(into: host)
    }

    func updateNSView(_ host: ScrollHostView, context: Context) {
        // SwiftUI updates the leaf of a closed pane one more time. Make no
        // view for it (`PaneSurface.isDestroyed`).
        guard !surface.isDestroyed else { return }
        let scroll = terminal.ensureScrollView()
        attach(scroll, to: host)
        let view = terminal.ensureNSView()
        configure(view)

        // Create the surface now if it's still pending (e.g. the view was
        // added to the window after first makeNSView).
        if view.surface == nil, view.window != nil {
            view.createSurface()
        }

        let wasFocused = context.coordinator.wasFocused
        context.coordinator.wasFocused = focused
        view.isFocused = focused
        view.rendersForeignGeometry = isNonLeaderMirror
        view.isCursorDisabled = pane.looksRemoteLinkLost
        if focused, !wasFocused {
            AdaptiveTerminalChrome.shared.focusDidChange(to: view)
            view.notifySurfaceFocused()
            // The user is looking at this pane now, so any banner still sitting
            // in Notification Center for it is stale. Same point Ghostty clears
            // a surface's notifications — and its bell — from (`focusDidChange`).
            NotificationHandler.shared.clearDelivered(paneID: pane.id)
            pane.markSeen()
            FocusRestoration.restoreFocusWhenAttached(surface) { [weak view] in view?.isFocused == true }
        } else if !focused, wasFocused {
            view.notifySurfaceUnfocused()
        }
    }

    static func dismantleNSView(_ host: ScrollHostView, coordinator _: Coordinator) {
        // Intentionally empty. Only the disposable container dies here; the
        // scroll view and its surface are owned by the `PaneSurface`, and when the pane
        // is removed from the tree AppState calls SurfaceRegistry.shared.destroySurfaces(of: pane)
        // explicitly.
        _ = host
    }

    /// The callbacks that need this window's inputs. The pane connects the
    /// rest when it makes the view (`Pane.connectViewCallbacks`), so they
    /// work before any window draws it.
    private func configure(_ view: GhosttyTerminalNSView) {
        view.onFocus = onFocus
        // The pane's link calls one surface's handler at the session's end
        // (`Pane.sessionDidEnd`); a surface with no session calls its own.
        view.onProcessExit = onProcessExit
        view.onSplitRequest = onSplitRequest
        view.onZoomRequest = onZoomRequest
        view.isZoomed = isZoomed
        view.isFocused = focused
        view.rendersForeignGeometry = isNonLeaderMirror
        view.onOpenLink = { [weak appState, weak projectStore, weak pane] text in
            // The quick terminal's and desktop widgets' hosting views carry
            // no environment, and their clicks need the app's state too.
            let delegate = QuickTerminalService.shared.appDelegate
            guard let pane, let state = appState ?? delegate?.appState else { return false }
            let projects = (projectStore ?? delegate?.projectStore)?.projects ?? []
            return state.openClickedLink(text, in: pane, projects: projects)
        }
        view.onPromptTitle = { [weak appState, weak pane, weak view] in
            guard let pane else { return }
            appState?.renameTab(containing: pane.id, projectID: pane.projectID, in: view?.window)
        }
        view.onSetTabTitle = { [weak appState, weak pane] title in
            guard let pane else { return }
            appState?.setTabTitle(containing: pane.id, projectID: pane.projectID, title: title)
        }
        view.onAdaptiveBackgroundChange = { color in
            let resolved = color?.usingColorSpace(.sRGB)?.cgColor
            onAdaptiveBackgroundChange(resolved)
        }
        view.onProgramBackgroundChange = { [weak surface] color in
            let resolved = color?.usingColorSpace(.sRGB)?.cgColor
            guard let surface, surface.programBackgroundColor != resolved else { return }
            surface.programBackgroundColor = resolved
        }
    }
}
