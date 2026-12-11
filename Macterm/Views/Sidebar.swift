import os
import SwiftUI
import UniformTypeIdentifiers

private let logger = Logger(subsystem: appBundleID, category: "Sidebar")

/// A sidebar row's content region extends past the selection highlight's
/// trailing edge. A short label never reaches out there, but content that
/// fills the row — split segments, the merge drop slot, a fading title —
/// does, and reads as overflowing the highlight. Every row applies this
/// trailing inset at its root so all of them stop at the same edge.
private let rowTrailingInset: CGFloat = 10

/// The hit box of a project row's hover-revealed new-tab action.
private let projectActionSize: CGFloat = 18

/// Gap between a project's title and that action.
private let projectActionGap: CGFloat = 4

/// The action's inset from the row's trailing edge — NEGATIVE, because it
/// deliberately sits past `rowTrailingInset` rather than inside it.
///
/// That inset exists to stop row *content* reading as overflowing the
/// selection highlight, and a trailing accessory is not content: the List
/// draws each row's background (the highlight) well past the line content
/// stops at, and that strip is exactly where a trailing control belongs.
/// Respecting the inset instead stranded the plus short of the row's visual
/// end with an empty gutter to its right.
///
/// The target is the row's own visual right end: the trailing edge of the
/// selection highlight the List draws behind a selected row. That is what
/// the eye reads as where the row stops, and it sits a few points past the
/// content region — hence the negative inset. The overhang is MEASURED
/// against a selected tab row's capsule, because SwiftUI exposes no metric
/// for a List row's background insets; deriving it from `rowTrailingInset`
/// instead put the action's box a full half-width past the highlight.
private let sidebarRowHighlightOverhang: CGFloat = 3

private let projectActionTrailingInset: CGFloat = -sidebarRowHighlightOverhang

/// The title's trailing inset while the action is revealed. `max` is the
/// contract, not a nicety: the title yields room ONLY if the action's box
/// would otherwise reach back over it, and can never end up WIDER on hover
/// than at rest. With the metrics above the box does reach back over the
/// content stop line, so a revealed title yields 9pt and takes it straight
/// back — and if the action ever moves far enough right to clear that line
/// on its own, this collapses to `rowTrailingInset` and the title stops
/// moving at all, without anything else needing to change.
private let projectActionRevealedInset: CGFloat = max(
    rowTrailingInset,
    projectActionTrailingInset + projectActionSize + projectActionGap
)

/// How the reveal is animated. Matches `PaneDragDrop`'s hover treatment.
private let projectActionRevealAnimation: Animation = .easeInOut(duration: 0.12)

@MainActor
enum SidebarLayoutMetrics {
    /// The strip above the rows: the space of the `List`'s idle Pin Tab
    /// band, so the rows start where they did.
    static let topStripHeight: CGFloat = 8
}

/// Keeps the sidebar footer above scrolling rows, using the native macOS 26
/// scroll-edge fade when available.
private extension View {
    @ViewBuilder
    func sidebarSafeAreaBar(
        isPresented: Bool,
        paintsFallbackBackground: Bool,
        @ViewBuilder content: () -> some View
    ) -> some View {
        if isPresented {
            if #available(macOS 26.0, *) {
                safeAreaBar(edge: .bottom, spacing: 0) {
                    content()
                }
            } else {
                safeAreaInset(edge: .bottom, spacing: 0) {
                    content()
                        .background {
                            if paintsFallbackBackground { MactermTheme.bg }
                        }
                }
            }
        } else {
            self
        }
    }
}

/// In-app drag payload for a sidebar tab row. Carries the tab's identity plus
/// its source project so a drop can tell a same-project reorder from a
/// cross-project move. `TerminalTab` itself is a live reference type (owns
/// surfaces) and must never be encoded/serialized — only these two UUIDs
/// travel, and the drop looks the tab back up by id.
struct MovableTab: Codable, Transferable {
    let tabID: UUID
    let sourceProjectID: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .mactermTab)
    }
}

/// In-app drag payload for a sidebar project header — the project's id.
/// Project reordering is driven by this drag rather than `List`'s `.onMove`,
/// because `.onMove` puts the whole List in reorder mode and hijacks the tab
/// rows' `.draggable` gesture (so tab drag-and-drop never fired). With both
/// projects and tabs on the Transferable path, they coexist.
struct MovableProject: Codable, Transferable {
    let projectID: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .mactermProject)
    }
}

extension UTType {
    static let mactermTab = UTType(exportedAs: "com.thdxg.macterm.tab-move")
    static let mactermProject = UTType(exportedAs: "com.thdxg.macterm.project-move")
}

/// Import-side union of the drag payloads a project HEADER accepts, so a
/// single view can accept all of them through ONE `.dropDestination`. This
/// exists because stacking two `.dropDestination`s (one per payload type) on
/// the same view is non-deterministic: only one of the two registrations
/// wins, and which one flips with unrelated view changes — measured live, the
/// project header accepted project drops in one build and silently rejected
/// them in the next. Never stack drop destinations; widen the payload instead.
/// Import-only: drags still lift as `MovableTab`/`MovableProject` (their
/// `CodableRepresentation` is JSON, which is what the decoders here parse) or,
/// for a pane, as the raw UUID bytes an `NSDraggingSession` writes.
enum SidebarDropItem: Transferable {
    case tab(MovableTab)
    case project(MovableProject)
    case pane(MovablePane)

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .mactermTab) { data in
            try .tab(JSONDecoder().decode(MovableTab.self, from: data))
        }
        DataRepresentation(importedContentType: .mactermProject) { data in
            try .project(JSONDecoder().decode(MovableProject.self, from: data))
        }
        DataRepresentation(importedContentType: .mactermPaneID) { data in
            guard let pane = MovablePane(payload: data) else {
                throw CocoaError(.coderInvalidValue)
            }
            return .pane(pane)
        }
    }
}

struct SidebarContent: View {
    @Environment(AppState.self)
    private var appState
    /// This window's selection (#345) — the sidebar belongs to one window, so
    /// every "which project" question it asks is about that window, not about
    /// whichever one happens to be frontmost.
    @Environment(WindowState.self)
    private var windowState
    @Environment(ProjectStore.self)
    private var projectStore
    @AppStorage(Preferences.Keys.showNewProjectButton)
    private var showNewProjectButton: Bool
    @AppStorage(Preferences.Keys.showProjectNewTabButton)
    private var showProjectNewTabButton: Bool
    /// True while the footer is in the bottom accessory of the sidebar's
    /// split view item (`SidebarFooterAccessory`), in place of the
    /// SwiftUI bar.
    @State
    private var footerInAccessory = false
    @Bindable
    private var presentation: SidebarPresentationState
    private let isInteractive: Bool
    private let paintsFallbackFooterBackground: Bool
    private let forcesScrollEdgeEffects: Bool

    init(
        presentation: SidebarPresentationState,
        isInteractive: Bool,
        paintsFallbackFooterBackground: Bool = true,
        forcesScrollEdgeEffects: Bool = false
    ) {
        self.presentation = presentation
        self.isInteractive = isInteractive
        self.paintsFallbackFooterBackground = paintsFallbackFooterBackground
        self.forcesScrollEdgeEffects = forcesScrollEdgeEffects
    }

    var body: some View {
        outlineRows
            // The strip above the rows. A drag on it goes to the outline
            // view, which pins the tab (issue 0732,
            // `SidebarOutlineScrollView`).
            .safeAreaInset(edge: .top, spacing: 0) {
                Color.clear.frame(height: SidebarLayoutMetrics.topStripHeight)
            }
        .sidebarSafeAreaBar(
            isPresented: showNewProjectButton && !footerInAccessory,
            paintsFallbackBackground: paintsFallbackFooterBackground
        ) {
            SidebarFooter(padding: SidebarFooter.barPadding, onNewProject: openNewProjectScreen)
        }
        .onChange(of: orderedItems, initial: true) { _, items in
            presentation.orderedItems = items
        }
        .onChange(of: presentation.selection) { _, items in
            // A change of the selection ends the hold of the last tab that
            // the user selected, unless it holds the selected tab. A tab
            // that the user selects now holds below. A tab that the window
            // shows by other means (Cmd-1, a new tab) then takes the keys.
            appState.endSidebarHold(unlessOn: items, in: windowState)
            // Navigation follows a single selection only. A multi-selection is
            // for bulk actions (delete), so it must not yank the active project
            // or tab around as rows are added to the selection.
            guard isInteractive, items.count == 1, let item = items.first else { return }
            switch item {
            case let .project(projectID):
                guard let project = projectStore.projects.first(where: { $0.id == projectID }) else { return }
                appState.showProjectScreen(project, in: windowState)
            case let .tab(projectID, tabID):
                appState.holdSidebarKeys(onTab: tabID, of: projectID, in: windowState)
                // A pinned row: loaded → select; unloaded → restore from
                // its declaration.
                if let project = appState.model.project(projectID) {
                    appState.showTab(tabID, of: project, in: windowState)
                }
            }
        }
        .onChange(of: windowState.activeProjectID) {
            // `WindowState` opens the section of the new project itself.
            syncSelection()
        }
        .onChange(of: activeTabID) {
            syncSelection()
        }
        .onAppear {
            syncSelection()
        }
        // A folder dropped anywhere on the sidebar opens as a project. Over
        // everything, including the rows' own drop targets, which it can't
        // disturb: it takes file drags only (see `SidebarFolderDropTarget`).
        .overlay {
            SidebarFolderDropTarget(isEnabled: isInteractive) { paths in
                openDroppedFolders(paths)
            }
        }
    }

    /// True in the overlay sidebar when it shows the footer: the outline
    /// view's rows end at the footer. The overlay's footer has no
    /// background. AppKit blurs rows under a footer only in a split view
    /// item's accessory (`SidebarFooterAccessory`).
    private var rowsStopAtFooter: Bool {
        forcesScrollEdgeEffects && showNewProjectButton
    }

    /// The rows in our own outline view (design 016, step 1). The same rows
    /// as the `List`, with no drags and no menus yet. The rows scroll under
    /// the toolbar, the pin strip and the footer, as the `List`'s do. The
    /// first row starts at the safe area, with no `topContentMargin`: with it
    /// the rows were 3.5 pt lower than the `List`'s (ui-review 0793).
    private var outlineRows: some View {
        GeometryReader { proxy in
            SidebarOutline(
                roots: outlineRoots,
                selection: presentation.selection,
                expanded: windowState.expandedRows,
                insets: EdgeInsets(
                    top: proxy.safeAreaInsets.top,
                    leading: 0,
                    bottom: rowsStopAtFooter ? 0 : proxy.safeAreaInsets.bottom,
                    trailing: 0
                ),
                row: { outlineRow($0) },
                passesMouse: { item, point, bounds in
                    switch item {
                    case let .project(id):
                        presentation.isRenaming(.project(id))
                            || (isInteractive && showProjectNewTabButton && point.x >= bounds.maxX - SidebarProjectAction.trailingZone)
                    case let .tab(_, tabID):
                        presentation.isRenaming(.tab(tabID))
                    }
                },
                onSelect: { presentation.selection = $0 },
                onExpand: { id, open in
                    if open {
                        windowState.expandedRows.insert(id)
                    } else {
                        windowState.expandedRows.remove(id)
                    }
                },
                title: { outlineTitle($0) },
                menu: { outlineMenu(for: $0) },
                onRename: { item in
                    guard isInteractive else { return }
                    switch item {
                    case let .project(id): requestProjectRename(id)
                    case let .tab(_, tabID): requestTabRename(tabID)
                    }
                },
                scrollPosition: presentation.scrollPosition,
                onScroll: { top in
                    guard isInteractive else { return }
                    presentation.scrollPosition = top
                },
                drag: isInteractive ? outlineDrag : nil
            )
            .ignoresSafeArea(edges: rowsStopAtFooter ? .top : .all)
        }
        .background {
            if #available(macOS 26.0, *) {
                let state = appState
                SidebarFooterAccessory(
                    footer: AnyView(SidebarFooter(padding: SidebarFooterAccessory.footerPadding) {
                        state.openCommandPalette(scope: .input(.newProject))
                    }),
                    isOn: showNewProjectButton,
                    isInstalled: $footerInAccessory
                )
            }
        }
    }

    /// The drops on the outline view (design 016, step 3). The outline
    /// view decides the place (`SidebarDropRule`); these calls move the
    /// model, as the `List`'s drop destinations do.
    private var outlineDrag: SidebarOutlineDrag {
        SidebarOutlineDrag(
            pinnedProject: appState.model.projects.first { $0.sidebar == .top }?.id ?? Self.noPinnedProject,
            canSeparate: { paneID in
                (appState.model.locate(pane: paneID)?.tab.splitRoot.allPanes().count ?? 0) > 1
            },
            perform: { item, landing in performOutlineDrop(item, at: landing) }
        )
    }

    /// Moves a dragged row or pane to the place that the outline view showed.
    /// The place names the row after it, so the offset is that row's index in
    /// the model now. False when the target project is gone.
    private func performOutlineDrop(_ item: SidebarDropItem, at landing: SidebarDropLanding) -> Bool {
        switch (landing, item) {
        case let (.pinned(before), .tab(tab)):
            receivePinnedTabDrop(tab, at: SidebarOutlineDrag.offset(before: before, in: appState.pinnedRecords.map(\.id)))
        case let (.pinned(before), .pane(pane)):
            let offset = SidebarOutlineDrag.offset(before: before, in: appState.pinnedRecords.map(\.id))
            appState.separatePaneIntoPinned(pane.paneID, atRecordIndex: offset)
        case let (.tabs(projectID, before), .tab(tab)):
            guard let project = appState.model.project(projectID) else { return false }
            let offset = SidebarOutlineDrag.offset(before: before, in: appState.model.tabs(of: projectID).map(\.id))
            receiveTabDrop([tab], into: project, at: offset)
        case let (.tabs(projectID, before), .pane(pane)):
            guard let project = appState.model.project(projectID) else { return false }
            let offset = SidebarOutlineDrag.offset(before: before, in: appState.model.tabs(of: projectID).map(\.id))
            receivePaneDrop([pane], into: project, at: offset)
        case let (.scratch(before), _):
            // The same move as a drop among the scratch rows of the `List`.
            // The first scratch tab makes the hidden project.
            guard let id = appState.ensureScratchProject() else { return false }
            return performOutlineDrop(item, at: .tabs(project: id, before: before))
        case let (.projects(parent, before), .project(dragged)):
            let offset = SidebarOutlineDrag.offset(before: before, in: projectStore.children(of: parent).map(\.id))
            guard projectStore.move(dragged.projectID, into: parent, at: offset) else { return false }
            if let parent { windowState.expandedRows.insert(parent) }
        default:
            return false
        }
        return true
    }

    /// The rows of the outline view, in the order of the `List`.
    private var outlineRoots: [SidebarOutlineNode] {
        SidebarOutlineNode.roots(
            pinned: appState.pinnedRecords.map { .tab(projectID: pinnedID, tabID: $0.id) },
            projects: SidebarTree.nodes(in: projectStore),
            tabs: { appState.model.tabs(of: $0).map(\.id) },
            scratch: showsBottomRows
                ? bottomProject.map { bottom in appState.model.tabs(of: bottom.id).map { .tab(projectID: bottom.id, tabID: $0.id) } } ?? []
                : []
        )
    }

    /// The content of one row of the outline view: the same view as the
    /// `List`'s row, with the model in its environment (a hosting view has
    /// no environment of its own).
    private func outlineRow(_ item: SidebarItem) -> AnyView {
        let content = switch item {
        case let .project(id):
            if let project = projectStore.row(id) {
                AnyView(projectHeaderLabel(project: project))
            } else {
                AnyView(EmptyView())
            }
        case let .tab(projectID, tabID):
            if let index = appState.pinnedRecords.firstIndex(where: { $0.id == tabID }) {
                AnyView(pinnedRowLabel(record: appState.pinnedRecords[index], index: index))
            } else if let project = appState.model.project(projectID),
                      let index = appState.model.tabs(of: projectID).firstIndex(where: { $0.id == tabID })
            {
                AnyView(tabRowLabel(tab: appState.model.tabs(of: projectID)[index], index: index, project: project))
            } else {
                AnyView(EmptyView())
            }
        }
        return AnyView(
            content
                .environment(appState)
                .environment(windowState)
                .environment(projectStore)
        )
    }

    /// Folders dropped on the sidebar: a project each, the last selected in
    /// this window and scrolled into view — new projects go to the end of the
    /// list, which may be well below the fold.
    private func openDroppedFolders(_ paths: [String]) {
        guard let project = appState.openProjects(atPaths: paths, store: projectStore, in: windowState) else { return }
        windowState.expandedRows.insert(project.id)
        presentation.scrollPosition = .project(project.id)
    }

    // MARK: - Pinned rows

    /// The content of a pinned row, in the `List` and in the outline view.
    private func pinnedRowLabel(record: PinnedTabRecord, index: Int) -> some View {
        Group {
            if let tab = appState.pinnedTabs.first(where: { $0.id == record.id }) {
                // The shared row with the pin as its fixed icon — pinned rows
                // have no project section around them, so the pin is what
                // says which rows these are.
                SidebarTabRow(
                    tab: tab,
                    index: index + 1,
                    iconSymbolOverride: PinnedTabs.iconSymbol,
                    presentation: presentation,
                    isInteractive: isInteractive,
                    onRename: { newName in
                        appState.setTabTitle(tab, title: newName.isEmpty ? nil : newName)
                    }
                )
            } else {
                // Unloaded: the sessions ended (a close, or their own death).
                // The row stays; selecting it restores from the layout.
                Label {
                    FadingText(record.displayTitle)
                        .foregroundStyle(.secondary)
                } icon: {
                    // The pin stays as-is — the row is still pinned, it just
                    // isn't running; the dimming is what says so. Swapping in
                    // `pin.slash` read as "unpinned", which is the one thing
                    // closing a pinned tab never does.
                    Image(systemName: PinnedTabs.iconSymbol)
                        .foregroundStyle(.tertiary)
                }
                .help("Not running. Select it to restore it from its saved layout.")
            }
        }
        .padding(.trailing, rowTrailingInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// A tab dropped at a pinned insertion offset (the ForEach's native
    /// drop slot): from a project → pin there; from within the pinned
    /// rows → reorder (`reorderPinnedTab` speaks the same pre-removal offset).
    private func receivePinnedTabDrop(_ item: MovableTab, at offset: Int) {
        if appState.pinnedRecord(item.tabID) != nil {
            appState.reorderPinnedTab(item.tabID, toIndex: offset)
        } else {
            appState.pinTab(item.tabID, fromProject: item.sourceProjectID, toRecordIndex: offset)
        }
    }

    private func tabCount(of project: Project) -> Int {
        appState.model.tabs(of: project.id).count
    }

    /// The content of a tab row, in the `List` and in the outline view.
    private func tabRowLabel(tab: TerminalTab, index tabIndex: Int, project: Project) -> some View {
        SidebarTabRow(
            tab: tab,
            index: tabIndex + 1,
            // A scratch row has no project section around it, so its icon
            // says which rows these are, as the pin does for pinned rows.
            iconSymbolOverride: project.sidebar == .bottom ? ScratchTabs.iconSymbol : nil,
            presentation: presentation,
            isInteractive: isInteractive,
            projectColor: project.color,
            onRename: { newName in
                appState.setTabTitle(tab, title: newName.isEmpty ? nil : newName)
            }
        )
        .padding(.trailing, rowTrailingInset)
        // Stretch to the full row and make every point hit-testable: without
        // this, the drag grab area hugs the label's intrinsic width instead
        // of covering the whole row.
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// The content of a project row, in the `List` and in the outline view.
    private func projectHeaderLabel(project: Project) -> some View {
        SidebarProjectHeader(
            project: project,
            presentation: presentation,
            isInteractive: isInteractive,
            onRename: { appState.renameProject(project.id, to: $0, store: projectStore) },
            onNewTab: { createTab(in: project) }
        )
    }

    /// Every visible row that can be selected, in visual order, mirroring
    /// the `List` body: the pinned records, then the project tree
    /// (`SidebarTree.selectableItems`), then the scratch rows. Published to
    /// `presentation` so a shift-click on a row title can resolve the range
    /// between two rows — the List keeps its own copy of this order for the
    /// clicks it still handles itself.
    private var orderedItems: [SidebarItem] {
        let pinned = pinnedID
        var items: [SidebarItem] = appState.pinnedRecords.map {
            .tab(projectID: pinned, tabID: $0.id)
        }
        items += SidebarTree.selectableItems(
            SidebarTree.nodes(in: projectStore),
            expanded: windowState.expandedRows,
            tabs: { appState.model.tabs(of: $0).map(\.id) }
        )
        if let bottom = bottomProject, showsBottomRows {
            items.append(contentsOf: appState.model.tabs(of: bottom.id).map { .tab(projectID: bottom.id, tabID: $0.id) })
        }
        return items
    }

    /// The project of the top section (`sidebar: top`, Pinned), whose rows
    /// are the pinned records. The app makes it with the first record
    /// (`ensurePinnedProject`); before that, no row names it.
    private var pinnedID: UUID {
        appState.model.projects.first { $0.sidebar == .top }?.id ?? Self.noPinnedProject
    }

    /// The id of the rows of pinned records while the model has no pinned
    /// project: one fixed value, so the rows keep their identity.
    private static let noPinnedProject = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    /// The project of the bottom section (`sidebar: bottom`, Scratch Tabs,
    /// #665): its tabs are flat rows below the tree.
    private var bottomProject: Project? {
        appState.model.projects.first { $0.sidebar == .bottom }
    }

    /// Whether the bottom rows are drawn: see `body`.
    private var showsBottomRows: Bool {
        guard let bottom = bottomProject else { return false }
        return !appState.model.tabs(of: bottom.id).isEmpty || windowState.activeProjectID == bottom.id
    }

    private var activeTabID: UUID? {
        guard let pid = windowState.activeProjectID else { return nil }
        // This window's tab, not the project's: that is the key window's.
        return appState.selectedTab(for: pid, in: windowState)?.id
    }

    /// Apply a tab drag-and-drop. `index` is the insertion slot within the
    /// destination project's tab list (nil = append, used by header drops). A
    /// drop from the same project reorders; a drop from another project moves
    /// the live tab (surfaces and shells intact) into this one. SwiftUI can
    /// deliver more than one payload, so each is applied in order.
    private func receiveTabDrop(_ items: [MovableTab], into project: Project, at index: Int?) {
        for item in items {
            if item.sourceProjectID == project.id {
                if let index {
                    appState.reorderTab(item.tabID, inProject: project.id, toIndex: index)
                }
            } else {
                appState.moveTab(
                    item.tabID,
                    from: item.sourceProjectID,
                    to: project.id,
                    destPath: project.path,
                    toIndex: index
                )
            }
        }
        windowState.expandedRows.insert(project.id)
    }

    /// Apply a pane drag-and-drop: the pane leaves its split tree and becomes
    /// its own tab in this project, at `index` (nil = append, used by header
    /// drops). The `Pane` object — and its live surface and shell — is reused,
    /// the same as the Separate Current Pane command, which calls the same
    /// `AppState.separatePane`. Dragging a tab's ONLY pane here is a no-op:
    /// it already is its own tab, and moving it to another project is what
    /// dragging its sidebar row does.
    private func receivePaneDrop(_ items: [MovablePane], into project: Project, at index: Int?) {
        for item in items {
            appState.separatePane(
                item.paneID,
                toProject: project.id,
                destPath: project.path,
                at: index
            )
        }
        windowState.expandedRows.insert(project.id)
    }

    private func syncSelection() {
        openParentsOfActiveProject()
        guard let pid = windowState.activeProjectID,
              let tabID = activeTabID
        else {
            presentation.selection = windowState.activeProjectID.map { [.project($0)] } ?? []
            return
        }
        let desired: Set<SidebarItem> = [.tab(projectID: pid, tabID: tabID)]
        if presentation.selection != desired { presentation.selection = desired }
    }

    /// A selected project inside a closed parent stays selected, and its
    /// parents open, so that its row shows.
    private func openParentsOfActiveProject() {
        guard let pid = windowState.activeProjectID else { return }
        for id in SidebarTree.parentsToOpen(for: pid, in: projectStore) where !windowState.expandedRows.contains(id) {
            windowState.expandedRows.insert(id)
        }
    }

    // MARK: - Context menu

    private func project(of row: SidebarMenuRow) -> Project? {
        guard case let .project(id) = row.items.first else { return nil }
        return projectStore.row(id)
    }

    /// The outline view's context menu (design 016, step 2): the same rows
    /// and actions as `contextMenu(for:)`, as AppKit menu items.
    private func outlineMenu(for items: Set<SidebarItem>) -> [NSMenuItem] {
        let order = presentation.orderedItems
        let sorted = items.sorted { (order.firstIndex(of: $0) ?? .max) < (order.firstIndex(of: $1) ?? .max) }
        let rows = SidebarMenu.rows(for: sorted, appState: appState, store: projectStore)
        guard !rows.isEmpty || !items.isEmpty else {
            // Right-click on empty space.
            return [
                SidebarOutlineMenu.submenu(String(localized: "New Project"), items: [
                    SidebarOutlineMenu.item(String(localized: "Local Folder…")) { openNewProjectScreen() },
                    SidebarOutlineMenu.item(String(localized: "Remote Machine…")) {
                        appState.openCommandPalette(scope: .remoteHosts)
                    },
                ]),
                SidebarOutlineMenu.item(String(localized: "New Scratch Tab")) { appState.createScratchTab() },
            ]
        }
        return rows.compactMap(outlineMenuItem)
    }

    /// One row of `SidebarMenu` as an AppKit menu item.
    private func outlineMenuItem(_ row: SidebarMenuRow) -> NSMenuItem? {
        switch row.kind {
        case .divider:
            return .separator()
        case let .command(command):
            return SidebarOutlineMenu.item(row.title, isEnabled: row.isEnabled) { run(command, on: row.items) }
        case let .move(_, destinations):
            let targets = destinations.compactMap { id in
                projectStore.row(id).map { target in
                    SidebarOutlineMenu.item(SidebarTree.pathName(of: target, in: projectStore)) {
                        appState.moveNodes(row.items, to: id, store: projectStore, in: windowState)
                    }
                }
            }
            return SidebarOutlineMenu.submenu(row.title, items: targets)
        case .moveToScratchTabs:
            return SidebarOutlineMenu.item(row.title) {
                if case let .tab(projectID, tabID) = row.items.first {
                    appState.moveToScratchTabs(tabID, from: projectID, store: projectStore, in: windowState)
                }
            }
        case .remove:
            return SidebarOutlineMenu.item(row.title) { removeSelection(Set(row.items)) }
        case .color:
            guard let project = project(of: row) else { return nil }
            return SidebarOutlineMenu.colorItem(selection: project.color) { color in
                projectStore.setColor(id: project.id, to: color)
            }
        }
    }

    /// The words of a row of the outline view: its title as the row shows
    /// it, for type-select and VoiceOver.
    private func outlineTitle(_ item: SidebarItem) -> String {
        switch item {
        case let .project(id):
            return projectStore.row(id)?.name ?? ""
        case let .tab(projectID, tabID):
            if let record = appState.pinnedRecord(tabID) {
                return appState.pinnedTabs.first { $0.id == tabID }?.sidebarRowTitle ?? record.displayTitle
            }
            return appState.model.tabs(of: projectID).first { $0.id == tabID }?.sidebarRowTitle ?? ""
        }
    }

    /// The action of a command row of the sidebar's menu, on the rows that
    /// the menu opened on (not the command target of the palette).
    private func run(_ command: AppCommand, on items: [SidebarItem]) {
        switch (command, items.first) {
        case let (.renameTab, .tab(_, tabID)?):
            requestTabRename(tabID)
        case let (.renameProject, .project(id)?):
            requestProjectRename(id)
        case (.moveTabUp, _),
             (.moveProjectUp, _):
            appState.move(items, step: -1, store: projectStore)
        case (.moveTabDown, _),
             (.moveProjectDown, _):
            appState.move(items, step: 1, store: projectStore)
        case let (.pinTab, .tab(projectID, tabID)?):
            appState.pin(tabID, fromProject: projectID, store: projectStore, in: windowState)
        case let (.unpinTab, .tab(_, tabID)?):
            // A loaded tab moves back to its origin project, nothing
            // killed; an unloaded record is forgotten (how a dead row is
            // removed).
            appState.unpinTab(tabID, projects: projectStore.projects)
        case let (.separateAllPanes, .tab(projectID, tabID)?):
            // #227: every pane after the first opens in its own tab, shells
            // intact.
            appState.separateTabPanes(tabID, projectID: projectID)
        case let (.newTab, .project(id)?):
            if let project = projectStore.row(id) { createTab(in: project) }
        case let (.newProjectInside, .project(id)?):
            if let project = projectStore.row(id) { newProject(inside: project) }
        case let (.moveOutOfProject, .project(id)?):
            projectStore.moveOut(id)
        default:
            break
        }
    }

    /// Shared by the context menu and its optional hover shortcut.
    private func createTab(in project: Project) {
        appState.selectProject(project, in: windowState)
        appState.createTab(projectID: project.id, projects: projectStore.projects)
        windowState.expandedRows.insert(project.id)
    }

    /// Remove the rows of a menu, one row or a set
    /// (`AppState.requestRemove(_:in:store:)`).
    private func removeSelection(_ items: Set<SidebarItem>) {
        appState.requestRemove(items, in: windowState, store: projectStore)
    }

    /// The New Project screen in this window's palette.
    private func openNewProjectScreen() {
        appState.openCommandPalette(scope: .input(.newProject))
    }

    /// New Project Inside: the folder panel, and the new project is a child
    /// of `parent`, which opens with the projects above it, so that the new
    /// row shows.
    private func newProject(inside parent: Project) {
        appState.newProject(inside: parent, store: projectStore, in: windowState)
    }

    private func requestProjectRename(_ projectID: UUID) {
        appState.requestProjectRename(projectID, in: windowState)
    }

    private func requestTabRename(_ tabID: UUID) {
        appState.requestTabRename(tabID, in: windowState)
    }
}

/// The new-tab action of a project header (`SidebarProjectHeader`).
enum SidebarProjectAction {
    /// The trailing width of a project row that belongs to the action: a
    /// press there does not start a drag of the row (`RowHoverTracker`),
    /// and in the outline view it goes to the action, not to the row
    /// (`SidebarHostingCell`).
    static let trailingZone = projectActionRevealedInset

    /// Whether the action shows: the preference is on, the row is live, and
    /// the pointer is on it.
    static func isRevealed(isInteractive: Bool, isEnabled: Bool, isHovered: Bool) -> Bool {
        isInteractive && isEnabled && isHovered
    }
}

/// A project's `DisclosureGroup` label: the ordinary project row, plus an
/// optional new-tab button revealed while the pointer rests on the row.
///
/// Three things here are load-bearing, all of them learned from this
/// feature's first cut (PR #331), which left the sidebar visibly corrupt.
///
/// **The reveal is a value change, never a branch.** Nothing is reserved at
/// rest — an idle row is laid out exactly as it was before this feature, and
/// on hover the title yields 22pt and takes it straight back. What matters is
/// HOW: the whole difference between revealed and idle is a padding number,
/// an opacity and a hit-test flag, all read off one `isRevealed` Bool. There
/// is not a single `if` in the view tree.
///
/// That distinction is the entire bug this feature shipped with the first
/// time. Expressing the reveal as a `@ViewBuilder` if/else makes a
/// `_ConditionalContent` whose two branches are different types, and this
/// view is a `List` row carrying `.tag` and a `.dropDestination`. Swapping
/// branches does not re-layout the row — it tears the subtree down and builds
/// a new one, and the `NSTableView` under the outline reuses row views across
/// the churn: duplicated project rows, a tab row's icon drawn over a project
/// title, tab rows under a collapsed project. It also reset `FadingText`'s
/// `@State` width measurements every pointer crossing, so the title
/// re-measured from zero and re-decided its own fade under the pointer, and
/// restarted `SidebarProjectRow`'s `@FocusState` and rename `.task`. A
/// changing WIDTH costs none of that: same view, same identity, one more
/// layout pass, and `FadingText` simply re-reads a container that genuinely
/// did get narrower.
///
/// **Hover comes from an `NSTrackingArea`, never `.onHover`.** This codebase
/// has retired `.onHover` twice: it lags on fast pointer motion
/// (`CommandPalette`) and leaks its exit when the view leaves the hierarchy
/// mid-hover (`SplitTreeView`, which replaced it with a tracking area). A
/// dropped exit is what stuck the button on a row the pointer had left and
/// kept it off the row the pointer was on.
///
/// **The hover state lives here, not on `SidebarContent`.** Held one level up
/// it was read inside the `List` builder, so a single pointer crossing
/// invalidated the pinned section, every project, and every tab row.
private struct SidebarProjectHeader: View {
    let project: Project
    @Bindable
    var presentation: SidebarPresentationState
    let isInteractive: Bool
    let onRename: (String) -> Void
    let onNewTab: () -> Void
    @AppStorage(Preferences.Keys.showProjectNewTabButton)
    private var showProjectNewTabButton: Bool
    @State
    private var isHovered = false
    /// A press on the row outside the action: it can start a drag of the
    /// row, and the drag image must not show the action.
    @State
    private var isPressed = false

    /// Whether the action occupies the row at all. A user who turns the
    /// preference off pays none of its width — which is why this branch is
    /// allowed to restructure the row and the hover state is not.
    /// The action is showing: the preference is on, the row is live, and the
    /// pointer is on it. Every difference between a revealed row and an idle
    /// one is driven off this ONE Bool as a numeric value — a padding, an
    /// opacity, a hit-test flag — never as a branch in the view tree.
    private var isRevealed: Bool {
        SidebarProjectAction.isRevealed(
            isInteractive: isInteractive,
            isEnabled: showProjectNewTabButton,
            isHovered: isHovered && !isPressed
        )
    }

    var body: some View {
        SidebarProjectRow(
            project: project,
            presentation: presentation,
            isInteractive: isInteractive,
            onRename: onRename
        )
        // Stretch to the full row so the drag grab area (and the drop band in
        // the background of the enclosing header) covers the whole row, not
        // just the label's intrinsic width — same treatment as the tab rows.
        .frame(maxWidth: .infinity, alignment: .leading)
        // The action's room opens ONLY while revealed; at rest the title keeps
        // the ordinary row inset and is laid out precisely as it was before
        // this feature. The title yields 14pt to the pointer and takes it
        // straight back.
        .padding(.trailing, isRevealed ? projectActionRevealedInset : rowTrailingInset)
        // Overlaid at the trailing edge rather than placed in an `HStack`, so
        // the button's own position is fixed and only the TITLE's inset
        // moves — and applied OUTSIDE the title's inset, which is what puts
        // it at the row's right end instead of a rowTrailingInset gutter's
        // width short of it. Under an idle row it sits, invisible and inert,
        // over the title's last few points, which costs that title nothing:
        // a zero-opacity overlay takes no space and answers no clicks.
        .overlay(alignment: .trailing) { newTabButton }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HiddenInSidebarDragImage {
            RowHoverTracker(
                isHovered: $isHovered,
                isPressed: $isPressed,
                pressExcludesTrailing: projectActionRevealedInset
            )
        })
        // No animation when a press hides the action: the outline view
        // takes the drag image of the row when the drag begins.
        .animation(isPressed ? nil : projectActionRevealAnimation, value: isRevealed)
    }

    private var newTabButton: some View {
        Button(action: onNewTab) {
            Image(systemName: "plus")
                .font(.callout.weight(.medium))
                .frame(width: projectActionSize, height: projectActionSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .opacity(isRevealed ? 1 : 0)
        // Opacity alone still hit-tests in SwiftUI, and this button sits ON
        // the title: without this an idle row would hand its last 18pt of
        // title — a click meant to select or rename the project — to a button
        // nobody can see.
        .allowsHitTesting(isRevealed)
        .padding(.trailing, projectActionTrailingInset)
        .help("New Tab")
        // Left reachable by VoiceOver at all times: a pointer-only
        // affordance is no affordance for a keyboard or VoiceOver user, and
        // hit testing and accessibility are separate gates.
        .accessibilityLabel("New Tab in \(project.name)")
    }
}

private struct SidebarProjectRow: View {
    let project: Project
    @Bindable
    var presentation: SidebarPresentationState
    let isInteractive: Bool
    let onRename: (String) -> Void
    @Environment(AppState.self)
    private var appState
    @FocusState
    private var focused: Bool
    /// `.increased` on a selected row of a focused list (`remoteMark`).
    @Environment(\.backgroundProminence)
    private var backgroundProminence
    @Environment(\.isSidebarOutlineRow)
    private var isOutlineRow
    @Environment(\.controlActiveState)
    private var activeState

    /// The untagged folder in the outline view, as the `List` draws the icon
    /// of a sidebar `Label`: the system accent color (System Settings →
    /// Appearance) while the window is active, dim while it is not, and the
    /// row's own color on a selected row of a focused outline view.
    private var outlineFolderStyle: AnyShapeStyle {
        if backgroundProminence == .increased { return AnyShapeStyle(.primary) }
        return activeState == .inactive ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint)
    }

    private var renameTarget: SidebarRenameTarget { .project(project.id) }

    /// The host of a remote project whose panes are plain ssh shells: the
    /// user declined the server, or the host has no build. The row shows it,
    /// so the pane prints no line about it (`RemoteHosts.plainDestinations`).
    private var plainHost: String? {
        guard let remote = remoteHost, RemoteHosts.shared.plainDestinations.contains(remote.destination) else { return nil }
        return remote.host
    }

    /// The host of a remote project (#104): its panes run there over ssh.
    private var remoteHost: (host: String, destination: String)? {
        guard case let .remote(user, host, _) = ProjectPath.remote(from: project.path) else { return nil }
        return (host, HostCommands.destination(user: user, host: host))
    }

    /// `network`, or `network.slash` while the host cannot be reached: a
    /// pane of the project lost its connection (`Pane.isDisconnected`),
    /// or the host's roaming link hears nothing (`RemoteHosts.quietDestinations`).
    /// The slashed symbol has the failure color. On a selected row of a
    /// focused list the selection has the accent color, and red is hard to
    /// see on it. There, the slashed symbol has the primary style of the row,
    /// as the project name has. The mark is bold on that row, so the glyph
    /// and the weight show the lost state. Both symbols stay in the layout
    /// with the same weight and only one is visible. So the mark after it
    /// does not move.
    private func remoteMark(host: String, destination: String) -> some View {
        let lost = appState.model.tabs(of: project.id).contains { $0.splitRoot.allPanes().contains(where: \.isDisconnected) }
            || RemoteHosts.shared.quietDestinations.contains(destination)
        let help = lost
            ? String(
                localized: "Connection to \(host) lost",
                comment: "Help of the sidebar mark on a remote project whose connection to its host stopped."
            )
            : String(
                localized: "Remote project on \(host)",
                comment: "Help of the sidebar mark on a remote project."
            )
        let onProminentSelection = backgroundProminence == .increased
        return ZStack {
            Image(systemName: "network")
                .foregroundStyle(.secondary)
                .opacity(lost ? 0 : 1)
            Image(systemName: "network.slash")
                .foregroundStyle(onProminentSelection ? AnyShapeStyle(.primary) : AnyShapeStyle(MactermTheme.failure))
                .opacity(lost ? 1 : 0)
        }
        .font(.caption2)
        .fontWeight(onProminentSelection ? .bold : nil)
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(help)
    }

    @ViewBuilder
    private var titleContent: some View {
        if isInteractive, presentation.isRenaming(renameTarget) {
            TextField(String(), text: $presentation.renameText)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit { commit() }
                .onExitCommand { cancelRename() }
                .onAppear { focused = true }
        } else {
            HStack(spacing: 4) {
                FadingText(project.name)
                if let remote = remoteHost {
                    remoteMark(host: remote.host, destination: remote.destination)
                }
                if let host = plainHost {
                    Image(systemName: "exclamationmark.circle")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .help(String(
                            localized: "Macterm has no server on \(host). Shells of this project stop when the connection stops.",
                            comment: "Help of the sidebar mark on a remote project whose host has no Macterm server."
                        ))
                }
            }
        }
    }

    var body: some View {
        Label {
            titleContent
        } icon: {
            // Only when tagged: forcing a color on an untagged row
            // would flatten the styling AppKit gives a selected row.
            if let color = project.color {
                TabRowIcon(symbol: "folder", index: 1)
                    .foregroundStyle(MactermTheme.color(for: color))
            } else if isOutlineRow {
                TabRowIcon(symbol: "folder", index: 1)
                    .foregroundStyle(outlineFolderStyle)
            } else {
                TabRowIcon(symbol: "folder", index: 1)
            }
        }
        .task(id: appState.renamingProjectID) {
            if appState.renamingProjectID == project.id { beginRename() }
        }
    }

    private func beginRename() {
        guard isInteractive else { return }
        presentation.beginRename(
            renameTarget,
            text: project.name
        )
        appState.renamingProjectID = nil
    }

    private func commit() {
        guard let draft = presentation.completeRename(renameTarget) else { return }
        let text = draft.text.trimmingCharacters(in: .whitespaces)
        if !text.isEmpty { onRename(text) }
        appState.restoreFocusToActivePane()
    }

    private func cancelRename() {
        guard presentation.cancelRename(renameTarget) else { return }
        appState.restoreFocusToActivePane()
    }
}

private struct SidebarTabRow: View {
    let tab: TerminalTab
    let index: Int
    /// Fixed icon overriding the user's `tabIconSymbol` preference — the
    /// pinned rows pass "pin" so the icon itself marks the row's kind.
    var iconSymbolOverride: String?
    @Bindable
    var presentation: SidebarPresentationState
    let isInteractive: Bool
    /// The owning project's color tag, drawn on whatever glyph this row's
    /// icon slot holds — and on nothing at all when it holds none, since a
    /// tab row never carries a stripe. Nil for an untagged project and for
    /// the pinned rows, which belong to none.
    var projectColor: ProjectColor?
    let onRename: (String) -> Void
    @Environment(AppState.self)
    private var appState
    @AppStorage(Preferences.Keys.tabIconSymbol)
    private var tabIconSymbol: String
    @FocusState
    private var focused: Bool

    private var renameTarget: SidebarRenameTarget { .tab(tab.id) }

    @ViewBuilder
    private var titleContent: some View {
        if isInteractive, presentation.isRenaming(renameTarget) {
            TextField(tab.autoTitle, text: $presentation.renameText)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit { commit() }
                .onExitCommand { cancelRename() }
                .onAppear { focused = true }
        } else {
            TabRowTitle(tab: tab)
            }
    }

    /// The icon of a drag image (`SidebarRowDragImage`). It takes the
    /// place of the whole glyph: no agent logo and no badge.
    @Environment(\.sidebarDragIconSymbol)
    private var dragIconSymbol

    /// The effective icon symbol: the override wins over the preference.
    private var iconSymbol: String {
        iconSymbolOverride ?? tabIconSymbol
    }

    /// The project tag's color, or nil when the project is untagged — which
    /// is what leaves an untagged row exactly as it was, agent logos in their
    /// brand colors included.
    @MainActor
    private var tagColor: Color? {
        projectColor.map { MactermTheme.color(for: $0) }
    }

    /// The icon's style: the tag when tagged, else the hierarchical
    /// `.secondary` the row has always used. `AnyShapeStyle` because the two
    /// arms are different style types — a `??` would bind the whole
    /// expression to `Color` and silently swap `HierarchicalShapeStyle`
    /// (which resolves against a selected row's own foreground) for the fixed
    /// `Color.secondary`, changing every UNTAGGED row.
    @MainActor
    private var iconStyle: AnyShapeStyle {
        tagColor.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary)
    }

    var body: some View {
        Group {
            if let dragIconSymbol {
                Label {
                    titleContent
                } icon: {
                    Image(systemName: dragIconSymbol)
                        .foregroundStyle(.secondary)
                }
            } else if iconSymbol == Preferences.noIcon {
                Label {
                    titleContent
                } icon: {
                    // `TabGlyph` draws nothing when "None" leaves no live
                    // signal to show, which is what this branch needs: an
                    // invisible Image would still reserve the Label's icon
                    // column, nudging the title right of every other
                    // icon-less row.
                    TabGlyph(tab: tab, index: index, symbolOverride: iconSymbol, tint: tagColor)
                }
                .labelStyle(.titleAndIcon)
            } else {
                Label {
                    titleContent
                } icon: {
                    TabGlyph(tab: tab, index: index, symbolOverride: iconSymbol, tint: tagColor)
                }
            }
        }
        .onChange(of: appState.renamingTabID) { _, id in
            if id == tab.id { beginRename() }
        }
    }

    private func beginRename() {
        guard isInteractive else { return }
        presentation.beginRename(
            renameTarget,
            text: tab.customTitle ?? "",
            originalCustomTitle: tab.customTitle
        )
        appState.renamingTabID = nil
    }

    private func commit() {
        guard let draft = presentation.completeRename(renameTarget) else { return }
        let text = draft.text.trimmingCharacters(in: .whitespaces)
        let newCustomTitle: String? = text.isEmpty ? nil : text
        if newCustomTitle != draft.originalCustomTitle {
            onRename(text)
        }
        appState.restoreFocusToActivePane()
    }

    private func cancelRename() {
        guard presentation.cancelRename(renameTarget) else { return }
        appState.restoreFocusToActivePane()
    }
}

/// The New Project button at the foot of the sidebar: the New Project
/// screen of the palette (a typed path, a remote spec, or Select in Finder).
struct SidebarFooter: View {
    /// The `List`'s footer, a SwiftUI bar. The edges pad the label's
    /// *layout* box, whose slack differs for each edge. The leading side
    /// bearing of the `plus` symbol pushes its ink about 4.5 pt in, the line
    /// box ends about 0.5 pt below the text's descender, and the cap height
    /// starts about 3.5 pt below the top of the box. Measured on a build,
    /// 16/20 puts the ink an equal 20.5 pt off the left and the bottom
    /// edges, and a top of 17 puts it 20.5 pt below the separator line at
    /// the top of the bar (ui-review 0807: 36 put it 39.5 pt below).
    static let barPadding = EdgeInsets(top: 17, leading: 16, bottom: 20, trailing: 16)

    let padding: EdgeInsets
    let onNewProject: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onNewProject) {
                Label("New Project", systemImage: "plus")
                    .font(.body)
            }
            .buttonStyle(.borderless)
            .fixedSize()
            Spacer()
        }
        .padding(padding)
    }
}

/// A tab row's display title, shared by project and pinned rows so the two
/// render identically. #227: an unnamed split of 2-3 panes reads as multiple
/// tabs sharing one row — one chromeless title segment per pane, divided by
/// hairlines so adjacent titles don't read as one run-on name. A custom
/// title still wins (the user named the whole tab), and four or more panes
/// won't fit legibly, so that row collapses back to a single title with the
/// pane count (see `sidebarRowTitle`). The segments are a TITLE variant, not
/// their own labels: the row carries one tab icon regardless.
private struct TabRowTitle: View {
    let tab: TerminalTab

    var body: some View {
        if tab.customTitle == nil, (2 ... 3).contains(tab.splitRoot.allPanes().count) {
            HStack(spacing: 10) {
                ForEach(Array(tab.splitRoot.allPanes().enumerated()), id: \.element.id) { i, pane in
                    if i > 0 { Divider() }
                    FadingText(pane.sidebarSegmentTitle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } else {
            FadingText(tab.sidebarRowTitle)
        }
    }
}
