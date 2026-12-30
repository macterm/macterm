import AppKit

/// Inputs every `AppCommand` needs to do its work. The palette wraps its own
/// `PaletteContext` into this; menu items build it directly.
@MainActor
struct AppCommandContext {
    let appState: AppState
    let projectStore: ProjectStore
}

extension AppCommand {
    /// Whether the command acts on the tab or pane that the key window shows.
    /// On the project screen no tab shows, so it does nothing there, as in a
    /// project with no tabs (`AppState.keyWindowShowsProjectScreen`). While
    /// the target is a set of rows, the palette has no row for it
    /// (`CommandSource`): the rows of the palette are the actions of the set.
    var actsOnShownTab: Bool {
        switch self {
        case .closePane,
             .separateAllPanes,
             .pinTab,
             .separateCurrentPane,
             .splitRight,
             .splitDown,
             .splitAuto,
             .zoomPane,
             .focusLeft,
             .focusRight,
             .focusUp,
             .focusDown,
             .nextPane,
             .previousPane,
             .resizeLeft,
             .resizeRight,
             .resizeUp,
             .resizeDown,
             .movePaneLeft,
             .movePaneRight,
             .movePaneUp,
             .movePaneDown,
             .copySessionID,
             .capturePane,
             .copyMode,
             .readOnlyMode,
             .resetZoom,
             .restartSession,
             .explainOutput,
             .autofillPassword:
            true
        default:
            false
        }
    }

    /// Whether the command acts on one node of the tree (design 013 §2):
    /// Rename Tab, Rename Project and the other actions of one node. It does
    /// nothing while the target holds more than one node (§2.6).
    var actsOnOneNode: Bool {
        switch self {
        case .renameTab,
             .renameProject,
             .pinTab,
             .unpinTab,
             .separateAllPanes,
             .newProjectInside,
             .moveOutOfProject,
             .changeProjectDirectory,
             .applyLayout,
             .saveLayout:
            true
        default:
            false
        }
    }

    /// True when the command acts on one node and the target holds more.
    @MainActor
    private func targetHasMoreThanOneNode(in ctx: AppCommandContext) -> Bool {
        actsOnOneNode && ctx.appState.commandTarget(store: ctx.projectStore).count > 1
    }

    /// The input screen this command asks its value on (`PaletteInput`), or
    /// nil when it asks none or has no target. Unlike `paletteScope`, the
    /// screen is about one thing (the active tab, the current project), so
    /// it depends on the context. Its palette row enters it in place; a
    /// keybind or the menu opens the palette on it.
    @MainActor
    func inputScope(in ctx: AppCommandContext) -> PaletteScopeID? {
        guard let projectID = ctx.appState.activeProjectID, !targetHasMoreThanOneNode(in: ctx) else { return nil }
        let input: PaletteInput? = switch self {
        // The one tab of the target, or the one project: the project of
        // the target, or the project of a target of one tab
        // (`AppState.projectTarget`).
        case .renameTab:
            if case let .tab(owner, tabID) = ctx.appState.singleTarget(store: ctx.projectStore) {
                PaletteInput.renameTab(tabID, in: owner, appState: ctx.appState)
            } else {
                nil
            }
        case .renameProject:
            if case let .project(id) = singleNode(in: ctx) {
                PaletteInput.renameProject(id, appState: ctx.appState, store: ctx.projectStore)
            } else {
                nil
            }
        case .changeProjectDirectory:
            ctx.projectStore.projects.first { $0.id == projectID }.map { project in
                ctx.appState.changeProjectDirectoryInput(for: project, projectStore: ctx.projectStore)
            }
        default:
            nil
        }
        return input.map { .input($0) }
    }

    /// Returns the closure that performs this command, or nil if the command
    /// doesn't apply in the current context (e.g. tab/pane commands when no
    /// project is active).
    /// Single source of truth for execution — used by both the command
    /// palette and the menu bar so the two stay in sync.
    @MainActor
    func action(in ctx: AppCommandContext) -> (@MainActor () -> Void)? {
        if actsOnShownTab, ctx.appState.keyWindowShowsProjectScreen { return nil }
        if targetHasMoreThanOneNode(in: ctx) { return nil }
        let projectID = ctx.appState.activeProjectID
        let current = projectID.flatMap { id in ctx.projectStore.projects.first(where: { $0.id == id }) }

        switch self {
        case .newTab:
            guard let projectID else { return nil }
            return { ctx.appState.createTab(projectID: projectID, projects: ctx.projectStore.projects) }
        case .newScratchTab:
            // A tab that belongs to no project (#665). It applies with no
            // project selected too: that is the one New Tab cannot serve.
            return { ctx.appState.createScratchTab() }
        case .newPinnedTab:
            // A new tab in the pinned project. It applies with no project
            // selected too, as New Scratch Tab.
            return { ctx.appState.createPinnedTab() }
        case .closePane:
            guard let projectID else { return nil }
            return {
                if let pane = ctx.appState.focusedPane(for: projectID) {
                    ctx.appState.requestClosePane(pane.id, projectID: projectID)
                }
            }
        case .closeTab:
            // The tabs of the target (design 013 §2.1): the shown tab, or
            // the tabs of a sidebar selection. A pinned tab only closes: its
            // row stays. `requestRemove` is the one engine of Close Tab and
            // Remove Project: one dialog shape, the busy check, the counts.
            let items = ctx.appState.tabTarget(store: ctx.projectStore)
            guard !items.isEmpty else { return nil }
            return { ctx.appState.requestRemove(items, store: ctx.projectStore) }
        case .nextTab:
            return { ctx.appState.selectGlobalTab(.next, projects: ctx.projectStore.projects) }
        case .previousTab:
            return { ctx.appState.selectGlobalTab(.previous, projects: ctx.projectStore.projects) }
        // The project-scoped pair (what ctrl+]/ctrl+[ bind to by default):
        // cycling wraps within the active project's own tabs, so a keystroke
        // can never carry focus into another project the way the
        // `.nextTab`/`.previousTab` pair above does.
        case .nextTabInProject:
            guard let projectID else { return nil }
            return { ctx.appState.selectNextTab(projectID: projectID) }
        case .previousTabInProject:
            guard let projectID else { return nil }
            return { ctx.appState.selectPreviousTab(projectID: projectID) }
        case .recentTab:
            guard let projectID else { return nil }
            return { ctx.appState.cycleRecentTab(projectID: projectID) }
        // nil at either end of the list, so the palette hides the row and
        // the menu disables it.
        // The tabs of the target (of one project), or its projects (of one
        // parent) or the project of its one tab. A mixed target has no one
        // order, so it has neither.
        case .moveTabUp,
             .moveTabDown:
            let step = self == .moveTabUp ? -1 : 1
            let items = nodes(in: ctx)
            guard ctx.appState.canMove(items, step: step, store: ctx.projectStore) else { return nil }
            return { ctx.appState.move(items, step: step, store: ctx.projectStore) }
        case .renameTab,
             .renameProject:
            guard let scope = inputScope(in: ctx) else { return nil }
            return { ctx.appState.openCommandPalette(scope: scope) }
        case .pinTab:
            // The tab of the target, through the move of Move to Project
            // (`AppState.pin`). Not from the pinned project: its own tabs
            // are already pinned.
            guard case let .tab(owner, tabID) = ctx.appState.singleTarget(store: ctx.projectStore),
                  !ctx.appState.showsPinnedRecords(owner)
            else { return nil }
            return { ctx.appState.pin(tabID, fromProject: owner, store: ctx.projectStore, in: ctx.appState.keyWindow) }
        case .unpinTab:
            // The pinned tab of the target, back to its origin project.
            guard case let .tab(_, tabID) = ctx.appState.singleTarget(store: ctx.projectStore),
                  ctx.appState.pinnedRecord(tabID) != nil
            else { return nil }
            return { ctx.appState.unpinTab(tabID, projects: ctx.projectStore.projects) }
        case .separateAllPanes:
            // The palette/keybind form of the tab context menu's "Separate
            // Panes": every pane of the active tab after the first opens in
            // its own tab, shells intact. nil (hidden/fall-through) on a
            // single-pane tab — there is nothing to separate.
            guard let projectID,
                  let tab = ctx.appState.model.activeTab(of: projectID),
                  tab.splitRoot.allPanes().count > 1
            else { return nil }
            return { ctx.appState.separateTabPanes(tab.id, projectID: projectID) }
        case .separateCurrentPane:
            // Split just the focused pane out of the active tab into its own
            // tab, landing right after the source tab (mirroring where
            // "Separate All Panes" puts them). Same single-pane guard. Works
            // in the pinned project too (the separated tab is pinned from
            // birth); its destPath is only a fallback — the pane keeps its cwd.
            guard let projectID,
                  let tab = ctx.appState.model.activeTab(of: projectID),
                  tab.splitRoot.allPanes().count > 1,
                  let paneID = tab.focusedPaneID
            else { return nil }
            let index = ctx.appState.model.tabs(of: projectID).firstIndex(where: { $0.id == tab.id }).map { $0 + 1 }
            return { ctx.appState.separatePane(paneID, toProject: projectID, at: index) }
        case .splitRight:
            guard let projectID else { return nil }
            return {
                ctx.appState.splitPane(
                    direction: .horizontal,
                    projectID: projectID,
                    projects: ctx.projectStore.projects
                )
            }
        case .splitDown:
            guard let projectID else { return nil }
            return {
                ctx.appState.splitPane(
                    direction: .vertical,
                    projectID: projectID,
                    projects: ctx.projectStore.projects
                )
            }
        case .splitAuto:
            guard let projectID else { return nil }
            return { ctx.appState.autoSplitPane(projectID: projectID, projects: ctx.projectStore.projects) }
        case .zoomPane:
            guard let projectID else { return nil }
            return { ctx.appState.toggleZoom(projectID: projectID) }
        case .focusLeft:
            guard let projectID else { return nil }
            return { ctx.appState.focusPaneInDirection(.left, projectID: projectID) }
        case .focusRight:
            guard let projectID else { return nil }
            return { ctx.appState.focusPaneInDirection(.right, projectID: projectID) }
        case .focusUp:
            guard let projectID else { return nil }
            return { ctx.appState.focusPaneInDirection(.up, projectID: projectID) }
        case .focusDown:
            guard let projectID else { return nil }
            return { ctx.appState.focusPaneInDirection(.down, projectID: projectID) }
        case .nextPane:
            guard let projectID else { return nil }
            return { ctx.appState.cyclePane(forward: true, projectID: projectID) }
        case .previousPane:
            guard let projectID else { return nil }
            return { ctx.appState.cyclePane(forward: false, projectID: projectID) }
        case .resizeLeft:
            guard let projectID else { return nil }
            return { ctx.appState.resizePane(.left, projectID: projectID) }
        case .resizeRight:
            guard let projectID else { return nil }
            return { ctx.appState.resizePane(.right, projectID: projectID) }
        case .resizeUp:
            guard let projectID else { return nil }
            return { ctx.appState.resizePane(.up, projectID: projectID) }
        case .resizeDown:
            guard let projectID else { return nil }
            return { ctx.appState.resizePane(.down, projectID: projectID) }
        // nil when no pane is that way (a single-pane tab, an edge pane).
        case .movePaneLeft:
            guard let projectID, ctx.appState.canMoveFocusedPane(.left, projectID: projectID) else { return nil }
            return { ctx.appState.moveFocusedPane(.left, projectID: projectID) }
        case .movePaneRight:
            guard let projectID, ctx.appState.canMoveFocusedPane(.right, projectID: projectID) else { return nil }
            return { ctx.appState.moveFocusedPane(.right, projectID: projectID) }
        case .movePaneUp:
            guard let projectID, ctx.appState.canMoveFocusedPane(.up, projectID: projectID) else { return nil }
            return { ctx.appState.moveFocusedPane(.up, projectID: projectID) }
        case .movePaneDown:
            guard let projectID, ctx.appState.canMoveFocusedPane(.down, projectID: projectID) else { return nil }
            return { ctx.appState.moveFocusedPane(.down, projectID: projectID) }
        case .copySessionID:
            // The focused pane's zmx session name (`macterm-<slug>-<hex>`) — the
            // id `macterm session list` prints and `zmx attach` takes. Useful for
            // pointing an LLM at a pane's live output. Copies silently.
            guard let projectID, let sessionName = ctx.appState.focusedPane(for: projectID)?.sessionName else { return nil }
            return {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(sessionName, forType: .string)
            }
        case .capturePane:
            guard let projectID, let pane = ctx.appState.focusedPane(for: projectID) else { return nil }
            return { PaneScreenshot.copy(pane, appState: ctx.appState) }
        case .copyMode:
            // The mode lives on the pane's view: it reads the keys there and
            // drives the surface's selection. No surface, no mode.
            guard let projectID, let pane = ctx.appState.focusedPane(for: projectID),
                  let view = SurfaceRegistry.shared.view(of: pane)
            else { return nil }
            return { view.copyMode.toggle() }
        case .readOnlyMode:
            // The state lives in libghostty, which enforces it: the command
            // is the same `toggle_readonly` that a ghostty keybind sends.
            guard let projectID, let pane = ctx.appState.focusedPane(for: projectID),
                  let view = SurfaceRegistry.shared.view(of: pane), view.surface != nil
            else { return nil }
            return { view.sendBindingAction("toggle_readonly") }
        case .resetZoom:
            // The zoom of the focused pane's picture, a terminal or a
            // document. At 1x there is nothing to reset.
            guard let projectID, let pane = ctx.appState.focusedPane(for: projectID),
                  let content = SurfaceRegistry.shared.zoomedContent(of: pane)
            else { return nil }
            return { content.resetZoom() }
        case .restartSession:
            // The active tab, when one of its sessions runs an older build
            // than the app. Without one there is nothing to restart.
            guard let projectID, let tab = ctx.appState.model.activeTab(of: projectID),
                  ctx.appState.tabRunsOlderSession(tab)
            else { return nil }
            return { ctx.appState.requestRestartSessions(tabID: tab.id, projectID: projectID) }
        case .explainOutput:
            // The selection, or the output of the last command, of the
            // focused pane. Only where Apple's on-device model can run.
            guard OnDeviceModel.availability == .available,
                  let projectID, let pane = ctx.appState.focusedPane(for: projectID),
                  let view = SurfaceRegistry.shared.view(of: pane), view.surface != nil
            else { return nil }
            return { view.explainOutput() }
        case .previewMarkdownFile:
            // The open panel, then a split beside the focused pane, a new tab,
            // or a scratch tab with no local project (design/019 §3).
            return { ctx.appState.previewMarkdownFile() }
        case .newProject:
            return { ctx.appState.toggleCommandPalette(scope: .input(.newProject)) }
        // The tree of projects and tabs (design 013). The moves act on the
        // nodes of the target; the others act on the active project, as the
        // items of its sidebar menu do.
        case .newProjectInside:
            guard let current else { return nil }
            return { ctx.appState.newProject(inside: current, store: ctx.projectStore, in: ctx.appState.keyWindow) }
        case .moveProjectUp,
             .moveProjectDown:
            let step = self == .moveProjectUp ? -1 : 1
            let items = nodes(in: ctx)
            guard ctx.appState.canMove(items, step: step, store: ctx.projectStore) else { return nil }
            return { ctx.appState.move(items, step: step, store: ctx.projectStore) }
        case .moveToProject,
             .moveProjectToProject:
            guard let scope = paletteScope(in: ctx) else { return nil }
            return { ctx.appState.toggleCommandPalette(scope: scope) }
        case .moveOutOfProject:
            guard let current, current.parent != nil else { return nil }
            return { ctx.projectStore.moveOut(current.id) }
        case .removeProject:
            // The projects of the target: the project on its project
            // screen or of the shown tab, or the projects of a sidebar
            // selection (`AppState.projectTarget`).
            let items = ctx.appState.projectTarget(store: ctx.projectStore)
            guard !items.isEmpty else { return nil }
            return { ctx.appState.requestRemove(items, store: ctx.projectStore) }
        case .changeProjectDirectory:
            // Always there for a project, local or remote, also when the pane
            // is in the project's folder: only the screen's pane row hides
            // then.
            guard let scope = paletteScreen(in: ctx) else { return nil }
            return { ctx.appState.toggleCommandPalette(scope: scope) }
        case .applyLayout:
            // Requires an applicable central file. `.invalid` stays enabled on
            // purpose: invoking it surfaces the parse-error dialog instead of
            // failing silently. `.none`/`.emptyTabs` disable the menu item and
            // mute the palette row (see `paletteDisabledHint`).
            guard let current, current.hasFolder else { return nil }
            switch ctx.appState.projectFiles.applyState(forProjectPath: current.path, preferredSlug: ProjectSlug.slug(from: current.name)) {
            case .applicable,
                 .invalid:
                return { ctx.appState.applyLayoutPresentingError(current) }
            case .emptyTabs,
                 .none:
                return nil
            }
        case .saveLayout:
            // A layout file matches a project by its folder.
            guard let current, current.hasFolder else { return nil }
            return { Task { await ctx.appState.saveLayoutPresentingError(current, siblingProjects: ctx.projectStore.projects) } }
        case .nextProject:
            return { ctx.appState.selectNextProject(projects: ctx.projectStore.projects) }
        case .previousProject:
            return { ctx.appState.selectPreviousProject(projects: ctx.projectStore.projects) }
        case .toggleSidebar:
            return { ctx.appState.sidebarVisible.toggle() }
        case .toggleProjectMemory:
            // Only where the key window's project offers it
            // (`ProjectMemory.offersToggle`). With no action the command is
            // not in the palette or the menu, and its chord does nothing.
            let project = ctx.appState.activeProjectID.flatMap { ctx.appState.model.project($0) }
            guard ProjectMemory.offersToggle(for: project) else { return nil }
            return { ctx.appState.projectMemoryPanelVisible.toggle() }
        case .editCards:
            // Only while the key window shows a project screen and does not
            // edit it yet. Done ends the edit.
            guard let key = ctx.appState.keyWindow, key.cardEdit == nil,
                  ctx.appState.projectWithCards(in: key) != nil
            else { return nil }
            return { ctx.appState.beginEditingCards(in: key) }
        case .toggleToolbar:
            // The one preference that View → Hide Toolbar, the toolbar's own
            // menu and Settings → Appearance → Show toolbar all flip. It is
            // app-wide, so it needs no window: the chord brings the toolbar
            // back after it took the traffic lights away.
            return { Preferences.shared.hideTitleBar.toggle() }
        case .newWindow:
            return { ctx.appState.requestNewWindow() }
        case .newDesktopWidget:
            // Locked, like every widget until it is edited.
            return { ctx.appState.createDesktopWidget() }
        case .closeWindow:
            // The window the user is in, not a remembered pointer — with
            // several open, "close the window" can only mean the focused one.
            // The last one hides rather than closes, which is the invariant
            // the red close button has always kept: surfaces and their running
            // processes outlive a hidden window, and an app with a Dock icon
            // and no window at all is the #241 dead end.
            return { ctx.appState.appDelegate?.closeFocusedTerminalWindow() }
        case .toggleCommandPalette:
            return { ctx.appState.isCommandPaletteVisible.toggle() }
        case .settings:
            return { ctx.appState.requestSettings() }
        case .reloadGhosttyConfig:
            return {
                guard GhosttyApp.shared.reloadAndReport() else { return }
                ctx.appState.presentToast(String(localized: "Ghostty config reloaded"))
            }
        case .openGhosttyConfig:
            // The user's own file, in their terminal editor, the way a text
            // file from Finder opens. Seeded again first: a deleted file
            // comes back as the template on request only. A row the user
            // removed from Settings is never put back; the toast says where
            // it went, because edits to an unlisted file change nothing.
            return {
                let url = MactermConfigFile.defaultURL()
                MactermConfigFile.seedIfMissing(at: url)
                if !MactermConfigFile.isListed(url, in: Preferences.shared.ghosttyConfigSelection) {
                    ctx.appState.presentToast(
                        String(localized: "This file is not in your config files. Add it in Settings → General → Ghostty Config.")
                    )
                }
                ctx.appState.appDelegate?.finderServices.openTextFiles([url.path])
            }
        case .toggleQuickTerminal:
            return { QuickTerminalService.shared.toggle() }
        case .autofillPassword:
            // Only while the focused pane is at a prompt with a saved
            // password; a nil action lets the chord reach the terminal and
            // hides the palette row.
            guard PasswordPromptMonitor.shared.canAutofillFocused else { return nil }
            return { PasswordPromptMonitor.shared.autofillFocused() }
        case .passwordManager:
            // The master switch covers on-demand filling too.
            guard Preferences.shared.passwordManagerEnabled else { return nil }
            return { ctx.appState.toggleCommandPalette(scope: .passwords) }
        case .files:
            guard let current, Self.filesUnavailableReason(for: current) == nil else { return nil }
            return { ctx.appState.toggleCommandPalette(scope: .files) }
        case .capturePaletteScreenshot:
            return { PaletteScreenshot.capture(appState: ctx.appState) }
        case .whatsNew:
            return { ctx.appState.showWhatsNew() }
        case .checkForUpdate:
            // Always present in the palette; the guard only no-ops when a check
            // is already in flight (canCheckForUpdates flips false during one).
            return {
                guard Updater.shared.canCheckForUpdates else { return }
                Updater.shared.checkForUpdates()
            }
        }
    }

    /// Why this command shows muted-but-visible in the palette, or nil when it
    /// should follow the default rule (hidden when `action(in:)` is nil).
    /// Only "Apply Layout" opts in: a missing or tab-less project file is a
    /// state worth *seeing* in the palette — hiding the command entirely would
    /// read as a bug, and the hint says what's missing. The menu bar item
    /// keeps the plain disabled look either way.
    @MainActor
    func paletteDisabledHint(in ctx: AppCommandContext) -> String? {
        // Off by the master switch: say where it is rather than vanish.
        if self == .passwordManager {
            return Preferences.shared.passwordManagerEnabled ? nil : String(localized: "Turned off in Settings → Password Manager")
        }
        if self == .files || self == .explainOutput { return unavailableNotice(in: ctx) }
        guard self == .applyLayout,
              let projectID = ctx.appState.activeProjectID,
              let current = ctx.projectStore.projects.first(where: { $0.id == projectID })
        else { return nil }
        switch ctx.appState.projectFiles.applyState(forProjectPath: current.path, preferredSlug: ProjectSlug.slug(from: current.name)) {
        case .none:
            return String(localized: "No layout file for this project")
        case .emptyTabs:
            return String(localized: "The layout file declares no tabs")
        case .applicable,
             .invalid:
            return nil
        }
    }

    /// What a keybind says, as a toast, when it fires while this command
    /// doesn't apply — for a command whose being unavailable is news (the
    /// project is remote) rather than a context that plainly isn't there. nil lets the chord fall through to the terminal, as every
    /// other inapplicable binding does.
    @MainActor
    func unavailableNotice(in ctx: AppCommandContext) -> String? {
        // A Mac that cannot run the model gets no notice: the command is
        // simply not there. One where Apple Intelligence is off is told how.
        if self == .explainOutput {
            return OnDeviceModel.availability == .notReady
                ? String(localized: "Turn on Apple Intelligence in System Settings to explain output")
                : nil
        }
        guard let projectID = ctx.appState.activeProjectID,
              let current = ctx.projectStore.projects.first(where: { $0.id == projectID })
        else { return nil }
        switch self {
        case .files: return Self.filesUnavailableReason(for: current)
        default: return nil
        }
    }

    /// The glyph of the command's palette row, also when the row is muted:
    /// the pill glyph of the built-in screen that it opens. An input screen
    /// has none.
    var paletteIcon: PaletteIcon? {
        paletteScope?.pill.icon
    }

    /// The palette screen that this command opens now: a built-in screen
    /// (`paletteScope(in:)`), or the input screen that it asks its value
    /// on (`inputScope(in:)`). Nil when the command opens no screen.
    @MainActor
    func paletteScreen(in ctx: AppCommandContext) -> PaletteScopeID? {
        paletteScope(in: ctx) ?? inputScope(in: ctx)
    }

    /// Why `project` has no Files screen, or nil when it has one: the index
    /// walks the project's folder on the local file system. A remote
    /// project's files aren't on it, and a project with no folder (design
    /// 013, `Project.hasFolder`) has nothing to walk.
    @MainActor
    static func filesUnavailableReason(for project: Project) -> String? {
        if project.isRemote {
            return String(localized: "The Files screen is not available for remote projects")
        }
        if !project.hasFolder {
            return String(localized: "The Files screen is not available for a project with no folder")
        }
        return nil
    }

    /// The names of the project path that `paletteSubtitle` is, or nil: the
    /// project that a node command acts on. The row draws them with a dim
    /// separator (`ProjectPathText`).
    @MainActor
    func paletteSubtitlePath(in ctx: AppCommandContext) -> [String]? {
        guard actsOnNodes, case let .project(id) = singleNode(in: ctx), let project = ctx.projectStore.row(id) else { return nil }
        return SidebarTree.names(of: project, in: ctx.projectStore)
    }

    /// Secondary line for an *enabled* palette row. Only "Apply Layout" uses
    /// it: when several files that are *this project's own* (its slug owns the
    /// filename) declare its path, the lookup picks one — say which, so a
    /// hand-authored duplicate doesn't read as "my edits don't apply". A
    /// sibling project's file on the same directory is not a duplicate and is
    /// left out.
    @MainActor
    func paletteSubtitle(in ctx: AppCommandContext) -> String? {
        if actsOnNodes {
            // The node that the command acts on, so that the row says which
            // (design 013 §2.2): a tab offers the actions of its project
            // too, and their row names that project.
            return singleNode(in: ctx).flatMap { ctx.appState.displayName(of: $0, store: ctx.projectStore) }
        }
        guard self == .applyLayout,
              let projectID = ctx.appState.activeProjectID,
              let current = ctx.projectStore.projects.first(where: { $0.id == projectID })
        else { return nil }
        let slug = ProjectSlug.slug(from: current.name)
        let mine = ctx.appState.projectFiles.matches(forProjectPath: current.path)
            .filter { ProjectSlug.owns(filename: $0.url.lastPathComponent, slug: slug) }
        guard mine.count > 1 else { return nil }
        let ignored = mine.dropFirst().map(\.url.lastPathComponent).joined(separator: ", ")
        return String(localized: "Using \(mine[0].url.lastPathComponent) and ignoring the duplicate \(ignored)")
    }

    /// The title that the palette and the menu bar show now: the title
    /// for the nodes of the target (`title(for:)`). `title` is the
    /// name in Keymaps and Shortcuts.
    @MainActor
    func title(in ctx: AppCommandContext) -> String {
        switch self {
        case .closeTab,
             .removeProject,
             .moveToProject,
             .moveProjectToProject,
             .moveTabUp,
             .moveTabDown,
             .moveProjectUp,
             .moveProjectDown: break
        default: return title
        }
        return title(for: nodes(in: ctx))
    }

    /// The title of the command for the nodes `items`. Close Tab, Remove
    /// Project, the moves up and down and the moves to a project count a
    /// set of more than one node ("Close 2 Tabs", "Move 2 Projects Down").
    /// The palette gives it the command target, the sidebar's menu the
    /// rows it opens on (`SidebarMenu`), so that both say the same words.
    @MainActor
    func title(for items: [SidebarItem]) -> String {
        switch self {
        case .moveToProject,
             .moveProjectToProject:
            // A move names the selected rows, as Remove does (Ethan,
            // ui-review 0697: "Move Tab to Project should say how many
            // items"): a project and its own tab are "Move 2 Items to
            // Project", although the tab goes with the project.
            return items.isEmpty ? title : Self.moveToProjectTitle(for: items)
        default:
            break
        }
        let count = items.count
        guard count > 1 else { return title }
        return switch self {
        case .closeTab,
             .removeProject: Self.removeTitle(for: items)
        case .moveTabUp: String(localized: "Move \(count) Tabs Up")
        case .moveTabDown: String(localized: "Move \(count) Tabs Down")
        case .moveProjectUp: String(localized: "Move \(count) Projects Up")
        case .moveProjectDown: String(localized: "Move \(count) Projects Down")
        default: title
        }
    }

    /// The title of Remove for the nodes `items`: Close Tab or Remove
    /// Project for one node, else the count of a set of tabs, of projects,
    /// or of both.
    static func removeTitle(for items: [SidebarItem]) -> String {
        let count = items.count
        let tabs = items.count(where: \.isTab)
        if count <= 1 { return tabs == 1 ? AppCommand.closeTab.title : AppCommand.removeProject.title }
        if tabs == count { return String(localized: "Close \(count) Tabs") }
        if tabs == 0 { return String(localized: "Remove \(count) Projects") }
        return String(localized: "Remove \(count) Items")
    }

    /// The title of a move to a project for the selected rows `nodes`: the
    /// command's own title for one node of its kind, else the count of tabs
    /// only, projects only, or tabs and projects. The pill of the Move to
    /// Project screen uses it too (`PaletteScopeID.pill`), so the pill names
    /// the row that opened it.
    static func moveToProjectTitle(for nodes: [SidebarItem]) -> String {
        let count = nodes.count
        if nodes.allSatisfy(\.isTab) {
            return count > 1 ? String(localized: "Move \(count) Tabs to Project") : moveToProject.title
        }
        if !nodes.contains(where: \.isTab) {
            return count > 1 ? String(localized: "Move \(count) Projects into Project") : moveProjectToProject.title
        }
        return String(localized: "Move \(count) Items to Project")
    }

    /// Whether the command acts on nodes of the tree, so that its palette
    /// row names the one node as its subtitle.
    private var actsOnNodes: Bool {
        switch self {
        case .closeTab,
             .removeProject,
             .renameTab,
             .renameProject,
             .moveTabUp,
             .moveTabDown,
             .moveProjectUp,
             .moveProjectDown,
             .moveToProject,
             .moveProjectToProject: true
        default: false
        }
    }

    /// The nodes that the command acts on now (Ethan, ui-review 0673): the
    /// tabs of the target for a tab action, the projects of the target (or
    /// the project of its one tab) for a project action, and for Move Tab to
    /// Project the target when it holds a tab.
    @MainActor
    private func nodes(in ctx: AppCommandContext) -> [SidebarItem] {
        let state = ctx.appState, store = ctx.projectStore
        return switch self {
        case .closeTab,
             .renameTab,
             .moveTabUp,
             .moveTabDown: state.tabTarget(store: store)
        case .removeProject,
             .renameProject,
             .moveProjectUp,
             .moveProjectDown: state.projectTarget(store: store)
        case .moveToProject: state.moveToProjectTarget(store: store)
        case .moveProjectToProject: state.moveProjectToProjectTarget(store: store)
        default: []
        }
    }

    /// The one node that the command acts on, or nil for none or more.
    @MainActor
    private func singleNode(in ctx: AppCommandContext) -> SidebarItem? {
        let items = nodes(in: ctx)
        return items.count == 1 ? items.first : nil
    }
}
