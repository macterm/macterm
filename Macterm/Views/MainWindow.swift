import AppKit
import os
import SwiftUI

private let styleLogger = Logger(subsystem: appBundleID, category: "WindowStyler")

struct MainWindow: View {
    @Environment(AppState.self)
    private var appState
    @Environment(ProjectStore.self)
    private var projectStore
    @Environment(\.openSettings)
    private var openSettings
    /// This window's own selection state (#345). `@State` so each window
    /// instance of the `WindowGroup` gets its own, which is what lets two
    /// windows show different projects.
    @State
    private var windowState: WindowState
    @State
    private var columnVisibility: NavigationSplitViewVisibility
    @State
    private var detailWidth: CGFloat = .infinity
    @State
    private var preferences = Preferences.shared
    @State
    private var attachedWindow: NSWindow?
    @State
    private var initialNativeSidebarVisible: Bool?
    @State
    private var initialSidebarVisibilityBeingApplied: Bool?
    private var sidebarPresentation: SidebarPresentationState { windowState.sidebar }

    /// `savedSidebar` is the window's sidebar at the last quit
    /// (`AppState.sidebarOfNextWindow`). Nil for a new window, which shows
    /// the sidebar. The window state and the column start with it, and
    /// `WindowAppearance` puts it on the split view before the window shows
    /// (`armSidebarWidthRestore`), so the panes get their size once.
    ///
    /// `savedFrame` is the window's frame at the last quit
    /// (`AppState.frameOfNextWindow`). `savedPlace` is the place of its entry
    /// (`AppState.placeOfNextWindow`).
    init(savedSidebar: AppState.SavedSidebar? = nil, savedFrame: String? = nil, savedPlace: Int? = nil) {
        let state = WindowState()
        state.savedPlace = savedPlace
        if let savedSidebar {
            state.sidebarVisible = savedSidebar.visible
            if let width = savedSidebar.width { state.sidebarWidth = width }
        }
        state.openingFrame = savedFrame
        _windowState = State(initialValue: state)
        _columnVisibility = State(initialValue: Self.column(sidebarVisible: state.sidebarVisible))
        _openingColumnWidth = State(initialValue: CGFloat(state.sidebarWidth))
        _sidebarWidthHandoff = State(initialValue: SidebarWidthHandoff(width: CGFloat(state.sidebarWidth)))
    }

    /// The column of a window whose sidebar is `sidebarVisible`.
    static func column(sidebarVisible: Bool) -> NavigationSplitViewVisibility {
        sidebarVisible ? .automatic : .detailOnly
    }

    /// The sidebar is temporarily out because the pointer is at the leading
    /// edge while the user's toggle state still says hidden. Resize peeks use
    /// `columnVisibility`; overlay peeks leave that column hidden and mount a
    /// separate glass surface.
    @State
    private var activePeekStyle: SidebarPeekStyle?
    /// Set when the shortcut hides the sidebar with the pointer still over it,
    /// so the next hover event doesn't instantly peek it back out. Cleared
    /// once the pointer leaves the trigger strip.
    @State
    private var suppressPeekUntilExit = false
    /// Last open sidebar width: the peek's "pointer left the sidebar"
    /// threshold, and what we persist so the next launch reopens at it.
    ///
    /// `WindowAppearance.restoreSidebarWidth` does the reopening. This end
    /// just records the value.
    @State
    private var sidebarWidthHandoff: SidebarWidthHandoff
    /// The width that SwiftUI gives the sidebar column at its first open: the
    /// saved width of the window. Without it, a sidebar that was hidden at the
    /// quit slid to 144 pt and then jumped (UI review 1426).
    /// SwiftUI ignores a later change, so the view must be built with the
    /// width of its own window (`AppState.sidebarOfNextWindow`).
    @State
    private var openingColumnWidth: CGFloat
    /// When the running peek expand animation will have settled; a retraction
    /// requested before this waits (see `endPeek`).
    @State
    private var peekExpandSettleTime: Date = .distantPast
    /// When the running peek collapse animation will have settled; a new peek
    /// requested before this waits (see `handleSidebarPeekHover`). Besides
    /// protecting the animation, this closes a delivery race: a peek started
    /// between our collapse's state write and its `onChange` delivery made the
    /// handler see `.detailOnly` while `isPeeking` — the toolbar-button-pin
    /// signature — and wrongly pinned the sidebar, killing the hover.
    @State
    private var peekCollapseSettleTime: Date = .distantPast
    /// A retraction is queued behind the expand animation. Cleared if the
    /// pointer returns to the sidebar before it fires.
    @State
    private var deferredUnpeekTask: Task<Void, Never>?
    /// A peek is queued behind the collapse animation (the pointer may be
    /// parked in the strip, generating no further hover events to retry on).
    @State
    private var deferredPeekTask: Task<Void, Never>?
    @State
    private var overlayWindowExitTask: Task<Void, Never>?
    /// Last hover location, for deferred re-checks that fire without a fresh
    /// event. Cleared when the pointer leaves the window.
    @State
    private var lastHoverPoint: CGPoint?
    @State
    private var wasApproachingSidebar = false
    @State
    private var sidebarWidthHandoffTask: Task<Void, Never>?
    @State
    private var isResizingOverlay = false
    @State
    private var overlayMenuTrackingDepth = 0

    /// Conservative bound on the column expand/collapse animation, including a
    /// margin — deferring the opposite transition slightly long is invisible,
    /// cutting it short reverses the animation mid-flight and corrupts
    /// NavigationSplitView's stored width metric.
    private let peekAnimationDuration: TimeInterval = 0.4

    private let peekTransitionAnimation = Animation.easeOut(duration: 0.2)

    private var isPeeking: Bool { activePeekStyle != nil }
    private var isOverlayPeeking: Bool { activePeekStyle == .overlayTerminal }
    private var sidebarWidth: CGFloat { sidebarWidthHandoff.width }
    private var peekStripWidth: CGFloat { SidebarOverlayMetrics.hoverActivationWidth }
    /// How far in from the leading edge the CONFIGURED style can acquire a
    /// peek. The overlay's intent-aware corridor is wider than the strip, so
    /// `suppressPeekUntilExit` has to be armed and cleared against this —
    /// against the strip, an explicit hide with the pointer in the corridor
    /// armed nothing and the smallest leftward move popped the overlay back out.
    /// For the resize style the two are the same value.
    private var peekAcquisitionWidth: CGFloat {
        preferences.sidebarPeekStyle == .overlayTerminal
            ? SidebarOverlayMetrics.hoverApproachWidth
            : SidebarOverlayMetrics.hoverActivationWidth
    }

    private var isNativeSidebarInteractive: Bool {
        windowState.sidebarVisible || activePeekStyle == .resizeTerminal
    }

    var body: some View {
        // Derive bindings to the @Observable AppState via @Bindable (the
        // Observation-era idiom) rather than a hand-rolled Binding(get:set:).
        @Bindable var windowState = windowState
        // Read in body, not inside the toolbar builder, so the Observation
        // dependency is registered and a Settings change re-places the item.
        let switcherPosition = preferences.tabSwitcherPosition
        // Hiding the window toolbar (#226) also drops the titlebar itself,
        // traffic lights included — that's AppKit's behavior for a toolbar-less
        // fullSizeContentView window, not something we do separately. Read in
        // body so flipping the setting re-applies live.
        let chromeHidden = preferences.hideTitleBar
        return NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarContent(
                presentation: sidebarPresentation,
                isInteractive: isNativeSidebarInteractive
            )
            // Breathing room for the first row once the chrome is gone.
            // Innermost, before `ignoresSafeArea`, so the padding insets
            // the rows while the sidebar surface still reaches the edge.
            .safeAreaPadding(.top, chromeHidden ? 8 : 0)
            .modifier(BelowTitleBar(scrollsUnder: true))
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                // Below the column's 140 minimum means mid-collapse; keep
                // the last open width for the peek's exit threshold.
                if width >= 100 { recordNativeSidebarWidth(width) }
            }
            // Hiding the toolbar removes the chrome but SwiftUI keeps its
            // titlebar safe-area inset reserved; ignoring it is what lets
            // rows actually start at the window's top edge.
            .ignoresSafeArea(chromeHidden ? .container : [], edges: .top)
            // The outermost modifier of the column: under another one, SwiftUI
            // ignores it.
            .navigationSplitViewColumnWidth(
                min: CGFloat(Preferences.sidebarWidthRange.lowerBound),
                ideal: openingColumnWidth,
                // `WindowAppearance.enforceSidebarWidthLimit` caps a drag.
                max: CGFloat(Preferences.sidebarWidthRange.upperBound)
            )
        } detail: {
            WindowContentView()
                // Project memory: a floating glass panel over the terminal, on
                // the trailing side. It covers the panes; it never resizes them.
                .overlay(alignment: .trailing) {
                    if #available(macOS 26.0, *), windowState.projectMemoryPanelVisible,
                       let project = activeProject, ProjectMemory.offersToggle(for: project)
                    {
                        ProjectMemoryPanel(project: project)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .animation(
                    NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .smooth(duration: 0.25),
                    value: ProjectMemory.showsPanel(in: windowState)
                )
                // Same safe-area reclaim as the sidebar: without it the terminal
                // keeps a blank strip where the hidden titlebar used to be.
                .ignoresSafeArea(chromeHidden ? .container : [], edges: .top)
                .navigationTitle(activeProject?.displayName ?? appDisplayName)
                .navigationSubtitle(activeTabTitle)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.width
                } action: { width in
                    detailWidth = width
                }
                .toolbar {
                    // Only while an update downloads or waits: a structural branch,
                    // so that an idle toolbar has no empty item.
                    if Updater.shared.updateAvailable {
                        ToolbarItem(placement: .primaryAction) {
                            UpdateToolbarButton()
                        }
                    }
                    // macOS 26 puts adjacent plain buttons in one glass capsule.
                    // A fixed spacer keeps the update button apart from the
                    // Project Insights button. The spacer reads `updateAvailable`,
                    // not `status`, so a download does not rebuild the toolbar.
                    if #available(macOS 26.0, *), Updater.shared.updateAvailable, showsProjectInsightsButton {
                        ToolbarSpacer(.fixed, placement: .primaryAction)
                    }
                    if showsProjectInsightsButton {
                        ToolbarItem(placement: .primaryAction) {
                            // Filled while the panel is up, as a toggle's state.
                            Button(
                                String(localized: "Project Insights"),
                                systemImage: windowState.projectMemoryPanelVisible ? "info.circle.fill" : "info.circle"
                            ) {
                                windowState.projectMemoryPanelVisible.toggle()
                            }
                            // AppKit draws this toolbar item, and its help shows (issue 1198).
                            // swiftlint:disable:next no_swiftui_help
                            .help(String(localized: "Show or hide the Project Insights panel"))
                        }
                    }
                    // Structural branch, not a placement ternary: each side is its
                    // own toolbar item identity, so flipping the preference tears
                    // down and re-places the control instead of relying on AppKit
                    // migrating an existing item between toolbar slots.
                    if switcherPosition == .leading {
                        // `.navigation` is the leading slot — AppKit puts it ahead
                        // of the inline window title, next to the sidebar (#186).
                        ToolbarItem(placement: .navigation) {
                            TabSwitcherToolbarItem(availableWidth: detailWidth)
                        }
                    } else {
                        ToolbarItem(placement: .primaryAction) {
                            TabSwitcherToolbarItem(availableWidth: detailWidth)
                        }
                    }
                }
        }
        .overlay(alignment: .leading) {
            if isOverlayPeeking, !windowState.sidebarVisible {
                SidebarOverlayPanel(
                    width: sidebarWidth,
                    chromeHidden: chromeHidden,
                    presentation: sidebarPresentation,
                    isInteractive: isOverlayPeeking,
                    onResize: { recordOverlaySidebarWidth($0) },
                    onResizeStateChanged: { handleOverlayResizeState($0) }
                )
                .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .toolbar(chromeHidden ? .hidden : .visible, for: .windowToolbar)
        .background(WindowStyler(
            hideTitle: chromeHidden,
            savedFrame: windowState.openingFrame,
            initialSidebarVisible: $initialNativeSidebarVisible,
            onWindowWillFirstShow: { appState.windowWillFirstShow($0) },
            opensBehind: { appState.restoredWindowKeys.isOpening($0) },
            onWindowAttached: { window in
                // Register HERE, not in `onAppear`. SwiftUI instantiates a
                // view — and its `@State` — more than once per real window,
                // and `onAppear` fires for the throwaway too, which registered
                // a phantom second window on every launch. An `NSWindow` is
                // one per actual window, so attachment is the real identity.
                // Arm before `WindowAppearance.sync` runs inside the styler,
                // and before the geometry hook writes the column's
                // content-derived width over the stored value.
                let resolved = appState.canonicalWindowState(for: window, proposed: windowState)
                // The plan needs no server: the launch window starts with its
                // saved sidebar (issue 1325), and the server's restore gives it
                // the same values.
                WindowAppearance.armSidebarWidthRestore(
                    for: window,
                    hasContent: { [weak window] in
                        guard let window else { return false }
                        return appState.canShow(window)
                    },
                    plan: {
                        WindowAppearance.SidebarRestorePlan(
                            width: CGFloat(resolved.sidebarWidth),
                            visible: resolved.sidebarVisible
                        )
                    }
                )
                appState.appDelegate?.registerTerminalWindow(window)
                attachedWindow = window
                // Adopt the canonical state for this NSWindow. A second view
                // instance for the same window drops its own and takes the
                // first one's, so the app never sees a phantom window.
                windowState = appState.canonicalWindowState(for: window, proposed: windowState)
            },
            // Resolve the state THROUGH the window, not from the captured
            // `windowState`: this closure is built by whichever view instance
            // SwiftUI happened to evaluate, and a throwaway instance's own
            // state is never registered — noting it as key left the app's
            // key-window record pointing at a phantom.
            onWindowBecameKey: { window in
                appState.windowBecameKey(window, appState.canonicalWindowState(for: window, proposed: windowState))
            },
            shouldHideOnClose: { appState.appDelegate?.hidesInsteadOfClosing($0) ?? true },
            onWindowHidden: { appState.windowWillHide($0) },
            onWindowFrameChanged: { appState.windowFrameDidChange($0) },
            onTitleBarDrop: { window, drop in
                guard let state = appState.windowRegistry.state(for: window), state.titleBarDrop != drop else { return }
                state.titleBarDrop = drop
            }
        ))
        .overlay {
            CommandPaletteMount(isVisible: windowState.isCommandPaletteVisible)
        }
        // Below the palette (the two can't be up together — cycling commits on
        // modifier release), above the terminal it describes.
        .overlay {
            // Only in the window the user is cycling in (#345): the cycle
            // state is app-wide, and ungated every window drew the strip.
            if appState.isTabCycling, preferences.showTabSwitcherOverlay,
               appState.keyWindowID == windowState.id
            {
                TabSwitcherOverlay()
            }
        }
        // Above the palette overlay so a toast fired by a palette command isn't
        // covered by the palette's own dismissal animation.
        .overlay {
            ToastOverlay()
        }
        .sheet(
            item: $windowState.passwordEditor,
            onDismiss: { appState.restoreFocusToActivePane() },
            content: { PasswordEditorSheet(request: $0, vault: .shared) }
        )
        .sheet(
            item: $windowState.ghosttyMove,
            onDismiss: {
                GhosttyMoveRecord.markSeen(at: GhosttyMoveRecord.url())
                appState.restoreFocusToActivePane()
            },
            content: { GhosttyMoveSheet(record: $0) { appState.openSettingsFile() } }
        )
        .environment(windowState)
        // Applied here rather than in the scene so each copy knows WHICH
        // window it is: they stay grouped in these three modifiers, which is
        // the rule — the alerts must not scatter back into `body`.
        .modifier(PendingDialogAlert(appState: appState, windowID: windowState.id))
        .onAppear {
            AdaptiveTerminalChrome.shared.mainWindowDidAppear()
            appState.openSettings = { [openSettings] in openSettings() }
        }
        .onDisappear {
            if let attachedWindow { appState.windowDidClose(attachedWindow) }
            cancelDeferredPeek()
            cancelDeferredUnpeek()
            cancelOverlayWindowExit()
            cancelSidebarWidthHandoff()
        }
        .task {
            guard !appState.hasRestoredSelection else { return }
            // The model is on the server: the restore reads it, so the
            // restore waits for the model. The unit-test host runs no server.
            if SessionClient.liveBypass != .unitTestHost, !appState.modelConnection.isConnected {
                await appState.modelConnection.connectUntilReady { [appState] in
                    appState.presentToast(String(localized: "The session server is not available. Macterm tries again."))
                }
            }
            guard !appState.hasRestoredSelection else { return }
            // This window gives its pane area after the restore.
            appState.holdWarmsUntilPaneArea()
            // The GUI state, the first-run seed, then the pinned tabs.
            appState.restoreAtLaunch(projectStore: projectStore)
            // After the restore, so the saved windows' projects exist. This
            // window adopts the entry of the saved key window and opens the rest (#345).
            appState.restoreWindows(adopting: windowState)
            appState.presentUpdateNoticeIfNeeded()
            appState.openWhatsNewAtLaunchIfNeeded()
            appState.presentGhosttyMoveIfNeeded(in: windowState)
        }
        .onContinuousHover(coordinateSpace: .local) { phase in
            handleSidebarPeekHover(phase)
        }
        .onChange(of: initialNativeSidebarVisible) { _, visible in
            guard visible != nil else { return }
            waitForLaunchCollapse()
            // The window's own record decides (#345): a restored window comes
            // back the way it was saved and a new window comes up with the
            // sidebar shown. The column follows the model;
            // `WindowAppearance.restoreSidebarWidth` does the same for the
            // native item.
            initialSidebarVisibilityBeingApplied = nil
            let modelVisible = windowState.sidebarVisible
            let column = Self.column(sidebarVisible: modelVisible)
            if columnVisibility != column { columnVisibility = column }
        }
        .onChange(of: appState.hasRestoredWindows) {
            // A turn later: this update draws the restored project.
            DispatchQueue.main.async {
                if let attachedWindow { WindowAppearance.contentRestored(in: attachedWindow) }
            }
        }
        .onChange(of: windowState.sidebarWidth) { _, width in
            // The restore can set another width than the one that this view
            // was built with. A write from `persistSidebarWidth`
            // is the handoff's own width again, and changes nothing.
            _ = sidebarWidthHandoff.adoptStoredWidth(CGFloat(width))
        }
        .onChange(of: windowState.expandedRows) {
            appState.noteWindowChanged()
        }
        .onChange(of: windowState.projectMemoryPanelVisible) {
            appState.noteWindowChanged()
        }
        .onChange(of: windowState.sidebarVisible) { _, visible in
            let isInitialReconciliation = initialSidebarVisibilityBeingApplied == visible
            if isInitialReconciliation { initialSidebarVisibilityBeingApplied = nil }
            cancelDeferredPeek()
            cancelDeferredUnpeek()
            cancelOverlayWindowExit()
            if visible {
                scheduleSidebarWidthHandoff()
                activePeekStyle = nil
            } else if !isInitialReconciliation,
                      isPeeking || lastHoverPoint.map({ $0.x <= peekAcquisitionWidth }) == true
            {
                // Hidden by shortcut while peeked out under the pointer: don't
                // let the very next hover event pop it straight back open.
                activePeekStyle = nil
                suppressPeekUntilExit = true
            }
            if !visible { cancelSidebarWidthHandoff() }
            if !visible, !isInitialReconciliation {
                // A shortcut hide collapses the column just like a peek's
                // retraction. Both presentations wait for that one native
                // collapse, so their next edge entry starts at the same time.
                peekCollapseSettleTime = Date().addingTimeInterval(peekAnimationDuration)
            }
            if isInitialReconciliation {
                columnVisibility = Self.column(sidebarVisible: visible)
            } else {
                withAnimation {
                    columnVisibility = Self.column(sidebarVisible: visible)
                }
            }
        }
        .onChange(of: columnVisibility) { _, visibility in
            // The column can move without going through AppState (toolbar
            // button, drag-out); mirror it back so the toggle shortcut acts on
            // what's on screen — desynced, it needed two presses to re-hide.
            // A peek is the exception: the column shows while the user's
            // toggle state stays hidden.
            if isPeeking {
                if isOverlayPeeking {
                    // The overlay never changes the split-view column. If the
                    // toolbar button opens that column, promote the temporary
                    // peek to the one pinned native sidebar and remove the
                    // overlay immediately.
                    if SidebarPeekInteraction.shouldPromoteOverlay(
                        activeStyle: activePeekStyle,
                        columnVisible: visibility != .detailOnly
                    ) {
                        activePeekStyle = nil
                        windowState.sidebarVisible = true
                    }
                    return
                }
                // The toolbar button honors the sidebar's real configuration
                // (hidden), not the peeked column it happens to see — so its
                // collapse means "show": pin the sidebar instead of letting
                // it vanish. Our own unpeek can't land here (`endPeek` drops
                // the flag before collapsing).
                if visibility == .detailOnly {
                    activePeekStyle = nil
                    windowState.sidebarVisible = true
                }
                return
            }
            let visible = visibility != .detailOnly
            if windowState.sidebarVisible != visible {
                windowState.sidebarVisible = visible
            }
        }
        .onChange(of: preferences.sidebarPeekStyle) { oldStyle, newStyle in
            guard oldStyle != newStyle else { return }
            cancelDeferredPeek()
            cancelOverlayWindowExit()
            if !windowState.sidebarVisible { cancelSidebarWidthHandoff() }
            guard isPeeking, !windowState.sidebarVisible else { return }
            // The presentation that began the peek owns its full transition.
            // Finish it before the new preference can start a fresh peek.
            suppressPeekUntilExit = true
            endPeek(allowCancellation: false)
        }
        .onChange(of: preferences.peekSidebarWhenHidden) { _, enabled in
            if !enabled {
                cancelDeferredPeek()
                cancelOverlayWindowExit()
                if isPeeking {
                    suppressPeekUntilExit = true
                    endPeek(allowCancellation: false)
                }
            }
        }
        .onChange(of: windowState.isCommandPaletteVisible) { _, visible in
            guard !visible else { return }
            // The next open shows what this close left on screen
            // (`WindowState.keepPaletteForNextOpen`).
            windowState.keepPaletteForNextOpen()
            // Run a post-dismiss action if one was registered, otherwise return
            // focus to the active terminal pane so typing resumes immediately.
            if let action = appState.postPaletteAction {
                appState.postPaletteAction = nil
                DispatchQueue.main.async { action() }
            } else {
                DispatchQueue.main.async { appState.restoreFocusToActivePane() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .paneUserInteraction)) { note in
            guard let window = note.object as? NSWindow, window === attachedWindow else { return }
            appState.collapseSidebarSelection(in: windowState)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            if isOverlayPeeking { overlayMenuTrackingDepth += 1 }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            guard overlayMenuTrackingDepth > 0 else { return }
            overlayMenuTrackingDepth -= 1
            if overlayMenuTrackingDepth == 0, isOverlayPeeking, lastHoverPoint == nil {
                scheduleOverlayWindowExit()
            }
        }
    }

    /// Remember an open sidebar width, and persist it for the next launch.
    ///
    /// The geometry callback fires continuously through a drag, so the write
    /// is filtered to changes worth a defaults round-trip — sub-point jitter
    /// (and every frame of an animating peek that lands back where it started)
    /// writes nothing.
    private func persistSidebarWidth(_ width: CGFloat) {
        // Until the restore has run, the column is showing SwiftUI's
        // content-derived width; recording it would overwrite the width we are
        // about to restore with the default it replaces.
        //
        // A nil `attachedWindow` counts as "not yet": the geometry hook fires
        // during layout, BEFORE the styler has found the window, so treating
        // nil as "nothing pending" let the content-derived width through —
        // which is exactly how 144 kept landing in the snapshot.
        guard let attachedWindow,
              !WindowAppearance.isAwaitingSidebarWidthRestore(for: attachedWindow)
        else { return }
        let rounded = (Double(width) * 2).rounded() / 2
        // This window's own width, and the app-wide default a NEW window opens
        // at — dragging one window's sidebar should not resize another's, but
        // the next window you open should match what you just set (#345).
        if abs(rounded - windowState.sidebarWidth) >= 0.5 {
            windowState.sidebarWidth = rounded
            appState.noteWindowChanged()
        }
        guard abs(rounded - preferences.sidebarWidth) >= 0.5 else { return }
        preferences.sidebarWidth = rounded
    }

    private func recordNativeSidebarWidth(_ width: CGFloat) {
        // The overlay records its own drags. `columnMeasured` says which
        // native widths count.
        guard let accepted = sidebarWidthHandoff.columnMeasured(
            width,
            shown: windowState.sidebarVisible || activePeekStyle == .resizeTerminal,
            restored: attachedWindow.map { !WindowAppearance.isAwaitingSidebarWidthRestore(for: $0) } ?? false
        )
        else { return }
        persistSidebarWidth(accepted)
    }

    private func recordOverlaySidebarWidth(_ width: CGFloat) {
        persistSidebarWidth(sidebarWidthHandoff.overlayResized(to: width))
    }

    private func scheduleSidebarWidthHandoff() {
        cancelSidebarWidthHandoff()
        let targetWidth = sidebarWidthHandoff.beginNativeHandoff()
        sidebarWidthHandoffTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(peekAnimationDuration))
            } catch {
                return
            }
            guard windowState.sidebarVisible || activePeekStyle == .resizeTerminal,
                  let window = attachedWindow,
                  WindowAppearance.setSidebarWidth(targetWidth, window: window)
            else {
                // Nothing applied the target, so nothing will ever measure it.
                sidebarWidthHandoffTask = nil
                sidebarWidthHandoff.endNativeHandoff()
                return
            }
            // AppKit can settle short of the target — a narrow window clamps
            // the divider — and no later measurement would match it. Give the
            // geometry hook one settle window to confirm, then disarm anyway.
            do {
                try await Task.sleep(for: .seconds(peekAnimationDuration))
            } catch {
                return
            }
            sidebarWidthHandoffTask = nil
            sidebarWidthHandoff.endNativeHandoff()
        }
    }

    private func cancelSidebarWidthHandoff() {
        sidebarWidthHandoffTask?.cancel()
        sidebarWidthHandoffTask = nil
        // An abandoned handoff must not keep rejecting native measurements.
        // `scheduleSidebarWidthHandoff` re-arms straight after cancelling, and
        // the pending target only ever holds the current width, so re-arming
        // reproduces the same value.
        sidebarWidthHandoff.endNativeHandoff()
    }

    /// Hover-peek for the hidden sidebar. The resize style uses the native
    /// split-view column; the overlay style leaves that column hidden and
    /// draws a separate glass panel over the terminal.
    private func handleSidebarPeekHover(_ phase: HoverPhase) {
        switch phase {
        case let .active(point):
            let previousPoint = lastHoverPoint
            wasApproachingSidebar = previousPoint.map { point.x < $0.x }
                ?? (point.x <= SidebarOverlayMetrics.hoverApproachWidth)
            lastHoverPoint = point
            cancelOverlayWindowExit()
            if isResizingOverlay { return }
            guard !windowState.sidebarVisible else { return }
            // Toggleable in Settings → Appearance → Sidebar. Checked here, not
            // at the modifier, so flipping it off mid-peek still retracts.
            guard preferences.peekSidebarWhenHidden else {
                if isPeeking { endPeek() }
                return
            }
            if suppressPeekUntilExit {
                if point.x > peekAcquisitionWidth { suppressPeekUntilExit = false }
                return
            }
            let shouldBegin = SidebarPeekInteraction.shouldBeginHover(
                style: preferences.sidebarPeekStyle,
                pointX: point.x,
                previousX: previousPoint?.x
            )
            if !isPeeking, shouldBegin {
                beginPeek()
            } else if isPeeking {
                if let style = activePeekStyle,
                   point.x <= SidebarPeekInteraction.exitEdge(style: style, sidebarWidth: sidebarWidth)
                {
                    if !suppressPeekUntilExit { cancelDeferredUnpeek() }
                } else {
                    endPeek()
                }
            }
        case .ended:
            let exitPoint = lastHoverPoint
            let exitedLeadingWindowEdge = pointerIsOutsideLeadingWindowEdge
            let recoverFastOverlayEntry = !isPeeking
                && !windowState.sidebarVisible
                && preferences.peekSidebarWhenHidden
                && preferences.sidebarPeekStyle == .overlayTerminal
                && !suppressPeekUntilExit
                && SidebarOverlayMetrics.shouldRecoverFastExit(
                    lastX: exitPoint?.x,
                    wasApproaching: wasApproachingSidebar
                )
                && exitedLeadingWindowEdge
                && pointerIsWithinOverlayRetentionRegion
            lastHoverPoint = nil
            wasApproachingSidebar = false
            cancelDeferredPeek()
            if recoverFastOverlayEntry {
                beginPeek(whileOutsideWindow: true)
            } else if isOverlayPeeking, !isResizingOverlay {
                scheduleOverlayWindowExit()
            } else if isPeeking, !isResizingOverlay {
                endPeek()
            }
            suppressPeekUntilExit = false
        }
    }

    /// Start the peek — but never by interrupting the collapse animation: a
    /// too-quick re-entry defers the peek until the collapse has settled, then
    /// re-checks against the pointer's last known position (it may be parked
    /// in the strip, generating no further events to retry on).
    private func beginPeek(whileOutsideWindow: Bool = false) {
        let style = preferences.sidebarPeekStyle
        if whileOutsideWindow, !pointerIsWithinOverlayRetentionRegion { return }
        // At a launch with the pointer at the edge, a peek opened the column
        // before the restore collapsed it. SwiftUI then kept 140 pt as its
        // width, and the next open stopped there (UI review 1461).
        guard WindowAppearance.allowsSidebarPeek(in: attachedWindow) else {
            waitForLaunchCollapse()
            return
        }
        let remaining = peekCollapseSettleTime.timeIntervalSinceNow
        guard remaining <= 0 else {
            guard deferredPeekTask == nil else { return }
            deferredPeekTask = Task { @MainActor in
                do {
                    try await Task.sleep(for: .seconds(remaining))
                } catch {
                    return
                }
                deferredPeekTask = nil
                let pointerEligible: Bool = if whileOutsideWindow {
                    pointerIsWithinOverlayRetentionRegion
                } else if style == .overlayTerminal {
                    lastHoverPoint.map { $0.x <= SidebarOverlayMetrics.hoverApproachWidth } ?? false
                } else {
                    lastHoverPoint.map { $0.x <= peekStripWidth } ?? false
                }
                guard !isPeeking, !windowState.sidebarVisible,
                      preferences.peekSidebarWhenHidden, !suppressPeekUntilExit,
                      preferences.sidebarPeekStyle == style,
                      pointerEligible
                else { return }
                expandPeek(style: style, whileOutsideWindow: whileOutsideWindow)
            }
            return
        }
        expandPeek(style: style, whileOutsideWindow: whileOutsideWindow)
    }

    /// SwiftUI collapses the column of a hidden sidebar some frames after the
    /// restore. A peek waits for it, as for any other collapse.
    private func waitForLaunchCollapse() {
        peekCollapseSettleTime = Date().addingTimeInterval(peekAnimationDuration)
    }

    private func expandPeek(style: SidebarPeekStyle, whileOutsideWindow: Bool = false) {
        cancelDeferredPeek()
        if style == .overlayTerminal {
            // `activePeekStyle` is the transition state, so assigning it inside
            // the transaction animates the overlay's conditional mount.
            withAnimation(peekTransitionAnimation) { activePeekStyle = style }
            if whileOutsideWindow, lastHoverPoint == nil { scheduleOverlayWindowExit() }
            return
        }
        activePeekStyle = style
        peekExpandSettleTime = Date().addingTimeInterval(peekAnimationDuration)
        withAnimation(peekTransitionAnimation) { columnVisibility = .automatic }
        scheduleSidebarWidthHandoff()
    }

    /// Retract the peek — but never by interrupting the expand animation.
    /// Collapsing the column mid-expand corrupts NavigationSplitView's stored
    /// width metric (the sidebar then reopens at the default width, and no
    /// `ideal` can override a stored metric), so a too-quick exit defers the
    /// retraction until the expand has settled.
    private func endPeek(allowCancellation: Bool = true) {
        guard let style = activePeekStyle else { return }
        if style == .overlayTerminal {
            collapsePeek(style: style)
            return
        }
        let remaining = peekExpandSettleTime.timeIntervalSinceNow
        guard remaining <= 0 else {
            if allowCancellation {
                guard deferredUnpeekTask == nil else { return }
            } else {
                cancelDeferredUnpeek()
            }
            deferredUnpeekTask = Task { @MainActor in
                do {
                    try await Task.sleep(for: .seconds(remaining))
                } catch {
                    return
                }
                deferredUnpeekTask = nil
                guard activePeekStyle == style else { return }
                collapsePeek(style: style)
            }
            return
        }
        collapsePeek(style: style)
    }

    private func collapsePeek(style: SidebarPeekStyle) {
        guard activePeekStyle == style else { return }
        cancelDeferredUnpeek()
        if style == .overlayTerminal {
            isResizingOverlay = false
            overlayMenuTrackingDepth = 0
            cancelOverlayWindowExit()
            sidebarPresentation.discardRename()
            withAnimation(peekTransitionAnimation) { activePeekStyle = nil }
            DispatchQueue.main.async {
                guard let window = attachedWindow,
                      window.isKeyWindow, window.attachedSheet == nil,
                      !windowState.isCommandPaletteVisible
                else { return }
                appState.restoreFocusToActivePane()
            }
            return
        }
        activePeekStyle = nil
        peekCollapseSettleTime = Date().addingTimeInterval(peekAnimationDuration)
        withAnimation(peekTransitionAnimation) { columnVisibility = .detailOnly }
    }

    private func cancelDeferredPeek() {
        deferredPeekTask?.cancel()
        deferredPeekTask = nil
    }

    private func cancelDeferredUnpeek() {
        deferredUnpeekTask?.cancel()
        deferredUnpeekTask = nil
    }

    private func scheduleOverlayWindowExit() {
        guard overlayWindowExitTask == nil else { return }
        overlayWindowExitTask = Task { @MainActor in
            var lastPointer: CGPoint?
            var stationaryTicks = 0
            while !Task.isCancelled {
                guard isOverlayPeeking, !windowState.sidebarVisible, !isResizingOverlay,
                      let window = attachedWindow
                else {
                    overlayWindowExitTask = nil
                    return
                }

                let pointer = NSEvent.mouseLocation
                if let lastPointer, abs(pointer.x - lastPointer.x) < 0.5,
                   abs(pointer.y - lastPointer.y) < 0.5
                {
                    stationaryTicks += 1
                } else {
                    stationaryTicks = 0
                }
                lastPointer = pointer
                let pointerIsRetained = SidebarOverlayMetrics.retainsOutsidePointer(
                    pointer,
                    windowFrame: window.frame,
                    sidebarWidth: sidebarWidth
                )
                let shouldRetain = SidebarPeekInteraction.shouldRetainOverlay(.init(
                    appIsActive: NSApp.isActive,
                    windowIsVisible: window.isVisible,
                    windowIsMiniaturized: window.isMiniaturized,
                    windowIsKey: window.isKeyWindow,
                    peekEnabled: preferences.peekSidebarWhenHidden,
                    configuredStyle: preferences.sidebarPeekStyle,
                    menuTrackingDepth: overlayMenuTrackingDepth,
                    pressedMouseButtons: NSEvent.pressedMouseButtons,
                    pointerIsRetained: pointerIsRetained
                ))
                guard shouldRetain else {
                    overlayWindowExitTask = nil
                    collapsePeek(style: .overlayTerminal)
                    return
                }

                do {
                    // A parked pointer cannot leave the retention region, and
                    // this region has no time-based dismissal, so a pointer
                    // resting in it would otherwise wake the main actor 30
                    // times a second indefinitely. Back off once it has been
                    // still for ~half a second; any movement snaps the poll
                    // straight back to the responsive rate.
                    try await Task.sleep(
                        for: .milliseconds(stationaryTicks >= 15 ? 500 : 33)
                    )
                } catch {
                    return
                }
            }
        }
    }

    private func cancelOverlayWindowExit() {
        overlayWindowExitTask?.cancel()
        overlayWindowExitTask = nil
    }

    private var pointerIsOutsideLeadingWindowEdge: Bool {
        guard let window = attachedWindow else { return false }
        return NSEvent.mouseLocation.x <= window.frame.minX + 2
    }

    private var pointerIsWithinOverlayRetentionRegion: Bool {
        guard let window = attachedWindow else { return false }
        return SidebarOverlayMetrics.retainsOutsidePointer(
            NSEvent.mouseLocation,
            windowFrame: window.frame,
            sidebarWidth: sidebarWidth
        )
    }

    private func handleOverlayResizeState(_ isResizing: Bool) {
        isResizingOverlay = isResizing
        guard !isResizing else { return }
        if let lastHoverPoint {
            if SidebarPeekInteraction.shouldCollapseAfterResize(
                lastHoverX: lastHoverPoint.x,
                sidebarWidth: sidebarWidth
            ) {
                endPeek()
            }
        } else {
            scheduleOverlayWindowExit()
        }
    }

    private var activeProject: Project? {
        // This window's project, never `appState.activeProjectID` — that
        // mirrors whichever window is KEY, so a background window would redraw
        // itself as whatever the frontmost one is showing (#345).
        guard let pid = windowState.activeProjectID else { return nil }
        return appState.model.project(pid)
    }

    /// The window's project offers the toggle (`ProjectMemory.offersToggle`)
    /// and its button is not hidden (Settings → Appearance → Toolbar).
    private var showsProjectInsightsButton: Bool {
        ProjectMemory.offersToggle(for: activeProject) && preferences.showProjectInsightsButton
    }

    private var activeTabTitle: String {
        guard let project = activeProject else { return "" }
        // A project with no folder has no directory worth advertising.
        return project.hasFolder ? project.path : ""
    }
}

/// What a window with no project shows. In a small pane area it gets
/// tighter, then it drops the hints that do not fit.
struct WelcomeView: View {
    private struct Hint: Identifiable {
        let id: HotkeyAction
        let label: String
        let keys: String
    }

    /// An action with no key has no hint.
    private var hints: [Hint] {
        let labels: [(HotkeyAction, String)] = [
            (.openProject, String(localized: "New project")),
            (.newScratchTab, String(localized: "New scratch tab")),
            (.toggleCommandPalette, String(localized: "Command palette")),
            (.toggleSidebar, String(localized: "Toggle sidebar")),
        ]
        return labels.compactMap { action, label in
            let shortcut = HotkeyRegistry.selectedShortcutString(for: action)
            guard !HotkeyRegistry.isUnbound(shortcut) else { return nil }
            return Hint(id: action, label: label, keys: HotkeyRegistry.displayString(for: shortcut))
        }
    }

    var body: some View {
        let hints = hints
        // An overlay gives its container no smallest size, so the view never
        // makes the window wider (issue 1543).
        Color.clear.overlay {
            ViewThatFits {
                VStack(spacing: 24) {
                    heading(size: 22)
                    grid(hints, labelWidth: 160)
                }
                .padding(32)
                ForEach(Self.smallerSets(of: hints), id: \.self) { ids in
                    VStack(spacing: 16) {
                        heading(size: 15)
                        grid(hints.filter { ids.contains($0.id) }, labelWidth: nil)
                    }
                    .padding(12)
                }
                // The last one shows where nothing fits: its lines truncate.
                heading(size: 15)
                    .padding(8)
            }
        }
    }

    /// All hints, then each time without the one that has the longest keys,
    /// so that one long key does not remove the others.
    private static func smallerSets(of hints: [Hint]) -> [[HotkeyAction]] {
        let byLength = hints.sorted { $0.keys.count < $1.keys.count }.map(\.id)
        return byLength.indices.reversed().map { Array(byLength[...$0]) }
    }

    private func heading(size: CGFloat) -> some View {
        VStack(spacing: 6) {
            Text(appDisplayName)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.primary)
            Text("No project selected")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
    }

    /// With no `labelWidth`, the labels are as wide as the longest one.
    private func grid(_ hints: [Hint], labelWidth: CGFloat?) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
            ForEach(hints) { hint in
                GridRow {
                    Text(hint.label)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(width: labelWidth, alignment: .leading)
                    Text(hint.keys)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .lineLimit(1)
    }
}

/// What a non-key window shows in place of a tab whose every pane is a
/// non-leader (#345): the same sessions are being worked in from another
/// window. Fills the detail area so a click anywhere on it makes this window
/// key, which is what claims the tab back and renders the panes again.
private struct MirroredTabNotice: View {
    var body: some View {
        StandAsideNotice(
            title: String(localized: "Showing in another window"),
            detail: String(localized: "Click to work here")
        )
        .contentShape(Rectangle())
    }
}

/// A notice in place of panes or a pane that shows in another window: a
/// title and one line under it, in the middle of the space.
struct StandAsideNotice: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
            Text(detail)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The project screen (design 018): the cards of the arrangement on the
/// lattice, centered while they fit, and scrolled when they are taller than
/// the window. With no card that draws, a native "No Cards".
struct EmptyProjectView: View {
    let project: Project

    @Environment(AppState.self)
    private var appState
    @Environment(WindowState.self)
    private var windowState
    @State
    private var showsGallery = false

    var body: some View {
        let screen = ProjectCardGrid.screen(for: project, appState: appState, window: windowState)
        let isEditing = windowState.cardEdit?.projectID == project.id
        GeometryReader { geometry in
            if screen.placed.isEmpty {
                // A `GeometryReader` puts its content at the top left, so
                // the view fills the screen to be in its center (UI review 0919).
                ContentUnavailableView {
                    Label("No Cards", systemImage: "square.grid.2x2")
                } actions: {
                    if !isEditing {
                        Button("Edit Cards") { appState.beginEditingCards(in: windowState) }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let layout = ProjectScreenGrid.layout(screen.placed, width: geometry.size.width)
                ScrollView {
                    ProjectCardGrid(
                        project: project,
                        layout: layout,
                        extensionCards: screen.extensionCards,
                        arrangement: screen.forEdit,
                        isEditing: isEditing
                    )
                    .padding(ProjectScreenGrid.padding)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let buttons = appState.cardScreenButtons(for: project, in: windowState, hasCards: !screen.placed.isEmpty) {
                CardScreenBar(
                    buttons: buttons,
                    escapeEnds: !windowState.isCommandPaletteVisible,
                    customize: { appState.beginEditingCards(in: windowState) },
                    add: { showsGallery = true },
                    done: { appState.endEditingCards(in: windowState) }
                )
            }
        }
        // Under the buttons, at the bottom edge.
        .safeAreaInset(edge: .bottom, spacing: 0) { LostHostsBar(project: project) }
        .sheet(isPresented: $showsGallery) {
            CardGallery(
                project: project,
                installed: ProjectCardGrid.hasExtensionCards(project) ? screen.installed : [],
                onScreen: Set(screen.editable.screen.map(\.card))
            ) { offer, size in
                appState.editCards(in: windowState) { $0.addToScreen(offer, size: size, shown: screen.shown) }
            }
        }
        // A switch to another project or tab ends the edit (`.id(project.id)`
        // makes a new view for another project).
        .onDisappear { appState.endEditingCards(in: windowState) }
        .extensionCardRuns(screen.running, for: project)
    }
}

/// What a window shows beside its sidebar: a tab, the project screen, or the
/// welcome view.
struct WindowContentView: View {
    @Environment(AppState.self)
    private var appState
    @Environment(WindowState.self)
    private var windowState

    var body: some View {
        ZStack {
            PaneAreaReporter()
            // The window's NSWindow.backgroundColor (set by WindowAppearance)
            // fills the detail column at the configured opacity. No need
            // to paint another tinted layer here — doing so stacks two
            // translucent fills and the detail reads as darker than the
            // strip around the sidebar.
            if let project = windowState.activeProjectID.flatMap(appState.model.project) {
                #if DEBUG
                // swiftlint:disable:next redundant_discardable_let
                let _ = SwitchTimer.showing(
                    tab: appState.selectedTab(for: project.id, in: windowState)?.id, project: project.id, in: windowState.id
                )
                #endif
                if appState.selectedTab(for: project.id, in: windowState) != nil {
                    TabContentView(project: project)
                        .id(project.id)
                } else {
                    // A project with no tabs, or the project screen
                    // (`WindowState.showsProjectScreen`).
                    EmptyProjectView(project: project)
                        .id(project.id)
                }
            } else if appState.hasRestoredWindows, appState.windowDraws(windowState) {
                // Before the restore, and before a window registers, its
                // project is not known. A slow launch shows an empty area,
                // never "No project selected".
                WelcomeView()
            }
        }
    }
}

/// Reports the size of the window's pane area (`AppState.paneAreaChanged`):
/// the space that a tab fills, whatever the window shows now. It is a
/// sibling of `TabContentView`, the project screen and the welcome view, so
/// it gets the same space. The tabs that no window shows and the preview
/// cards therefore have the size of the pane area before the window draws a
/// tab.
struct PaneAreaReporter: View {
    @Environment(AppState.self)
    private var appState
    @Environment(WindowState.self)
    private var windowState

    private struct Identity: Hashable {
        let windowID: UUID
        let projectID: UUID?
    }

    var body: some View {
        // A view that SwiftUI made for no window reports nothing.
        if appState.windowDraws(windowState) {
            let projectID = windowState.activeProjectID
            Color.clear
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                    appState.paneAreaChanged(size, project: projectID, in: windowState)
                }
                // Another project reports again at the same size.
                .id(Identity(windowID: windowState.id, projectID: projectID))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

struct TabContentView: View {
    let project: Project
    @Environment(AppState.self)
    private var appState
    /// This window's own selection (#345). Never `ws.activeTab`: that is the
    /// KEY window's. Every window that selects a tab draws the same panes,
    /// each with a surface of its own (`SurfaceRegistry.surface(for:in:)`).
    @Environment(WindowState.self)
    private var windowState
    /// The pane currently dragged by its grab handle, bubbled up via
    /// `DraggingPaneKey` so the dragged pane's own leaf drops its target.
    @State
    private var draggedPaneID: UUID?
    /// The live drop resolution shared by the per-leaf pane targets and the
    /// tab-level target; the tab area's overlay renders its preview.
    @State
    private var dropResolution: TabDropResolution?

    var body: some View {
        if appState.windowDraws(windowState),
           let tab = appState.selectedTab(for: project.id, in: windowState)
        {
            if standsAside(tab) {
                // Nothing rendered, not a blurred copy: a blur over live panes
                // read as a slab that did not match the window chrome around
                // it. With no panes in the hierarchy the tab shows the plain
                // window backdrop, the same as the toolbar and sidebar, and
                // the notice says why. Clicking anywhere makes this window key,
                // which claims the tab and brings the panes back.
                MirroredTabNotice()
            } else {
                tabContent(tab)
            }
        }
    }

    /// Whether this window should show the notice instead of the tab: it is
    /// not the key window, and another window leads a pane of the tab. That
    /// pane's pty has the other window's size, so its content would not fit
    /// here. A pane that a client outside Macterm leads only blurs. The KEY
    /// window always renders its panes even while they are non-leaders,
    /// because its claim can only land once the surfaces exist and have a
    /// size; hiding them would leave the claim refused and the notice up
    /// forever.
    private func standsAside(_ tab: TerminalTab) -> Bool {
        guard appState.keyWindowID != windowState.id else { return false }
        return tab.splitRoot.allPanes().contains { appState.isLedFromAnotherWindow($0, window: windowState.id) }
    }

    @ViewBuilder
    private func tabContent(_ tab: TerminalTab) -> some View {
        let renderedNode = tab.shownRoot
        SplitRootView(
            tabID: tab.id,
            root: tab.splitRoot,
            focusedPaneID: tab.focusedPaneID,
            zoomedPaneID: tab.zoomedPaneID,
            isActiveProject: true,
            projectID: project.id,
            resizeGeneration: tab.animatedResizeGeneration,
            nonLeaderPaneIDs: appState.nonLeaderPaneIDs(in: tab, window: windowState.id),
            onFocusPane: { paneID in
                appState.focusPane(paneID, projectID: project.id, windowID: windowState.id)
            },
            onSplit: { paneID, dir, position in split(paneID, direction: dir, position: position) },
            // This closure is the PROCESS-EXIT path only (SplitTreeView
            // wires it to the surface's onProcessExit; the user's Cmd+W
            // goes through Responders → requestClosePane directly).
            // handleProcessExit classifies a remote pane's exit
            // (drop → keep for the reconnect sweep, #281) and routes a
            // real end through paneProcessExited, where a pinned tab's
            // last pane unloads the tab instead of closing it (#285).
            onClosePane: { paneID in appState.handleProcessExit(paneID, projectID: project.id) },
            onAdaptiveBackgroundChange: { paneID, color in
                appState.setAdaptiveBackgroundColor(color, paneID: paneID, projectID: project.id, windowID: windowState.id)
            },
            onToggleZoom: { paneID in appState.writer.paneZoom(tab: tab.id, pane: tab.zoomedPaneID == paneID ? nil : paneID) },
            paneDrop: dropContext(for: tab, renderedNode: renderedNode)
        )
        .environment(\.paneHost, .window(windowState.id))
        .environment(\.modelWriter, appState.writer)
        // Pane grab-handle drags and sidebar tab drags are both captured
        // per leaf (see LeafDropDelegate for why there is no whole-area
        // target), sharing one resolution rendered here (#227). Uses
        // `renderedNode`, not `tab.splitRoot`: while zoomed the user sees
        // one pane, so a drop should read as a local split of it, not of
        // the hidden layout.
        .overlay {
            TabDropPreview(resolution: dropResolution)
        }
        .onPreferenceChange(DraggingPaneKey.self) { value in
            MainActor.assumeIsolated {
                draggedPaneID = value
                // A drag that ended without a valid drop leaves no exited
                // event behind; clear any stray preview.
                if value == nil { dropResolution = nil }
            }
        }
    }

    private func split(_ paneID: UUID, direction: SplitDirection, position: SplitPosition) {
        appState.splitPane(
            paneID,
            direction: direction,
            position: position,
            projectID: project.id,
            projectDirectory: project.path
        )
    }

    private func dropContext(for tab: TerminalTab, renderedNode: SplitNode) -> PaneDropContext {
        PaneDropContext(
            root: renderedNode,
            resolution: $dropResolution,
            draggedPaneID: draggedPaneID,
            renderedTabID: tab.id,
            onMovePane: { paneID, target in
                if let projectID = appState.model.projectID(ofTab: tab.id),
                   appState.writer.paneMove(paneID, in: tab, projectID: projectID, to: target)
                {
                    appState.persistState()
                }
            },
            onMergeTab: { movable, target in
                appState.mergeTab(
                    movable.tabID,
                    from: movable.sourceProjectID,
                    at: target,
                    inProject: project.id
                )
            }
        )
    }
}

/// Small badge shown in the corner of the zoomed pane (`TerminalPane`'s
/// badge row). Clicking it exits zoom and restores the full split layout.
struct ZoomIndicator: View {
    let onExit: () -> Void

    var body: some View {
        ModePill(
            title: String(localized: "Zoomed"),
            systemImage: "arrow.down.right.and.arrow.up.left",
            help: String(localized: "Exit zoom"),
            action: onExit
        )
    }
}

/// A mode that the user can leave with one click, as a pill in a corner of
/// the terminal: Zoomed, Copy Mode.
struct ModePill: View {
    let title: String
    let systemImage: String
    let help: String
    /// See `PanePill.peeksOnChange`.
    var peeksOnChange = false
    let action: () -> Void

    var body: some View {
        PanePill(title: title, peeksOnChange: peeksOnChange, action: action) { Image(systemName: systemImage) }
            .appKitHelp(verbatim: help)
    }
}

/// A state of a pane that a click cannot change, as a pill in the same
/// corner as `ModePill`. It takes no clicks.
struct StatusPill<Icon: View>: View {
    let title: String
    /// See `PanePill.showsTitle`.
    var showsTitle = false
    var accessibilityLabel: String?
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        PanePill(
            title: title,
            showsTitle: showsTitle,
            accessibilityLabel: accessibilityLabel,
            icon: icon
        )
    }
}

/// The one chrome of every badge in a pane's corner, so that all of them
/// have the same height, font, padding and corner: a native glass capsule on
/// macOS 26, below that the flat capsule in system colors. With no action,
/// the pill takes no clicks.
///
/// At rest the pill shows its icon only, and it is a circle (Ethan, issue
/// 0879): the icon is in a square of `iconSide`, with `restInset` on each
/// side. The pill is not the `.glass` button style, because that style puts
/// 10 pt of padding at each end of a capsule and 3 pt at its top and bottom,
/// and has no way to change them. The pointer on the pill reveals the
/// title: the pill widens on the curve of `PaletteMotion`, and the badges
/// beside it move with it. With Reduce Motion, the change has no animation.
/// The hover comes from `RowHoverTracker`, an AppKit tracking area. The
/// pane's view gets every hit test under the row, and the status pills get
/// none.
///
/// With `peeksOnChange`, a new title opens the pill for `peekDuration`, so
/// that a pill that shows its icon only also shows the change. The first
/// title of a pill is not a change.
///
/// With `showsTitle`, the pill is always open: the program status pill.
/// A title longer than `maxTitleWidth`, or than the room in the pane, ends
/// in an ellipsis.
///
/// An open pill does not get narrower (`heldTitles`). The row is aligned to
/// the trailing edge, so a narrower pill moves out from under the pointer,
/// and then the pill closes.
struct PanePill<Icon: View>: View {
    /// The side of the square that holds the icon: the widest icon of a
    /// pill at rest (`eye`, 17 pt). Every pill at rest therefore has the
    /// same size, whichever icon or spinner it shows. A wider icon makes a
    /// wider pill.
    static var iconSide: CGFloat { 17 }

    /// The padding on each side of a pill at rest, and at the top and bottom
    /// of every pill. A pill at rest is 25 pt by 25 pt.
    static var restInset: CGFloat { 4 }

    /// The padding at each end of a pill that shows its title.
    static var titleInset: CGFloat { 10 }

    /// The font of the title: the font of a small glass button on macOS 26,
    /// below that the flat badge's medium weight.
    static var font: Font {
        if #available(macOS 26.0, *), WindowAppearance.glassSupported {
            .system(size: 11)
        } else {
            .system(size: 11, weight: .medium)
        }
    }

    /// The widest that a title gets. A longer program message ends in an
    /// ellipsis.
    static var maxTitleWidth: CGFloat { 280 }

    let title: String
    /// The pill always shows its title (the program status pill, Ethan,
    /// ui-review 0766). It does not open or close.
    var showsTitle = false
    /// A new title opens the pill for `peekDuration` (the copy mode pill).
    /// The remote-link pill does not peek: its title changes two times at
    /// each try while a host is down.
    var peeksOnChange = false
    /// What VoiceOver reads. nil: the title.
    var accessibilityLabel: String?
    var action: (() -> Void)?
    @ViewBuilder let icon: () -> Icon

    /// The time from the exit of the pointer to the close of the pill. An
    /// entry in this time cancels the close. A short exit that a move of the
    /// row causes under a still pointer then does not start a loop of open
    /// and close.
    static var closeDelay: Duration { .milliseconds(150) }

    /// The time that a new title keeps the pill open: enough to read a
    /// short title. The UI review sets the final value.
    static var peekDuration: Duration { .milliseconds(1500) }

    /// The pointer is on the pill (after `closeDelay` for an exit).
    @State private var isHovered = false
    /// A new title keeps the pill open for `peekDuration`.
    @State private var isPeeking = false
    @State private var closeTask: Task<Void, Never>?
    @State private var peekTask: Task<Void, Never>?
    /// The titles that the open pill showed before its title changed. The
    /// open pill keeps the width of the widest of them until it closes.
    @State private var heldTitles: [String] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if #available(macOS 26.0, *), WindowAppearance.glassSupported {
                Button(action: action ?? {}) {
                    label
                        .font(Self.font)
                        .contentShape([.interaction, .focusEffect], Capsule())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(action != nil), in: .capsule)
            } else {
                Button(action: action ?? {}) {
                    label
                        .font(Self.font)
                        .modifier(FlatPillChrome())
                        .contentShape([.interaction, .focusEffect], Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        // `onChange` does not run for the first title of the pill.
        .onChange(of: title) { old, _ in
            // A pill that never closes would hold its widest title for good.
            if isRevealed, !showsTitle, !heldTitles.contains(old) { heldTitles.append(old) }
            if peeksOnChange { peek() }
        }
        .onDisappear {
            peekTask?.cancel()
            closeTask?.cancel()
        }
        .allowsHitTesting(action != nil)
        .focusable(action != nil)
        .accessibilityRemoveTraits(action == nil ? .isButton : [])
        .background {
            // A pill that always shows its title has no hover.
            if !showsTitle { RowHoverTracker(isHovered: revealBinding) }
        }
        .background {
            // A pill that takes clicks has the arrow. A status pill keeps
            // the cursor of the pane.
            if action != nil { ArrowCursorArea() }
        }
    }

    private var label: some View {
        PanePillLabel(
            title: title,
            heldTitles: heldTitles,
            reveal: isRevealed ? 1 : 0,
            accessibilityLabel: accessibilityLabel,
            icon: icon
        )
        // A change of the reveal animates the padding in the same
        // transaction as the width of the title.
        .padding(.horizontal, isRevealed ? Self.titleInset : Self.restInset)
        .padding(.vertical, Self.restInset)
    }

    private var isRevealed: Bool {
        showsTitle || isHovered || isPeeking
    }

    private func peek() {
        peekTask?.cancel()
        setReveal { isPeeking = true }
        peekTask = Task { @MainActor in
            try? await Task.sleep(for: Self.peekDuration)
            guard !Task.isCancelled else { return }
            setReveal { isPeeking = false }
        }
    }

    /// A change of the hover runs in one transaction. The row then moves the
    /// other badges on the same curve as this pill.
    private var revealBinding: Binding<Bool> {
        Binding(
            get: { isHovered },
            set: { hovering in
                closeTask?.cancel()
                closeTask = nil
                if hovering {
                    setReveal { isHovered = true }
                } else {
                    closeTask = Task { @MainActor in
                        try? await Task.sleep(for: Self.closeDelay)
                        guard !Task.isCancelled else { return }
                        setReveal { isHovered = false }
                    }
                }
            }
        )
    }

    /// Runs a change of the hover or the peek in one animated transaction.
    /// The held titles go after the close. If they went at its start, the
    /// pill would get narrower in one frame.
    private func setReveal(_ change: () -> Void) {
        guard !reduceMotion else {
            change()
            if !isRevealed { heldTitles = [] }
            return
        }
        withAnimation(PaletteMotion.animation) {
            change()
        } completion: {
            if !isRevealed { heldTitles = [] }
        }
    }
}

/// The icon and the title of a `PanePill`. `reveal` (0 to 1) is how much of
/// the title shows. It is one value, so that SwiftUI animates the width of
/// the pill and the fade of the title, with no view that comes and goes.
struct PanePillLabel<Icon: View>: View {
    let title: String
    /// Earlier titles of an open pill. See `PanePill.heldTitles`.
    var heldTitles: [String] = []
    let reveal: CGFloat
    /// What VoiceOver reads. nil: the title.
    var accessibilityLabel: String?
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        RevealLayout(reveal: reveal) {
            icon().frame(minWidth: PanePill<Icon>.iconSide, minHeight: PanePill<Icon>.iconSide)
            ZStack(alignment: .leading) {
                // Hidden, so that the title keeps the width of the widest.
                ForEach(heldTitles, id: \.self) { Text($0).hidden() }
                // An animated change of the title morphs the text in place.
                Text(title).contentTransition(.interpolate)
            }
            .lineLimit(1)
            .truncationMode(.tail)
            // The layout gives the title its room when it places it, so a
            // long title ends in an ellipsis.
            .frame(maxWidth: PanePill<Icon>.maxTitleWidth, alignment: .leading)
            .opacity(reveal)
        }
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityLabel ?? title))
    }
}

/// The arrow over a pill that takes clicks: a cursor rect behind the pill. It
/// takes no clicks. A pane view under the pill must not set its own cursor
/// there (`ownsPointer(at:)`).
struct ArrowCursorArea: NSViewRepresentable {
    func makeNSView(context _: Context) -> CursorView {
        CursorView()
    }

    func updateNSView(_: CursorView, context _: Context) {}

    final class CursorView: NSView {
        /// Transparent to the mouse: the pill's button gets the clicks.
        override func hitTest(_: NSPoint) -> NSView? {
            nil
        }

        override func resetCursorRects() {
            for rect in Self.capsuleRects(in: bounds) {
                addCursorRect(rect, cursor: .arrow)
            }
        }

        /// The capsule of the pill as rows of `rowHeight`, each as wide as the
        /// capsule at its middle. The click area of the pill is the capsule,
        /// so at a corner of the bounds the pane keeps the pointer, and its
        /// cursor too.
        static func capsuleRects(in bounds: NSRect) -> [NSRect] {
            let radius = min(bounds.width, bounds.height) / 2
            guard radius > 0 else { return [] }
            var rects: [NSRect] = []
            var y = bounds.minY
            while y < bounds.maxY {
                let height = min(rowHeight, bounds.maxY - y)
                let fromAxis = abs(bounds.midY - (y + height / 2))
                let inset = radius - (radius * radius - fromAxis * fromAxis).squareRoot()
                rects.append(NSRect(x: bounds.minX + inset, y: y, width: bounds.width - 2 * inset, height: height))
                y += height
            }
            return rects
        }

        static let rowHeight: CGFloat = 1

        /// The pill changes its size when it shows its title, and its place
        /// when a pill comes or goes. The rect follows each change of the frame
        /// of this view.
        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            window?.invalidateCursorRects(for: self)
        }

        override func setFrameOrigin(_ newOrigin: NSPoint) {
            super.setFrameOrigin(newOrigin)
            window?.invalidateCursorRects(for: self)
        }
    }
}

/// Puts its first subview (the icon) at the leading edge and its second (the
/// title) after it. Its width is the icon plus `reveal` of the title, and
/// not more than the proposed width (a narrow pane cuts the title with an
/// ellipsis). It is never less than the icon. `Layout` is `Animatable`:
/// `reveal` interpolates frame by frame.
private struct RevealLayout: Layout {
    var reveal: CGFloat
    var spacing: CGFloat = 4

    var animatableData: CGFloat {
        get { reveal }
        set { reveal = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let icon = subviews[0].sizeThatFits(.unspecified)
        let title = titleSize(proposal: proposal, icon: icon, subviews: subviews)
        let width = icon.width + (spacing + title.width) * reveal
        return CGSize(
            width: min(width, max(icon.width, proposal.width ?? .infinity)),
            height: max(icon.height, title.height)
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        guard subviews.count == 2 else { return }
        let icon = subviews[0].sizeThatFits(.unspecified)
        let title = titleSize(proposal: proposal, icon: icon, subviews: subviews)
        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.midY),
            anchor: .leading,
            proposal: ProposedViewSize(icon)
        )
        subviews[1].place(
            at: CGPoint(x: bounds.minX + icon.width + spacing, y: bounds.midY),
            anchor: .leading,
            proposal: ProposedViewSize(title)
        )
    }

    /// The title's own width, or the room after the icon when that is less.
    private func titleSize(proposal: ProposedViewSize, icon: CGSize, subviews: Subviews) -> CGSize {
        let ideal = subviews[1].sizeThatFits(.unspecified)
        guard let width = proposal.width else { return ideal }
        let room = max(0, width - icon.width - spacing)
        return CGSize(width: min(ideal.width, room), height: ideal.height)
    }
}

/// The flat chrome of a pill below macOS 26, in system colors. The pill is
/// over terminal text, so its fill is a material. The pill gives the font
/// and the padding.
private struct FlatPillChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .foregroundStyle(.primary)
            .background(
                Capsule()
                    .fill(.regularMaterial)
                    .overlay(Capsule().stroke(Color(nsColor: .separatorColor), lineWidth: 1))
            )
    }
}

/// Keeps the sidebar clear of the window buttons while the menu bar shows in
/// full screen (`WindowState.titleBarDrop`). A view of its own reads the
/// value, because the value changes at each frame of the slide.
struct BelowTitleBar: ViewModifier {
    @Environment(WindowState.self)
    private var windowState
    /// True for rows that scroll under the title bar: only their start moves.
    /// False for a panel, which moves as a whole.
    let scrollsUnder: Bool

    func body(content: Content) -> some View {
        content
            .padding(.top, scrollsUnder ? 0 : windowState.titleBarDrop)
            .safeAreaPadding(.top, scrollsUnder ? windowState.titleBarDrop : 0)
    }
}

private struct WindowStyler: NSViewRepresentable {
    /// Mirrors `Preferences.hideTitleBar`. The toolbar hide is SwiftUI-side
    /// (`.toolbar(.hidden, for: .windowToolbar)` in `MainWindow`); the title
    /// text is an `NSWindow` property, so it's applied here.
    var hideTitle: Bool = false
    /// The window's frame at the last quit (`WindowAppearance.setFirstFrame`).
    var savedFrame: String?
    @Binding
    var initialSidebarVisible: Bool?
    /// Called before AppKit shows this view's `NSWindow` for the first time.
    var onWindowWillFirstShow: (NSWindow) -> Void = { _ in }
    /// Whether the restore opens the window behind the user's window, and it
    /// is not there yet.
    var opensBehind: (NSWindow) -> Bool = { _ in false }
    /// Called once this view's `NSWindow` exists, and again when it goes away.
    /// The window is how a `MainWindow` identifies itself to the app: the
    /// responder chain needs an exact "is the key window one of ours" answer
    /// (#345), and the key window is what points `AppState.activeProjectID` at
    /// the right window's project.
    var onWindowAttached: (NSWindow) -> Void = { _ in }
    var onWindowBecameKey: (NSWindow) -> Void = { _ in }
    /// Whether the red close button should hide the window rather than close
    /// it — the app's one close policy (`AppDelegate.hidesInsteadOfClosing`).
    var shouldHideOnClose: (NSWindow) -> Bool = { _ in true }
    /// The red close button hid the window in place of a close.
    var onWindowHidden: (NSWindow) -> Void = { _ in }
    /// The window moved or resized — what `AppState` records as the frame the
    /// next launch reopens it at (#496).
    var onWindowFrameChanged: (NSWindow) -> Void = { _ in }
    /// The title bar of the full screen moved (`WindowState.titleBarDrop`).
    var onTitleBarDrop: (NSWindow, CGFloat) -> Void = { _, _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(initialSidebarVisible: $initialSidebarVisible)
    }

    func makeNSView(context: Context) -> NSView {
        // Style the window when AppKit puts this view in it, never on a
        // poll with a limit (see `WindowAttachmentView`). A window that is
        // not styled never registers with `AppState`, and its red close
        // button really closes it, which kills its surfaces.
        let view = WindowAttachmentView()
        let coordinator = context.coordinator
        // The attach comes after AppKit shows the window, so the window
        // stays hidden until it is restored (issues 1325 and 1447).
        view.onFirstWindow = { [savedFrame, onWindowWillFirstShow, opensBehind] window in
            onWindowWillFirstShow(window)
            WindowAppearance.holdUntilRestored(window, opensBehind: opensBehind)
            if let savedFrame { WindowAppearance.setFirstFrame(savedFrame, window: window) }
        }
        view.onAttach = { window in style(window: window, coordinator: coordinator) }
        return view
    }

    private func style(window: NSWindow, coordinator: Coordinator) {
        styleLogger.debug("WindowStyler: attached to window \(window.windowNumber, privacy: .public)")
        window.titlebarAppearsTransparent = true
        Coordinator.watchPresses()
        window.titlebarSeparatorStyle = .none
        window.tabbingMode = .disallowed
        // Let the content view extend under the titlebar so the sidebar
        // and terminal paint continuously up to the top of the window.
        // Without this the titlebar floats above the sidebar with a
        // visible boundary, which is jarring when both are translucent.
        window.styleMask.insert(.fullSizeContentView)
        window.titleVisibility = hideTitle ? .hidden : .visible
        // Before `onWindowAttached`, which restores the saved frame: from
        // here on the frame is ours to persist, not SwiftUI's autosave.
        WindowAppearance.disownFrameAutosave(window: window)
        WindowAppearance.sync(window: window)
        coordinator.syncInitialSidebarVisibility(window: window)
        coordinator.observe(window: window)
        coordinator.onWindowBecameKey = onWindowBecameKey
        coordinator.shouldHideOnClose = shouldHideOnClose
        coordinator.onWindowHidden = onWindowHidden
        coordinator.onWindowFrameChanged = onWindowFrameChanged
        coordinator.onTitleBarDrop = onTitleBarDrop
        onWindowAttached(window)
        // Record the frame it attached at (or was just restored to), so a
        // window that is never moved still reopens where it was.
        onWindowFrameChanged(window)
        // A window that opens already key never posts didBecomeKey, so
        // seed the app's notion of the frontmost project from it.
        if window.isKeyWindow { onWindowBecameKey(window) }
        // Intercept the close button to hide instead of close,
        // preserving terminal surfaces and running processes.
        coordinator.interceptClose(window: window)
    }

    func updateNSView(_ view: NSView, context: Context) {
        // Follow live setting flips. Async because SwiftUI forbids window
        // mutation from inside the update pass.
        let hide = hideTitle
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.titleVisibility = hide ? .hidden : .visible
            WindowAppearance.syncTitleBarHidden(window: window)
            WindowAppearance.syncTitleAppearance(window: window)
            context.coordinator.syncInitialSidebarVisibility(window: window)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSWindowDelegate {
        nonisolated(unsafe) private var observer: Any?
        nonisolated(unsafe) private var titleBarObserver: Any?
        nonisolated(unsafe) weak var swiftuiDelegate: (any NSWindowDelegate)?
        private var initialSidebarVisible: Binding<Bool?>
        private var didSyncInitialSidebarVisibility = false

        init(initialSidebarVisible: Binding<Bool?>) {
            self.initialSidebarVisible = initialSidebarVisible
        }

        @MainActor
        private static var pressMonitor: Any?

        /// A local monitor sees a press before AppKit's own drag starts. One
        /// serves all main windows, for the life of the app.
        @MainActor
        static func watchPresses() {
            guard pressMonitor == nil else { return }
            pressMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
                if let window = event.window, window.delegate is Coordinator {
                    WindowAppearance.suspendTitleBarTransparency(in: window, forPressAt: event.locationInWindow)
                }
                return event
            }
        }

        @MainActor
        func syncInitialSidebarVisibility(window: NSWindow) {
            guard !didSyncInitialSidebarVisibility,
                  let visible = WindowAppearance.sidebarIsVisible(window: window)
            else { return }
            didSyncInitialSidebarVisibility = true
            initialSidebarVisible.wrappedValue = visible
        }

        @MainActor
        func observe(window: NSWindow) {
            // Re-apply on config change. AppKit also rebuilds the titlebar
            // subviews on becomeMain / fullscreen transitions, so we resync
            // there too via the delegate hooks below. A system light/dark
            // switch also lands here: GhosttyApp's appearance observer posts
            // .mactermConfigDidChange so the window tint follows the resolved
            // theme (issue #38).
            observer = NotificationCenter.default.addObserver(
                forName: .mactermConfigDidChange,
                object: nil,
                queue: .main
            ) { [weak window] _ in
                guard let window else { return }
                MainActor.assumeIsolated { WindowAppearance.sync(window: window) }
            }
            // AppKit moves the title bar's own window at each frame of the
            // slide. It makes that window at the start of a full screen, so
            // the window of the buttons is read at each move.
            titleBarObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didMoveNotification,
                object: nil,
                queue: .main
            ) { [weak self, weak window] note in
                let moved = (note.object as? NSWindow).map { ObjectIdentifier($0) }
                MainActor.assumeIsolated {
                    guard let self, let window,
                          let host = window.standardWindowButton(.closeButton)?.window,
                          host !== window, moved == ObjectIdentifier(host)
                    else { return }
                    self.onTitleBarDrop(window, WindowAppearance.titleBarDrop(in: window))
                }
            }
        }

        var onWindowBecameKey: (NSWindow) -> Void = { _ in }
        var shouldHideOnClose: (NSWindow) -> Bool = { _ in true }
        var onWindowHidden: (NSWindow) -> Void = { _ in }
        var onWindowFrameChanged: (NSWindow) -> Void = { _ in }
        var onTitleBarDrop: (NSWindow, CGFloat) -> Void = { _, _ in }

        func windowDidResize(_ notification: Notification) {
            if let window = notification.object as? NSWindow { onWindowFrameChanged(window) }
            swiftuiDelegate?.windowDidResize?(notification)
        }

        func windowDidMove(_ notification: Notification) {
            if let window = notification.object as? NSWindow { onWindowFrameChanged(window) }
            swiftuiDelegate?.windowDidMove?(notification)
        }

        func windowDidBecomeKey(_ notification: Notification) {
            if let window = notification.object as? NSWindow { onWindowBecameKey(window) }
            swiftuiDelegate?.windowDidBecomeKey?(notification)
        }

        func windowDidBecomeMain(_ notification: Notification) {
            guard let window = notification.object as? NSWindow else { return }
            onWindowBecameKey(window)
            WindowAppearance.sync(window: window)
            syncInitialSidebarVisibility(window: window)
            swiftuiDelegate?.windowDidBecomeMain?(notification)
        }

        func windowWillEnterFullScreen(_ notification: Notification) {
            if let window = notification.object as? NSWindow { WindowAppearance.suspendTitleBarTransparency(in: window) }
            swiftuiDelegate?.windowWillEnterFullScreen?(notification)
        }

        func windowDidEnterFullScreen(_ notification: Notification) {
            guard let window = notification.object as? NSWindow else { return }
            WindowAppearance.sync(window: window)
            onTitleBarDrop(window, WindowAppearance.titleBarDrop(in: window))
            swiftuiDelegate?.windowDidEnterFullScreen?(notification)
        }

        func windowWillExitFullScreen(_ notification: Notification) {
            // The rows are at their windowed place before the animation.
            if let window = notification.object as? NSWindow { onTitleBarDrop(window, 0) }
            swiftuiDelegate?.windowWillExitFullScreen?(notification)
        }

        func windowDidExitFullScreen(_ notification: Notification) {
            guard let window = notification.object as? NSWindow else { return }
            WindowAppearance.sync(window: window)
            onTitleBarDrop(window, 0)
            swiftuiDelegate?.windowDidExitFullScreen?(notification)
        }

        @MainActor
        func interceptClose(window: NSWindow) {
            swiftuiDelegate = window.delegate
            window.delegate = self
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            // During app termination AppKit asks every window if it can close.
            // The "hide instead of close" trick is only for the user clicking
            // the red close button while the app keeps running — when we're
            // shutting down, let the window actually close so the process can
            // exit instead of leaving an invisible window holding the app open.
            if AppTerminationState.isTerminating { return true }
            // Only the LAST visible terminal window hides (#345); any other
            // really closes, exactly as ⌘⇧W does. Hiding a second window made
            // it a zombie — see `AppDelegate.hidesInsteadOfClosing`.
            guard shouldHideOnClose(sender) else { return true }
            onWindowHidden(sender)
            sender.orderOut(nil)
            return false
        }

        /// Forward everything else to SwiftUI's delegate
        override func responds(to aSelector: Selector!) -> Bool {
            if super.responds(to: aSelector) { return true }
            return swiftuiDelegate?.responds(to: aSelector) ?? false
        }

        override func forwardingTarget(for aSelector: Selector!) -> Any? {
            if swiftuiDelegate?.responds(to: aSelector) == true { return swiftuiDelegate }
            return super.forwardingTarget(for: aSelector)
        }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            if let titleBarObserver { NotificationCenter.default.removeObserver(titleBarObserver) }
        }
    }
}
