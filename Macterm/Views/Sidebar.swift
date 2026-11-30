import os
import SwiftUI
import UniformTypeIdentifiers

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
    /// drag begins, and it records the project. It posts `didBeginDrag` on
    /// the next turn of the main run loop and again 0.1 s later, so that the
    /// sidebar shows the header that the outline view hid for its gap
    /// (`OutlineGapDropGuard.showDraggedRows`). The header that the drag is
    /// on posts it too.
    static func beginDrag(_ id: UUID) -> MovableProject {
        lastDraggedStore.withLock { $0 = id }
        DispatchQueue.main.async { NotificationCenter.default.post(name: didBeginDrag, object: nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            NotificationCenter.default.post(name: didBeginDrag, object: nil)
        }
        return MovableProject(projectID: id)
    }

    /// Posted while a project header's drag runs: when it begins, and when
    /// it comes on a header.
    static let didBeginDrag = Notification.Name("MovableProject.didBeginDrag")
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
/// while the gap guard is on (`SidebarPresentationState.hasProjectDropSlots`):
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
            // the gap guard: see the notes at the end of this body.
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
            // With the gap guard, the slot above the first scratch row is the
            // slot after the last top-level project (`OutlineGapDropGuard`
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
            // projects, the gap (the project `ForEach`s). The slots exist only
            // while `OutlineGapDropGuard` is on the outline view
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
        // The pin drop zone: a strip above the list. It lives OUTSIDE the
        // List on purpose — a plain view's `.dropDestination` has none of the
        // outline view's drop hazards (see the notes inside the List body),
        // and it exists even with zero pinned rows, so the FIRST pin can be a
        // drag too. It draws its "Pin Tab" band only in that case, during a
        // tab or pane drag. With a pinned row, the drop gap shows the slot.
        .safeAreaInset(edge: .top, spacing: 0) {
            // Same handlers as the drop slot, fixed at the first slot
            // — the strip and the line are one operation, so a routing fix
            // in one can't strand the other.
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
        .sidebarSafeAreaBar(
            isPresented: showNewProjectButton,
            paintsFallbackBackground: paintsFallbackFooterBackground
        ) {
            HStack(spacing: 0) {
                // The New Project screen of the palette: a typed path, a
                // remote spec, or Select in Finder.
                Button {
                    openNewProjectScreen()
                } label: {
                    Label("New Project", systemImage: "plus")
                        .font(.body)
                }
                .buttonStyle(.borderless)
                .fixedSize()
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 36)
            // Not 16: the two edges are padding the label's *layout* box, whose
            // slack differs per edge — the leading side bearing of the `plus`
            // symbol pushes its ink ~4.5pt in, while the line box ends ~0.5pt
            // below the text's descender. Measured on a build, 16/20 is what
            // puts the ink an equal ~20.5pt off both the left and bottom edges.
            .padding(.bottom, 20)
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
            // Navigation follows a single selection only. A multi-selection is
            // for bulk actions (delete), so it must not yank the active project
            // or tab around as rows are added to the selection.
            guard isInteractive, items.count == 1, let item = items.first else { return }
            switch item {
            case let .project(projectID):
                guard let project = projectStore.projects.first(where: { $0.id == projectID }) else { return }
                appState.showProjectScreen(project, in: windowState)
            case let .tab(_, tabID) where appState.pinnedRecord(tabID) != nil:
                // Loaded → select; unloaded → restore from declaration.
                appState.selectPinnedTab(tabID)
            case let .tab(projectID, tabID):
                if let project = appState.model.project(projectID), project.isSelectable {
                    appState.selectProject(project, in: windowState)
                    appState.selectTab(tabID, projectID: projectID, in: windowState)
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
        // A drag over the rows opens a gap at the drop slot, as in the
        // Finder sidebar, in place of the insertion line. A project drag
        // opens it only at the slots of projects.
        .background {
            // The top-level rows: the pinned rows, the projects, then the
            // scratch rows. A project drag has no slot among the pinned rows.
            SidebarDragFeedback(
                branches: OutlineGapDropGuard.Branches(
                    types: [NSPasteboard.PasteboardType(UTType.mactermProject.identifier)],
                    topLevelCount: projectStore.children(of: nil).count,
                    trailingCount: showsBottomRows ? bottomProject.map { appState.model.tabs(of: $0.id).count } ?? 0 : 0
                ),
                isGuarded: $presentation.hasProjectDropSlots,
                onRowDrag: { event in
                    switch event {
                    case let .over(info):
                        pinDrag.set(.rows, holds: PinDragPresence.isPinnable(info.draggingPasteboard))
                    case .exited:
                        pinDrag.set(.rows, holds: false)
                    case .ended:
                        pinDrag.reset()
                        dropTargetProject = nil
                    }
                }
            )
        }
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
        Group {
            if let tab = appState.pinnedTabs.first(where: { $0.id == record.id }) {
                // The shared row with the pin as its fixed icon — pinned rows
                // have no project section around them, so the pin is what
                // says which rows these are.
                SidebarTabRow(
                    tab: tab,
                    index: index + 1,
                    iconSymbolOverride: "pin",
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
                    Image(systemName: "pin")
                        .foregroundStyle(.tertiary)
                }
                .help("Not running. Select it to restore it from its saved layout.")
            }
        }
        .padding(.trailing, rowTrailingInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .tag(SidebarItem.tab(projectID: pinnedID, tabID: record.id))
        .id(SidebarItem.tab(projectID: pinnedID, tabID: record.id))
        // Dragging a pinned row into a project unpins it (AppState.moveTab
        // routes the record bookkeeping). Deliberately NO drop destination on
        // the row — same rule as `tabRow`: any row-level target claims the
        // drag before the ForEach's insertion mechanism sees it and kills the
        // native drop slot.
        .draggable(MovableTab(tabID: record.id, sourceProjectID: pinnedID))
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
                        // Tabs and panes only: without the gap guard, a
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
    /// the top level) goes to that slot, where the gap of the drag showed.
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
        // lands in the nearest project drop slot (`OutlineGapDropGuard`).
    }

    private func projectHeader(project: Project) -> some View {
        SidebarProjectHeader(
            project: project,
            presentation: presentation,
            isInteractive: isInteractive,
            isDropTarget: dropTargetProject == project.id,
            onRename: { appState.renameProject(project.id, to: $0, store: projectStore) },
            onNewTab: { createTab(in: project) }
        )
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
            // Spring-open a collapsed project while hovering a drag over it,
            // so the user can see where a tab will land. This also fires for
            // project drags; the hovered header itself doesn't move when it
            // expands, so the drop stays on target. The row shows the system
            // drop highlight while a drop here goes into the project
            // (`SidebarDropTarget`: not for a project that it refuses).
            if targeted { windowState.expandedRows.insert(project.id) }
            // The drag can begin before the outline view hides its header,
            // and the header's own drop view keeps the drag from the rows.
            if targeted, OutlineGapDropGuard.isProjectDrag(NSPasteboard(name: .drag)) {
                NotificationCenter.default.post(name: MovableProject.didBeginDrag, object: nil)
            }
            if targeted, SidebarDropTarget.highlights(NSPasteboard(name: .drag), onto: project, in: projectStore) {
                dropTargetProject = project.id
            } else if dropTargetProject == project.id {
                dropTargetProject = nil
            }
            pinDrag.set(
                .header(project.id),
                holds: targeted && PinDragPresence.isPinnable(NSPasteboard(name: .drag))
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
    /// it, or just the clicked row otherwise.
    @ViewBuilder
    private func contextMenu(for items: Set<SidebarItem>) -> some View {
        if items.count > 1 {
            bulkMenu(for: items)
        } else if let item = items.first {
            switch item {
            case let .project(id):
                if let project = projectStore.projects.first(where: { $0.id == id }) {
                    projectMenu(project)
                }
            case let .tab(_, tabID) where appState.pinnedRecord(tabID) != nil:
                if let record = appState.pinnedRecord(tabID) {
                    pinnedTabMenu(record: record)
                }
            case let .tab(projectID, tabID):
                // A scratch row gets the project tab's menu: its Move to
                // Project lists every project, and Pin Tab works as it does
                // from a project.
                if let project = appState.model.project(projectID),
                   let tab = appState.model.tabs(of: projectID).first(where: { $0.id == tabID })
                {
                    tabMenu(project: project, tab: tab)
                }
            }
        } else {
            // Right-click on empty space.
            Menu("New Project") {
                Button("Local Folder…") { openNewProjectScreen() }
                Button("Remote Machine…") { appState.openCommandPalette(scope: .remoteHosts) }
            }
            Button("New Scratch Tab") { appState.createScratchTab() }
        }
    }

    /// Single-project menu. Destructive actions route through the same
    /// `request*` confirmations the maintainers added for busy panes, so a
    /// single right-click behaves exactly as before this feature.
    @ViewBuilder
    private func projectMenu(_ project: Project) -> some View {
        Button("New Tab") { createTab(in: project) }
        worktreesMenu(for: project)
        if project.hasFolder {
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(project.path, forType: .string)
            }
        }
        Divider()
        Button("Rename Project") { requestProjectRename(project.id) }
        ProjectColorMenu(selection: project.color) { color in
            projectStore.setColor(id: project.id, to: color)
        }
        Divider()
        treeMoveItems(project)
        Divider()
        Button("Remove Project", role: .destructive) {
            appState.requestRemoveProject(project.id, store: projectStore)
        }
    }

    /// Move to Project for a row of the tree, a project or a tab (Ethan,
    /// ui-review 0601): one menu of the projects that the row can move to,
    /// each by its path of names, as the palette's screen lists them.
    @ViewBuilder
    private func moveToProjectMenu(_ item: SidebarItem) -> some View {
        let targets = SidebarTree.moveDestinations(for: item, in: projectStore)
        if targets.isEmpty {
            // A disabled item, not a disabled `Menu`: see `worktreesMenu`.
            Button("Move to Project") {}
                .disabled(true)
        } else {
            Menu("Move to Project") {
                ForEach(targets) { target in
                    Button(SidebarTree.pathName(of: target, in: projectStore)) {
                        appState.moveItem(item, to: target, store: projectStore, in: windowState)
                    }
                }
            }
        }
    }

    /// The items that move a project in the tree (design 013): New Project
    /// Inside, Move to Project, Move Out of Project (only inside another
    /// project), and Move Up and Down among the projects of its parent.
    @ViewBuilder
    private func treeMoveItems(_ project: Project) -> some View {
        Button("New Project Inside") { newProject(inside: project) }
        moveToProjectMenu(.project(project.id))
        if project.parent != nil {
            Button("Move Out of Project") { projectStore.moveOut(project.id) }
        }
        let position = projectStore.siblingPosition(of: project.id)
        Button("Move Up") { projectStore.moveAmongSiblings(project.id, by: -1) }
            .disabled((position?.index ?? 0) <= 0)
        Button("Move Down") { projectStore.moveAmongSiblings(project.id, by: 1) }
            .disabled(position.map { $0.index >= $0.count - 1 } ?? true)
    }

    /// The project's other git worktrees, each opening a tab of this project
    /// in its directory. The listing is read from git's files as the menu is
    /// built — the list's context-menu closure runs when the menu opens, not
    /// when a row redraws — so it is never older than the right-click. It is
    /// empty, and the item disabled, for a directory that isn't a repository's
    /// top or has no other worktree, and for a remote project: that one's
    /// files are reachable only over ssh, which a menu never starts.
    @ViewBuilder
    private func worktreesMenu(for project: Project) -> some View {
        let worktrees = GitWorktrees.list(projectPath: project.path)
        if worktrees.isEmpty {
            // A disabled item, not a disabled `Menu`: a context menu drops
            // `.disabled` on a submenu item — measured on macOS 27, it renders
            // enabled, over an empty submenu that never opens.
            Button("Worktrees") {}
                .disabled(true)
        } else {
            Menu("Worktrees") {
                ForEach(worktrees) { worktree in
                    Button(worktree.title) { createTab(in: project, worktree: worktree) }
                }
            }
        }
    }

    /// Shared by the context menu and its optional hover shortcut.
    private func createTab(in project: Project) {
        appState.selectProject(project, in: windowState)
        appState.createTab(projectID: project.id, projects: projectStore.projects)
        windowState.expandedRows.insert(project.id)
    }

    /// `createTab(in:)` with the worktree's directory as the working directory
    /// in place of the one `tab-inherit-working-directory` would pick.
    private func createTab(in project: Project, worktree: GitWorktree) {
        appState.selectProject(project, in: windowState)
        appState.createTab(projectID: project.id, projects: projectStore.projects, workingDirectory: worktree.path)
        windowState.expandedRows.insert(project.id)
    }

    /// A pinned row's menu — two exits with distinct semantics: Unpin (a
    /// move back to a project for a loaded tab, nothing killed; forgetting
    /// the declaration for an unloaded record — the removal path) and Close
    /// (an unload: processes end, the row and layout stay), matching the
    /// normal tab menu's Close Tab.
    @ViewBuilder
    private func pinnedTabMenu(record: PinnedTabRecord) -> some View {
        let isLoaded = appState.isPinnedTabLoaded(record.id)
        if isLoaded {
            Button("Rename Tab") { requestTabRename(record.id) }
            if let tab = appState.pinnedTabs.first(where: { $0.id == record.id }),
               tab.splitRoot.allPanes().count > 1
            {
                Button("Separate Panes") {
                    appState.separateTabPanes(record.id, projectID: pinnedID)
                }
            }
            Divider()
        }
        let index = appState.pinnedRecords.firstIndex(where: { $0.id == record.id }) ?? 0
        Button("Move Up") {
            appState.reorderPinnedTab(record.id, toIndex: index - 1)
        }
        .disabled(index <= 0)
        Button("Move Down") {
            appState.reorderPinnedTab(record.id, toIndex: index + 2)
        }
        .disabled(index >= appState.pinnedRecords.count - 1)
        let unpinTargets = projectStore.projects
        if isLoaded, !unpinTargets.isEmpty {
            Menu("Unpin to Project") {
                ForEach(unpinTargets) { destination in
                    Button(destination.name) {
                        appState.moveTab(record.id, from: pinnedID, to: destination.id)
                        windowState.expandedRows.insert(destination.id)
                    }
                }
            }
        }
        Divider()
        // Unpin = a MOVE back to the origin project for a loaded tab (nothing
        // killed); an unloaded record has no live tab, so unpinning forgets
        // the declaration — how a dead row is removed.
        Button("Unpin Tab") {
            appState.unpinTab(record.id, projects: projectStore.projects)
        }
        if isLoaded {
            // Close = UNLOAD: processes end, the dimmed row and its saved
            // layout stay, and the next launch starts it again. Same entry
            // point as the normal tab menu's Close Tab and the closeTab
            // command — `requestCloseTab` routes pinned tabs to the unload.
            Button("Close Tab", role: .destructive) {
                appState.requestCloseTab(record.id, projectID: pinnedID)
            }
        }
    }

    @ViewBuilder
    private func tabMenu(project: Project, tab: TerminalTab) -> some View {
        Button("Rename Tab") { requestTabRename(tab.id) }
        if tab.splitRoot.allPanes().count > 1 {
            // #227: explode a split tab — every pane after the first opens in
            // its own tab, shells intact.
            Button("Separate Panes") { appState.separateTabPanes(tab.id, projectID: project.id) }
        }
        Divider()
        // `reorderTab` takes `move(fromOffsets:toOffset:)`-convention offsets
        // (it's the drag-and-drop path's entry point), hence `+ 2` for down.
        let tabs = appState.model.tabs(of: project.id)
        let tabIndex = tabs.firstIndex(where: { $0.id == tab.id }) ?? 0
        Button("Move Up") {
            appState.reorderTab(tab.id, inProject: project.id, toIndex: tabIndex - 1)
        }
        .disabled(tabIndex <= 0)
        Button("Move Down") {
            appState.reorderTab(tab.id, inProject: project.id, toIndex: tabIndex + 2)
        }
        .disabled(tabIndex >= tabs.count - 1)
        moveToProjectMenu(.tab(projectID: project.id, tabID: tab.id))
        if project.sidebar != .bottom {
            // Out of the project, shells intact (#665). The tab keeps its own
            // working directory; only its row moves below the projects.
            Button("Move to Scratch Tabs") {
                appState.moveTabToScratchTabs(tab.id, from: project.id)
            }
        }
        Button("Pin Tab") {
            appState.pinTab(tab.id, fromProject: project.id)
        }
        Divider()
        Button("Close Tab", role: .destructive) {
            appState.requestCloseTab(tab.id, projectID: project.id)
        }
    }

    @ViewBuilder
    private func bulkMenu(for items: Set<SidebarItem>) -> some View {
        let projectCount = items.count(where: { if case .project = $0 { true } else { false } })
        let tabCount = items.count - projectCount
        if projectCount == 0 {
            Button("Close \(tabCount) Tabs", role: .destructive) { removeSelection(items) }
        } else if tabCount == 0 {
            Button("Remove \(projectCount) Projects", role: .destructive) { removeSelection(items) }
        } else {
            Button("Remove \(items.count) Items", role: .destructive) { removeSelection(items) }
        }
    }

    /// Delete every item in a multi-selection, confirming once if any affected
    /// pane is busy. Tabs whose project is also being removed are skipped —
    /// `removeProject` already tears their surfaces down. A selected project
    /// goes with every project inside it, as a single Remove does.
    private func removeSelection(_ items: Set<SidebarItem>) {
        var projectIDs: [UUID] = []
        var tabRefs: [(tabID: UUID, projectID: UUID)] = []
        for item in items {
            switch item {
            case let .project(id):
                // A project that is not removable (Pinned, Scratch Tabs) has
                // no row of the tree, so it is never in a selection.
                projectIDs.append(id)
            case let .tab(projectID, tabID):
                // Pinned tabs are included: `closeTabs` routes them to the
                // unload path (record kept), matching a single-row close.
                tabRefs.append((tabID: tabID, projectID: projectID))
            }
        }

        let removedProjects = Set(appState.projectsRemoved(with: projectIDs, store: projectStore))
        let tabsToClose = tabRefs.filter { !removedProjects.contains($0.projectID) }

        appState.requestRemoveSelection(projectIDs: projectIDs, tabs: tabsToClose, store: projectStore) {
            appState.closeTabs(tabsToClose)
            for id in projectIDs {
                appState.removeProject(id, store: projectStore)
            }
            presentation.selection = []
        }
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
        windowState.sidebarVisible = true
        DispatchQueue.main.async { appState.renamingProjectID = projectID }
    }

    private func requestTabRename(_ tabID: UUID) {
        windowState.sidebarVisible = true
        DispatchQueue.main.async { appState.renamingTabID = tabID }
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
            isHovered: isHovered,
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
        .background(RowHoverTracker(isHovered: $isHovered))
        .animation(projectActionRevealAnimation, value: isRevealed)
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
    @AppStorage(Preferences.Keys.showAgentIcons)
    private var showAgentIcons: Bool
    @AppStorage(Preferences.Keys.showTabStatusIndicator)
    private var showTabStatusIndicator: Bool
    @AppStorage(Preferences.Keys.showSpinnerOverAgentIcons)
    private var showSpinnerOverAgentIcons: Bool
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

    /// The tab's live agent logo, unless disabled in Settings.
    private var agentIcon: AgentIcon? {
        showAgentIcons ? tab.agentIcon : nil
    }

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
            if iconSymbol == Preferences.noIcon {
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

/// The pin drop zone at the top of the sidebar: a strip that pins a dropped
/// tab or pane at the first slot. With pinned rows it draws nothing: the
/// drop gap above the first pinned row marks the same slot. With no pinned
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
/// the rows (`OutlineGapDropGuard.observeRowDrag`), a project header and the
/// pin strip. The pin band stays open while one of them holds the drag. A
/// drop anywhere in the sidebar clears all of them (`reset`).
///
/// A drag that goes from one drop view to the next leaves the first view
/// before it enters the second. Thus the band closes one turn of the run
/// loop after the last view lets go, and only if no view took the drag.
/// If the band closed at once, the rows would move up under the pointer.
/// The rows would then take the drag, and the band would open again.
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
                guard let self, holders.isEmpty, isActive else { return }
                isActive = false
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
