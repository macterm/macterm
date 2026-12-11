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
    static let topContentMargin: CGFloat = 4
    static let idlePinDropHeight: CGFloat = 8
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

    @ViewBuilder
    func sidebarScrollEdgeEffects(enabled: Bool) -> some View {
        if enabled {
            if #available(macOS 26.0, *) {
                scrollEdgeEffectStyle(.soft, for: .bottom)
            } else {
                self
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

extension MovableProject {
    /// The project of the last project drag that began in this app. A
    /// `.draggable` payload is lazy: the drag pasteboard can have the type
    /// but not yet the data while the drag is on a header. The header reads
    /// this instead (`SidebarDropTarget`).
    static var lastDragged: UUID? {
        lastDraggedStore.withLock { $0 }
    }

    private static let lastDraggedStore = OSAllocatedUnfairLock<UUID?>(initialState: nil)

    /// The payload of a project header's drag. SwiftUI calls it when the
    /// drag begins, and it records the project.
    static func beginDrag(_ id: UUID) -> MovableProject {
        lastDraggedStore.withLock { $0 = id }
        return MovableProject(projectID: id)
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

/// The narrower union the tab-list ForEach accepts: a tab (reorder/move) or a
/// pane (separate into a new tab), both of which want the insertion offset the
/// ForEach reports. Deliberately NOT `SidebarDropItem` — including the project
/// payload here would make a project drag target the tab rows, which is the
/// state the header comment calls out as broken at this outline level: the
/// drop slot would appear inside a section a project can't land in. The
/// two unions are separate views' payloads, not stacked destinations.
enum TabSlotDropItem: Transferable {
    case tab(MovableTab)
    case pane(MovablePane)

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .mactermTab) { data in
            try .tab(JSONDecoder().decode(MovableTab.self, from: data))
        }
        DataRepresentation(importedContentType: .mactermPaneID) { data in
            guard let pane = MovablePane(payload: data) else {
                throw CocoaError(.coderInvalidValue)
            }
            return .pane(pane)
        }
    }
}

/// The union that the `ForEach` of the projects inside a project accepts
/// while the drop guard is on (`SidebarPresentationState.hasProjectDropSlots`):
/// a project goes to the drop slot, and a tab or a pane goes after the last
/// tab of that project. Without the guard, that `ForEach` takes
/// `TabSlotDropItem`, which refuses projects. Keep the two in step.
enum ProjectSlotDropItem: Transferable {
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
    /// The hidden key of design 016: our own outline view in place of the
    /// `List` (`SidebarOutline`).
    @AppStorage(Preferences.Keys.sidebarOutline)
    private var usesOutline: Bool
    /// True while the footer is in the bottom accessory of the sidebar's
    /// split view item (`SidebarFooterAccessory`), in place of the
    /// SwiftUI bar.
    @State
    private var footerInAccessory = false
    @Bindable
    private var presentation: SidebarPresentationState
    /// A tab or pane drag on this copy of the sidebar opens the pin band
    /// while no tab is pinned (`PinTabDropZone`).
    @State
    private var pinDrag = PinDragPresence()
    /// The project whose header holds a drag that a drop puts into it. Its
    /// row shows the drop highlight (`SidebarRowDropHighlight`).
    @State
    private var dropTargetProject: UUID?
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
        Group {
            if usesOutline {
                outlineRows
            } else {
                listRows
            }
        }
        // The pin drop zone: a strip above the list. It lives OUTSIDE the
        // List on purpose — a plain view's `.dropDestination` has none of the
        // outline view's drop hazards (see the notes inside the List body),
        // and it exists even with zero pinned rows, so the FIRST pin can be a
        // drag too. It draws its "Pin Tab" band only in that case, during a
        // tab or pane drag. With a pinned row, the insertion line shows the
        // slot.
        .safeAreaInset(edge: .top, spacing: 0) {
            if usesOutline {
                // The outline view has no Pin Tab band (Ethan, UI review
                // 0844). The strip keeps its idle height, so the rows do not
                // move. A drag on it goes to the outline view, which pins
                // the tab (issue 0732, `SidebarOutlineScrollView`).
                Color.clear.frame(height: SidebarLayoutMetrics.idlePinDropHeight)
            } else {
                pinDropZone
            }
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
            // Whatever collapses the sidebar to a single row becomes the row a
            // later shift-click extends from — a native click on a row's icon
            // or padding, a title click, or `syncSelection` after a tab switch.
            // Watching the selection rather than writing the anchor at each
            // click site is what keeps ours and AppKit's the same row.
            if items.count == 1 { presentation.selectionAnchor = items.first }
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
        // A drag over the rows shows AppKit's insertion line at the drop
        // slot. A project drag shows it only at the slots of projects.
        .background {
            // The top-level rows: the pinned rows, the projects, then the
            // scratch rows. A project drag has no slot among the pinned rows.
            // The guard is for the `List`'s outline view only: the probe
            // must never find our own outline view.
            if !usesOutline {
                SidebarDragFeedback(
                    branches: OutlineDropGuard.Branches(
                        types: [NSPasteboard.PasteboardType(UTType.mactermProject.identifier)],
                        topLevelCount: projectStore.children(of: nil).count,
                        trailingCount: showsBottomRows ? bottomProject.map { appState.model.tabs(of: $0.id).count } ?? 0 : 0
                    ),
                    isGuarded: $presentation.hasProjectDropSlots,
                    onRowDrag: handleRowDrag,
                    onOutline: { presentation.listOutline = $0 }
                )
            }
        }
    }

    /// The pin drop strip of the `List`: same handlers as the drop slot,
    /// fixed at the first slot, so the strip and the line are one operation.
    private var pinDropZone: some View {
        PinTabDropZone(
            showsBand: appState.pinnedRecords.isEmpty,
            isDragOnSidebar: pinDrag.isActive,
            onTargetChange: { pinDrag.set(.strip, holds: $0) },
            onPinTab: {
                pinDrag.reset()
                receivePinnedTabDrop($0, at: 0)
            },
            onPinPane: {
                pinDrag.reset()
                appState.separatePaneIntoPinned($0.paneID, atRecordIndex: 0)
            }
        )
    }

    /// A drag on the `List`'s rows: a tab or a pane opens the pin band
    /// while no tab is pinned.
    private func handleRowDrag(_ event: OutlineDropGuard.RowDrag) {
        switch event {
        case let .over(pasteboard):
            pinDrag.set(.rows, holds: PinDragPresence.isPinnable(pasteboard))
        case .exited:
            pinDrag.set(.rows, holds: false)
        case .ended:
            pinDrag.reset()
            dropTargetProject = nil
        }
    }

    /// The rows as a SwiftUI `List`, the default until the outline view
    /// (`SidebarOutline`, design 016) has every part of it.
    private var listRows: some View {
        List(selection: $presentation.selection) {
            // Pinned tabs live above every project as flat rows (no header,
            // no disclosure), wrapped in a headerless Section so their ForEach
            // sits inside a container — mirroring the tab ForEach below, whose
            // `.dropDestination` drop slot works there while the same
            // API on a BARE top-level ForEach crashes the outline accept (see
            // the project ForEach's notes below). The drop mechanism is the
            // native drop slot, exactly like a project's tab list: the
            // ForEach reports the insertion offset, a drop pins (or reorders /
            // separates a pane) at that slot, and rows carry NO destinations
            // of their own (a row-level target would kill the line — see
            // `tabRow`). The always-available target — and the ONLY one when
            // no pinned rows exist yet — is the pin drop zone strip above the
            // list (see `PinTabDropZone`).
            Section {
                ForEach(Array(appState.pinnedRecords.enumerated()), id: \.element.id) { index, record in
                    pinnedRow(record: record, index: index)
                }
                .dropDestination(for: TabSlotDropItem.self) { items, offset in
                    for item in items {
                        switch item {
                        case let .tab(tab):
                            receivePinnedTabDrop(tab, at: offset)
                        case let .pane(pane):
                            // The offset counts RECORDS (unloaded rows
                            // included) — the pinned-aware API owns the
                            // conversion to the live-tab index.
                            appState.separatePaneIntoPinned(pane.paneID, atRecordIndex: offset)
                        }
                    }
                }
            }
            // The project tree (design 013): each project is a disclosure
            // of its tabs and then of the projects inside it. A project
            // dropped among the top-level rows goes to that slot. Only with
            // the drop guard: see the notes at the end of this body.
            let nodes = SidebarTree.nodes(in: projectStore)
            if presentation.hasProjectDropSlots, !nodes.isEmpty {
                ForEach(nodes) { node in
                    projectSection(node)
                }
                .dropDestination(for: MovableProject.self) { items, offset in
                    receiveProjectSlotDrop(items, into: nil, at: offset)
                }
            } else {
                ForEach(nodes) { node in
                    projectSection(node)
                }
            }
            // Scratch tabs (#665) live below every project as flat rows, the
            // mirror of the pinned rows above: no header, and no separator.
            // Their icon (`ScratchTabs.iconSymbol`) is what says which rows
            // these are, as the pin does above. They follow the last project
            // at the List's own row spacing: a Section around them added its
            // gap, about 13 pt, above the first row. Drawn only while there
            // are scratch tabs, or while this window shows the scratch project (the
            // user closed the last scratch tab and is still there). The
            // `.dropDestination` drop slot works on this bare ForEach:
            // its rows are flat, not the DisclosureGroups that crash the
            // project ForEach's accept (see the notes below).
            //
            // With the drop guard, the slot above the first scratch row is the
            // slot after the last top-level project (`OutlineDropGuard`
            // gives a project drag no other scratch slot). A project dropped
            // there goes to the end of the top level.
            if let bottom = bottomProject, showsBottomRows, presentation.hasProjectDropSlots {
                bottomRows(bottom)
                    .dropDestination(for: ProjectSlotDropItem.self) { items, offset in
                        for item in items {
                            switch item {
                            case let .project(dragged):
                                receiveProjectSlotDrop([dragged], into: nil, at: projectStore.children(of: nil).count)
                            case let .tab(tab):
                                receiveSlotDrop([.tab(tab)], into: bottom, at: offset)
                            case let .pane(pane):
                                receiveSlotDrop([.pane(pane)], into: bottom, at: offset)
                            }
                        }
                    }
            } else if let bottom = bottomProject, showsBottomRows {
                bottomRows(bottom)
                    .dropDestination(for: TabSlotDropItem.self) { items, offset in
                        receiveSlotDrop(items, into: bottom, at: offset)
                    }
            }
            // A project drag lands in one of two places: on a header, inside
            // that project (see `projectHeader`), or in a drop slot among
            // projects, at the line (the project `ForEach`s). The slots exist
            // only while `OutlineDropGuard` is on the outline view
            // (`hasProjectDropSlots`). AppKit proposes the slots between tab
            // rows for a project drag; the guard moves each proposal to the
            // nearest project slot and never proposes a slot that SwiftUI
            // crashes on (an item with no rows, a closed item). Without the
            // guard there is no insertion path for projects, for these
            // reasons, each verified live:
            // - `.onMove` puts the List in reorder mode and hijacks the tab
            //   rows' `.draggable` (tab drag-and-drop never fired).
            // - `.dropDestination(for:)` on this OUTER ForEach (whose rows
            //   are DisclosureGroups) AND the legacy `.onInsert(of:)` both
            //   crash identically on drop inside SwiftUI's outline machinery
            //   (OutlineListCoordinator.outlineView(_:acceptDrop:…) →
            //   HeterogeneousCollection.element(at:) assertion; macOS 27).
            //   The insertion LINE renders fine during the hover — it is the
            //   accept that dies. With the guard, a fake drag on a hosted List
            //   (`SidebarDragFeedbackTests`) drops at each slot of the guard
            //   with no crash. That List is smaller than this one, so a
            //   ui-review checks this List. SwiftUI crashes on a slot in an
            //   item with no rows. The guard never proposes one.
            // - A List-level catch-all never fires: the outline view claims
            //   every drag over the sidebar, so unhandled drops don't bubble
            //   to enclosing views.
        }
        // A single list-level context menu instead of one per row: the native
        // multi-select menu. Its closure receives the exact set the menu should
        // act on — right-clicking inside a multi-selection yields all selected
        // rows; right-clicking an unselected row yields just that row. This is
        // what lets "Remove N Projects" / "Close N Tabs" work.
        .contextMenu(forSelectionType: SidebarItem.self) { items in
            contextMenu(for: items)
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .contentMargins(.top, SidebarLayoutMetrics.topContentMargin, for: .scrollContent)
        .sidebarScrollEdgeEffects(enabled: forcesScrollEdgeEffects)
        .scrollPosition(id: Binding(
            get: { presentation.scrollPosition },
            set: { position in
                guard isInteractive else { return }
                presentation.scrollPosition = position
            }
        ))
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

    /// One pinned row: loaded (a live tab, standard row treatment with a pin
    /// icon) or unloaded (dimmed; selecting it rebuilds the tab from its
    /// declaration). Draggable only — drops are the enclosing ForEach's
    /// native drop slot (see `body`), and a row-level destination would
    /// kill it, same as `tabRow` documents.
    private func pinnedRow(record: PinnedTabRecord, index: Int) -> some View {
        pinnedRowLabel(record: record, index: index)
            .tag(SidebarItem.tab(projectID: pinnedID, tabID: record.id))
            .id(SidebarItem.tab(projectID: pinnedID, tabID: record.id))
            // Dragging a pinned row into a project unpins it (AppState.moveTab
            // routes the record bookkeeping). Deliberately NO drop destination on
            // the row — same rule as `tabRow`: any row-level target claims the
            // drag before the ForEach's insertion mechanism sees it and kills the
            // native drop slot.
            .draggable(MovableTab(tabID: record.id, sourceProjectID: pinnedID))
    }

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
                    selectionItem: .tab(projectID: pinnedID, tabID: record.id),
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

    /// Open or closed in this window.
    private func expansion(of id: UUID) -> Binding<Bool> {
        Binding(
            get: { windowState.expandedRows.contains(id) },
            set: {
                if $0 {
                    windowState.expandedRows.insert(id)
                } else {
                    windowState.expandedRows.remove(id)
                }
            }
        )
    }

    /// One project's disclosure (design 013): its tab rows, then the
    /// projects inside it, each again a disclosure. `AnyView`, because the
    /// function calls itself for the projects inside. `parentsOpen` is
    /// false when a project above this one is closed.
    private func projectSection(_ node: SidebarNode, parentsOpen: Bool = true) -> AnyView {
        let project = node.project
        let tabs = appState.model.tabs(of: project.id)
        // Only visible rows take drops. The outline can give the line below
        // a closed project to a destination inside it, and that accept
        // crashes SwiftUI's outline list. An empty `ForEach` takes no drops
        // either. A drop on the header still lands in a closed project.
        let open = parentsOpen && windowState.expandedRows.contains(project.id)
        return AnyView(
            DisclosureGroup(isExpanded: expansion(of: project.id)) {
                if open, !tabs.isEmpty {
                    tabRows(tabs, of: project)
                        // SwiftUI reports the insertion `offset` in this
                        // project's tab list. A tab of this project goes to
                        // that slot, a tab of another project moves in at
                        // that slot, and a PANE (the grab handle drag from
                        // the tab area) becomes a new tab at that slot.
                        .dropDestination(for: TabSlotDropItem.self) { items, offset in
                            receiveSlotDrop(items, into: project, at: offset)
                        }
                } else {
                    tabRows(tabs, of: project)
                }
                if open, !node.children.isEmpty, presentation.hasProjectDropSlots {
                    childSections(node, open: open)
                        // A project dropped among these rows goes inside this
                        // project, at that slot (see the notes in `body`). A
                        // tab or a pane goes after the last tab, as below.
                        .dropDestination(for: ProjectSlotDropItem.self) { items, offset in
                            for item in items {
                                switch item {
                                case let .project(dragged):
                                    receiveProjectSlotDrop([dragged], into: project.id, at: offset)
                                case let .tab(tab):
                                    receiveSlotDrop([.tab(tab)], into: project, at: tabCount(of: project))
                                case let .pane(pane):
                                    receiveSlotDrop([.pane(pane)], into: project, at: tabCount(of: project))
                                }
                            }
                        }
                } else if open, !node.children.isEmpty {
                    childSections(node, open: open)
                        // The outline gives the line between the last tab and
                        // the first project inside to this `ForEach`, not to
                        // the tab `ForEach` (ui-review 0522). A tab or a pane
                        // dropped among these rows goes after the last tab.
                        // Tabs and panes only: without the drop guard, a
                        // project drop on a `ForEach` of disclosures crashes
                        // (see the notes in `body`).
                        .dropDestination(for: TabSlotDropItem.self) { items, _ in
                            // An explicit slot: nil does not reorder a tab of
                            // this project (`receiveTabDrop`).
                            receiveSlotDrop(items, into: project, at: tabCount(of: project))
                        }
                } else {
                    childSections(node, open: open)
                }
            } label: {
                projectHeader(project: project)
            }
            .id(SidebarItem.project(project.id))
        )
    }

    private func tabRows(_ tabs: [TerminalTab], of project: Project) -> some DynamicViewContent {
        ForEach(Array(tabs.enumerated()), id: \.element.id) { tabIndex, tab in
            tabRow(tab: tab, index: tabIndex, project: project)
        }
    }

    private func childSections(_ node: SidebarNode, open: Bool) -> some DynamicViewContent {
        ForEach(node.children) { child in
            projectSection(child, parentsOpen: open)
        }
    }

    /// The tab rows of the project of the bottom section (Scratch Tabs).
    private func bottomRows(_ bottom: Project) -> some DynamicViewContent {
        ForEach(Array(appState.model.tabs(of: bottom.id).enumerated()), id: \.element.id) { tabIndex, tab in
            tabRow(tab: tab, index: tabIndex, project: bottom)
        }
    }

    private func tabCount(of project: Project) -> Int {
        appState.model.tabs(of: project.id).count
    }

    /// A project dropped in a drop slot among the projects of `parent` (nil:
    /// the top level) goes to that slot, where the line of the drag showed.
    /// A project drag carries one project (`projectHeader`).
    private func receiveProjectSlotDrop(_ items: [MovableProject], into parent: UUID?, at offset: Int) {
        guard let item = items.first else { return }
        projectStore.move(item.projectID, into: parent, at: offset)
    }

    private func receiveSlotDrop(_ items: [TabSlotDropItem], into project: Project, at slot: Int) {
        for item in items {
            switch item {
            case let .tab(tab):
                receiveTabDrop([tab], into: project, at: slot)
            case let .pane(pane):
                receivePaneDrop([pane], into: project, at: slot)
            }
        }
    }

    private func tabRow(tab: TerminalTab, index tabIndex: Int, project: Project) -> some View {
        tabRowLabel(tab: tab, index: tabIndex, project: project)
            .tag(SidebarItem.tab(projectID: project.id, tabID: tab.id))
            .id(SidebarItem.tab(projectID: project.id, tabID: tab.id))
            // Drag a tab out to another project (or reorder within this one). The
            // payload is just IDs — the live tab is looked up on drop, never
            // serialized.
            .draggable(MovableTab(tabID: tab.id, sourceProjectID: project.id))
        // Deliberately NO drop destination on tab rows. Any destination here
        // — even one registered for the project payload alone — claims every
        // drag over the row before the tab ForEach's insertion mechanism sees
        // it (SwiftUI routes a drag to the topmost target by geometry with no
        // type fall-through), which kills the native drop feedback and broke
        // tab reordering outright when tried. A PROJECT drag over these rows
        // lands in the nearest project drop slot (`OutlineDropGuard`).
    }

    /// The content of a tab row, in the `List` and in the outline view.
    private func tabRowLabel(tab: TerminalTab, index tabIndex: Int, project: Project) -> some View {
        SidebarTabRow(
            tab: tab,
            index: tabIndex + 1,
            // A scratch row has no project section around it, so its icon
            // says which rows these are, as the pin does for pinned rows.
            iconSymbolOverride: project.sidebar == .bottom ? ScratchTabs.iconSymbol : nil,
            selectionItem: .tab(projectID: project.id, tabID: tab.id),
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
            isDropTarget: dropTargetProject == project.id,
            onRename: { appState.renameProject(project.id, to: $0, store: projectStore) },
            onNewTab: { createTab(in: project) }
        )
    }

    private func projectHeader(project: Project) -> some View {
        projectHeaderLabel(project: project)
            .tag(SidebarItem.project(project.id))
            .background { SidebarRowDropHighlight(isOn: dropTargetProject == project.id) }
            // ONE drop destination for every payload (see `SidebarDropItem` for
            // why stacking two is a landmine). A TAB dropped here appends to this
            // project — the only drop path for a collapsed or empty project,
            // whose tab ForEach renders no rows to target — and a PANE dropped
            // here appends its new tab the same way. A PROJECT dropped on the
            // header goes inside this project, at the end (design 013). The
            // seams BETWEEN rows deliberately stay uncovered (label-height
            // target, no taller band) so the tab ForEach's drop slot can
            // appear there.
            .dropDestination(for: SidebarDropItem.self) { items, _ in
                pinDrag.reset()
                dropTargetProject = nil
                // False when the store refused every project of the drop (a
                // project into itself or into a project inside it).
                var accepted = false
                for item in items {
                    switch item {
                    case let .tab(tab):
                        receiveTabDrop([tab], into: project, at: nil)
                        accepted = true
                    case let .project(dragged):
                        if SidebarTree.drop(dragged.projectID, onto: project, in: projectStore) { accepted = true }
                    case let .pane(pane):
                        receivePaneDrop([pane], into: project, at: nil)
                        accepted = true
                    }
                }
                return accepted
            } isTargeted: { targeted in
                // A closed project opens under the drag, and the row shows the
                // drop highlight while a drop here goes into the project
                // (`SidebarDropTarget`). The header does not move when it opens.
                let drag = NSPasteboard(name: .drag)
                let highlights = targeted && SidebarDropTarget.highlights(drag, onto: project, in: projectStore)
                let id = project.id.uuidString
                logger.debug("header drag \(id, privacy: .public): on \(targeted, privacy: .public), pill \(highlights, privacy: .public)")
                if targeted, !SidebarDropTarget.refuses(drag, onto: project, in: projectStore) {
                    windowState.expandedRows.insert(project.id)
                }
                if highlights {
                    dropTargetProject = project.id
                } else if dropTargetProject == project.id {
                    dropTargetProject = nil
                }
                pinDrag.set(
                    .header(project.id),
                    holds: targeted && PinDragPresence.isPinnable(drag)
                )
            }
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

    /// The native multi-select context menu. `items` is the set the menu acts
    /// on, supplied by SwiftUI: the whole selection when the click lands inside
    /// it, or just the clicked row otherwise. The rows come from
    /// `SidebarMenu`, which gives a tab, a project and a set one shape.
    @ViewBuilder
    private func contextMenu(for items: Set<SidebarItem>) -> some View {
        let order = presentation.orderedItems
        let sorted = items.sorted { (order.firstIndex(of: $0) ?? .max) < (order.firstIndex(of: $1) ?? .max) }
        let rows = SidebarMenu.rows(for: sorted, appState: appState, store: projectStore)
        if rows.isEmpty, items.isEmpty {
            // Right-click on empty space.
            Menu("New Project") {
                Button("Local Folder…") { openNewProjectScreen() }
                Button("Remote Machine…") { appState.openCommandPalette(scope: .remoteHosts) }
            }
            Button("New Scratch Tab") { appState.createScratchTab() }
        } else {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                menuRow(row)
            }
        }
    }

    /// One row of `SidebarMenu`, with its action on the row's items.
    @ViewBuilder
    private func menuRow(_ row: SidebarMenuRow) -> some View {
        switch row.kind {
        case .divider:
            Divider()
        case let .command(command):
            Button(row.title) { run(command, on: row.items) }
                .disabled(!row.isEnabled)
        case let .move(_, destinations):
            if destinations.isEmpty {
                // A disabled item, not a disabled `Menu`: a context menu
                // drops `.disabled` on a submenu item. Measured on macOS 27,
                // it renders enabled, over an empty submenu that never opens.
                Button(row.title) {}
                    .disabled(true)
            } else {
                Menu(row.title) {
                    ForEach(destinations, id: \.self) { id in
                        if let target = projectStore.row(id) {
                            Button(SidebarTree.pathName(of: target, in: projectStore)) {
                                appState.moveNodes(row.items, to: id, store: projectStore, in: windowState)
                            }
                        }
                    }
                }
            }
        case .moveToScratchTabs:
            Button(row.title) {
                // Out of the project, shells intact (#665). The tab keeps
                // its own working directory; only its row moves below the
                // projects.
                if case let .tab(projectID, tabID) = row.items.first {
                    appState.moveToScratchTabs(tabID, from: projectID, store: projectStore, in: windowState)
                }
            }
        case .remove:
            Button(row.title, role: .destructive) { removeSelection(Set(row.items)) }
        case .color:
            if let project = project(of: row) {
                ProjectColorMenu(selection: project.color) { color in
                    projectStore.setColor(id: project.id, to: color)
                }
            }
        }
    }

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

/// Makes a sidebar row's title open its inline rename on a double-click.
///
/// A title-level gesture owns the whole tap sequence, so the List row never
/// sees a click that lands on the text — which is why selection has to be
/// re-applied here rather than left to the List. Rename rides alongside as a
/// simultaneous gesture so the first click still selects immediately.
///
/// The modifiers come off the event being handled, not the keyboard's live
/// state whenever the gesture resolves: a Command released together with the
/// mouse button would otherwise read as a plain click and collapse an
/// in-progress multi-selection down to the clicked row.
private struct InlineRenameClickTarget: ViewModifier {
    let onSelect: (NSEvent.ModifierFlags) -> Void
    let onBeginRename: () -> Void

    private var modifiers: NSEvent.ModifierFlags {
        (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags)
            .intersection(.deviceIndependentFlagsMask)
    }

    func body(content: Content) -> some View {
        content
            .onTapGesture { onSelect(modifiers) }
            .simultaneousGesture(TapGesture(count: 2).onEnded { onBeginRename() })
    }
}

extension View {
    func inlineRenameClickTarget(
        onSelect: @escaping (NSEvent.ModifierFlags) -> Void,
        onBeginRename: @escaping () -> Void
    ) -> some View {
        modifier(InlineRenameClickTarget(onSelect: onSelect, onBeginRename: onBeginRename))
    }
}

/// The new-tab action of a project header (`SidebarProjectHeader`).
enum SidebarProjectAction {
    /// The trailing width of a project row that belongs to the action: a
    /// press there does not start a drag of the row (`RowHoverTracker`),
    /// and in the outline view it goes to the action, not to the row
    /// (`SidebarHostingCell`).
    static let trailingZone = projectActionRevealedInset

    /// Whether the action shows: the preference is on, the row is live, the
    /// pointer is on it, and the row is not the target of a drop.
    static func isRevealed(isInteractive: Bool, isEnabled: Bool, isHovered: Bool, isDropTarget: Bool) -> Bool {
        isInteractive && isEnabled && isHovered && !isDropTarget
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
    /// True while the row shows the drop highlight. The action stays hidden
    /// then: the pointer of a drag is on the row, but the action is not a
    /// drop target.
    let isDropTarget: Bool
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
            isHovered: isHovered && !isPressed,
            isDropTarget: isDropTarget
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
        // Drag the header to reorder projects (replaces the removed
        // `.onMove`). Applied to the TITLE, INSIDE the reveal inset below, so
        // the revealed action is never part of the drag source: a press that
        // drifts a couple of points on the button would otherwise start a
        // project drag, and dragging a project by its new-tab button is
        // nonsense. While idle the inset is zero, so the grab area is the
        // whole row exactly as it was.
        .draggable(MovableProject.beginDrag(project.id))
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
        // No animation when a press or a drop hides the action: the list
        // takes the drag image of the row when the drag begins, and the
        // drop highlight has no animation.
        .animation(isDropTarget || isPressed ? nil : projectActionRevealAnimation, value: isRevealed)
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
            .inlineRenameClickTarget(onSelect: select, onBeginRename: beginRename)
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

    /// The row this header stands for — the same value the enclosing
    /// `DisclosureGroup` tags itself with, so a title click highlights the
    /// row the List would have highlighted.
    private var selectionItem: SidebarItem { .project(project.id) }

    private func beginRename() {
        guard isInteractive else { return }
        presentation.beginRename(
            renameTarget,
            text: project.name
        )
        appState.renamingProjectID = nil
    }

    private func select(_ modifiers: NSEvent.ModifierFlags) {
        guard isInteractive else { return }
        presentation.selectRow(selectionItem, modifiers: modifiers)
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
    let selectionItem: SidebarItem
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
                .inlineRenameClickTarget(onSelect: select, onBeginRename: beginRename)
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

    private func select(_ modifiers: NSEvent.ModifierFlags) {
        guard isInteractive else { return }
        presentation.selectRow(selectionItem, modifiers: modifiers)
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

/// The pin drop zone at the top of the sidebar: a strip that pins a dropped
/// tab or pane at the first slot. With pinned rows it draws nothing: the
/// insertion line above the first pinned row marks the same slot. With no pinned
/// rows (`showsBand`), the List has no pinned slot. Then the strip opens a
/// "Pin Tab" band while a tab or pane drag is on the sidebar
/// (`isDragOnSidebar`), so that the user can see the target. With no drag,
/// the strip is empty. It keeps a nonzero idle height, because `isTargeted`
/// fires only when the pointer is on the strip.
struct PinTabDropZone: View {
    let showsBand: Bool
    let isDragOnSidebar: Bool
    let onTargetChange: (Bool) -> Void
    let onPinTab: (MovableTab) -> Void
    let onPinPane: (MovablePane) -> Void
    @State
    private var isTargeted = false
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    private var isBandVisible: Bool {
        Self.isBandVisible(showsBand: showsBand, isDragOnSidebar: isDragOnSidebar, isTargeted: isTargeted)
    }

    static func isBandVisible(showsBand: Bool, isDragOnSidebar: Bool, isTargeted: Bool) -> Bool {
        showsBand && (isDragOnSidebar || isTargeted)
    }

    var body: some View {
        ZStack {
            if isBandVisible {
                // System glass or material, with no tint or stroke. The List
                // draws no target here, because an empty ForEach has no row.
                Label("Pin Tab", systemImage: "pin.fill")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(isTargeted ? .primary : .secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .glassPanelBackground(cornerRadius: 6)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: isBandVisible ? 38 : SidebarLayoutMetrics.idlePinDropHeight)
        // The band opens as a slot opens in the rows: the rows move down.
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: isBandVisible)
        .contentShape(Rectangle())
        .dropDestination(for: TabSlotDropItem.self) { items, _ in
            for item in items {
                switch item {
                case let .tab(tab):
                    onPinTab(tab)
                case let .pane(pane):
                    onPinPane(pane)
                }
            }
            return true
        } isTargeted: { targeted in
            isTargeted = targeted
            onTargetChange(targeted)
        }
    }
}

/// Whether a drag that can pin (a tab or a pane) is on the sidebar. Each
/// drop view of the sidebar tells when it holds such a drag or lets it go:
/// the rows (`OutlineDropGuard.observeRowDrag`), a project header and the
/// pin strip. The pin band stays open while one of them holds the drag. A
/// drop anywhere in the sidebar clears all of them (`reset`).
///
/// A drag that goes from one drop view to the next leaves the first view
/// before it enters the second. Thus the band closes two turns of the run
/// loop after the last view lets go, and only if no view took the drag.
/// If the band closed at once, the rows would move up under the pointer.
/// The rows would then take the drag, and the band would open again. Two
/// turns, because the rows tell of a drag one turn after AppKit's
/// validation (`OutlineDropGuard.observeRowDrag`).
@MainActor @Observable
final class PinDragPresence {
    enum Holder: Hashable {
        case rows
        case header(UUID)
        case strip
    }

    /// True while a drag that can pin is on the sidebar.
    private(set) var isActive = false
    @ObservationIgnored
    private var holders: Set<Holder> = []

    func set(_ holder: Holder, holds: Bool) {
        if holds {
            holders.insert(holder)
            if !isActive { isActive = true }
        } else if holders.remove(holder) != nil, holders.isEmpty {
            DispatchQueue.main.async { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.holders.isEmpty, self.isActive else { return }
                        self.isActive = false
                    }
                }
            }
        }
    }

    /// Clears every holder at once: the drag dropped.
    func reset() {
        holders.removeAll()
        if isActive { isActive = false }
    }

    /// True when `pasteboard` has a tab or a pane: the drags that can pin.
    static func isPinnable(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.availableType(from: [
            NSPasteboard.PasteboardType(UTType.mactermTab.identifier),
            .mactermPaneID,
        ]) != nil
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
