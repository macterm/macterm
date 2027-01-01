import AppKit
import Foundation
import Observation

/// One terminal window's own selection state (#345).
///
/// Macterm was single-window, so "which project is showing" lived on `AppState`
/// as a single `activeProjectID`. With several windows that value has to mean
/// two different things at once — what THIS window renders, and what the app
/// as a whole considers frontmost (which drives polling cadence, remote
/// foreground probes, and which project gets its shells warmed).
///
/// They are split rather than duplicated: this type owns the per-window answer,
/// and `AppState.activeProjectID` becomes a mirror of whichever window is key.
/// That keeps every existing "the frontmost project" call site correct as
/// written — there are far more of those than there are genuine selection
/// sites — while the views that render a specific window read this instead.
///
/// Deliberately NOT a place for pane selection. `TerminalTab.focusedPaneID`
/// stays shared, so two windows that show the SAME tab share its focused
/// pane. That is a real limitation, and not the case #345 asks for: its
/// motivation is one project per Space, where the windows show different
/// projects and never collide.
@MainActor
@Observable
final class WindowState: Identifiable {
    let id = UUID()

    /// The project this window is showing. Independent per window — that is
    /// the whole point. A project that becomes active opens its sidebar
    /// section, so the user sees the tab they are in.
    var activeProjectID: UUID? {
        didSet {
            guard activeProjectID != oldValue else { return }
            showsProjectScreen = false
            expandActiveProject()
        }
    }

    /// Whether this window shows the project screen (`EmptyProjectView`) of
    /// `activeProjectID` in place of a tab, also when the project has tabs.
    /// `AppState.showProjectScreen` sets it. A change of project clears it.
    /// Saved as `WindowSnapshot.showsProjectScreen`.
    var showsProjectScreen = false

    /// The arrangement of the cards while this window edits its project
    /// screen (Edit Cards); nil when it does not. Only in memory: the end
    /// of the edit writes `cards.yaml` (`AppState.endEditingCards`).
    var cardEdit: CardEditDraft?

    /// The rows whose sidebar sections are open in this window: projects of
    /// the tree (design 013). The saved key keeps its old name.
    ///
    /// Per window, and persisted (`WindowSnapshot.expandedProjectIDs`), so a
    /// relaunch keeps each section open or closed as the user left it. It
    /// lived on the sidebar's view state before, which the next launch built
    /// empty: every project except the active one came back closed.
    ///
    /// Model state and not view state because the restore writes it before
    /// the sidebar builds, and the active-project rule above must run in the
    /// same order as the restore: project first, then the saved set over it.
    /// A saved set that closed the active project therefore stays closed.
    var expandedRows: Set<UUID> = []

    /// The sidebar's selection, rename draft and row order. On the window,
    /// not on a view, because commands read the selection as their target
    /// (`AppState.commandTarget(store:)`, design 013 §2.1). Both copies of
    /// the sidebar (native and overlay) share it.
    @ObservationIgnored
    let sidebar = SidebarPresentationState()

    /// The items that a command from the palette acts on, recorded when the
    /// palette opens, before it takes the focus from the sidebar
    /// (`AppState.commandTarget(store:)`). nil while the palette is closed.
    @ObservationIgnored
    var paletteTarget: [SidebarItem]?

    /// The tab this window shows for each project it has visited, keyed by
    /// project id.
    ///
    /// Per window so that two windows can show different tabs of one project.
    /// The project's active tab (`ModelMirror.activeTabID(of:)`) stays the KEY
    /// window's selection — a mirror of this map, the same shape as
    /// `AppState.activeProjectID` — so every "the tab the user is working in"
    /// call site keeps working unchanged. Two windows that select one tab draw
    /// the same panes, each with a surface of its own
    /// (`SurfaceRegistry.surface(for:in:)`).
    var activeTabIDs: [UUID: UUID] = [:]

    /// This window's sidebar width.
    ///
    /// Per window because the restore is ours to do
    /// (`WindowAppearance.restoreSidebarWidth`): the split view has no
    /// autosave name.
    ///
    /// Seeded from `Preferences.sidebarWidth`, which stays the app-wide
    /// default a NEW window opens at.
    var sidebarWidth: Double

    /// Presentation state that is one-per-window. These used to live on
    /// `AppState`, which was the same thing with one window; with several,
    /// every `MainWindow` rendered them, so ⌘K raised a palette in every
    /// window, the New Remote Project sheet presented on all of them, and
    /// toggling one sidebar toggled every sidebar. `AppState` keeps mirrors
    /// of the key window's copy for the app-wide code paths (hotkeys, palette
    /// commands, the CLI) that mean "the window the user is in".
    var sidebarVisible = true

    /// How far the title bar is down over the content in full screen, in
    /// points: the height of the menu bar while it shows, else 0
    /// (`WindowAppearance.titleBarDrop`). Not saved.
    var titleBarDrop: CGFloat = 0

    /// Whether this window shows the Project Insights panel
    /// (`ProjectMemoryPanel`). Each window opens and closes it on its own.
    /// It is saved as `WindowSnapshot.projectMemoryPanelVisible`. Toggle
    /// Project Insights changes the key window's value through
    /// `AppState.projectMemoryPanelVisible`.
    var projectMemoryPanelVisible = false

    /// This window's frame, as AppKit's `frameDescriptor` — what the next
    /// launch reopens it at (`WindowSnapshot.frame`). Written on every move
    /// and resize outside full screen, so it holds the windowed frame while
    /// the window is full screen. Unobserved: nothing renders from it, and a
    /// live resize would otherwise invalidate the window's views per event.
    @ObservationIgnored
    var frame: String?

    /// The place of the window's entry in the saved list, for a window that
    /// the launch restored. The list of windows keeps that order.
    @ObservationIgnored
    var savedPlace: Int?

    /// The saved frame that the window got before it showed
    /// (`WindowAppearance.setFirstFrame`). The restore does not set it again:
    /// AppKit can fit the same frame to another place when the window shows,
    /// and its record of the window stays at the first one (issue 1428).
    @ObservationIgnored
    var openingFrame: String?

    var isCommandPaletteVisible = false {
        didSet { if !isCommandPaletteVisible { paletteTarget = nil } }
    }

    /// The view the palette and its breadcrumb row are drawn over while the
    /// palette is up — what Capture Palette frames
    /// (`PaletteScreenshot`). Unobserved; the palette sets it as it mounts.
    @ObservationIgnored
    weak var paletteAnchor: NSView?
    /// The palette screens showing (`PaletteScope`), root first; empty is
    /// the root itself. Every push and pop goes through the methods below,
    /// which own a frame's end of life (`PaletteScope.deactivate`); the
    /// panel owns its start, since activation needs the palette's context.
    ///
    /// A close keeps the screens, the text and the selected row for the
    /// next open of this window (`keepPaletteForNextOpen`): what was on
    /// screen when it closed. A run of a row ends the task and starts the
    /// next open on the root (`endPaletteTask`). Nothing is kept across a
    /// window close or a hide (`forgetPalette`), or an app restart.
    private(set) var paletteStack: [PaletteFrame] = []

    /// The palette's text in this window: a search, or an input screen's
    /// value. Kept with the stack.
    var paletteQuery = ""

    /// The id of the row that was selected (`PaletteItem.id`), so that the
    /// next open selects it again when its screen lists it.
    var paletteSelection: String?

    /// The screen on top, nil on the root.
    var paletteScope: PaletteScopeID? { paletteStack.last?.scopeID }

    /// Opens `frame` over whatever is showing.
    func pushPaletteFrame(_ frame: PaletteFrame) {
        paletteStack.append(frame)
    }

    /// Back one screen; nothing on the root.
    func popPaletteFrame() {
        guard let frame = paletteStack.popLast() else { return }
        frame.scope.deactivate()
    }

    /// Back to the frame at `index`, which stays — a click on its pill.
    func popPaletteFrames(above index: Int) {
        guard index >= 0, index < paletteStack.count - 1 else { return }
        let popped = paletteStack[(index + 1)...]
        paletteStack.removeSubrange((index + 1)...)
        popped.forEach { $0.scope.deactivate() }
    }

    /// Shows `scope` alone — a screen's own chord, from wherever the
    /// palette was — or the root for nil.
    func showPaletteScope(_ scope: PaletteScopeID?) {
        showPalettePath(scope.map { [$0] } ?? [])
    }

    /// Shows `scopes`, root first, as if each was entered from the one
    /// before it: a click on a row of an extension card opens its path.
    func showPalettePath(_ scopes: [PaletteScopeID]) {
        resetPaletteStack()
        paletteStack = scopes.map { PaletteFrame($0) }
    }

    /// Back to the root.
    func resetPaletteStack() {
        let popped = paletteStack
        paletteStack = []
        popped.forEach { $0.scope.deactivate() }
    }

    /// The palette closed with no run: keep what it showed for the next
    /// open.
    ///
    /// Some screens are about a target that can be gone by then: an input
    /// screen and a move of rows (`PaletteScopeID.keepsAcrossClose`). The
    /// close drops such a screen and every screen above it. The palette
    /// then opens on the screen under it, with that screen's text.
    ///
    /// Each kept screen gets a new scope, so its listing runs again when it
    /// shows (`PaletteScope.activate`). The old scopes stop here.
    func keepPaletteForNextOpen() {
        let kept = paletteStack.prefix { $0.scopeID.keepsAcrossClose }
        guard !paletteStack.isEmpty else { return }
        let dropped = kept.count < paletteStack.count
        let old = paletteStack
        paletteStack = kept.map { PaletteFrame($0.scopeID, pill: $0.pill) }
        old.forEach { $0.scope.deactivate() }
        if dropped {
            paletteQuery = paletteStack.last?.scope.initialQuery ?? ""
            paletteSelection = nil
        }
    }

    /// A row ran: the next open starts on the root, empty.
    func endPaletteTask() {
        resetPaletteStack()
        paletteQuery = ""
        paletteSelection = nil
    }

    /// The window closed or hid: keep nothing.
    func forgetPalette() {
        isCommandPaletteVisible = false
        endPaletteTask()
    }

    /// The password editor sheet up in this window — the palette's Password
    /// Manager adding an entry.
    var passwordEditor: PasswordEditorRequest?

    /// The sheet about the move of the Ghostty config, after the launch that
    /// moved it (`AppState.presentGhosttyMoveIfNeeded`).
    var ghosttyMove: GhosttyMoveRecord?

    /// A tab that opened in this window on its own, and what the window
    /// showed before it (`AppState.showWhatsNew`). When the tab closes, the
    /// window shows that again (`AppState.closeTabWithoutSaving`).
    @ObservationIgnored
    var tabOfItsOwn: TabOfItsOwn?

    struct TabOfItsOwn: Equatable {
        var tabID: UUID
        var earlierProjectID: UUID?
        var earlierTabID: UUID?
        var earlierShowedProjectScreen: Bool
    }

    /// What this window showed in each project, the latest first, one place
    /// for each project (`AppState.settleWindowSelections` records it). When
    /// the last tab of a hidden project that the window shows goes, the
    /// window goes back to the first place that it can show (issue 1362,
    /// `AppState.leaveEmptyHiddenProjects`). Only in memory: a relaunch
    /// goes back by the project recency.
    @ObservationIgnored
    private(set) var earlierPlaces: [Place] = []

    /// A project and what the window showed in it: a tab, or the project
    /// screen (`tabID` nil).
    struct Place: Equatable {
        var projectID: UUID
        var tabID: UUID?

        var showsProjectScreen: Bool { tabID == nil }
    }

    /// Records `place` as the latest place of the window. Its project's
    /// older place goes.
    func notePlace(_ place: Place) {
        guard earlierPlaces.first != place else { return }
        earlierPlaces.removeAll { $0.projectID == place.projectID }
        earlierPlaces.insert(place, at: 0)
    }

    init(activeProjectID: UUID? = nil, sidebarWidth: Double? = nil) {
        self.activeProjectID = activeProjectID
        self.sidebarWidth = sidebarWidth ?? Preferences.shared.sidebarWidth
        expandActiveProject()
    }

    /// A project of a sidebar section (Pinned, Scratch Tabs) has no row to
    /// open: its id in the set opens nothing.
    private func expandActiveProject() {
        guard let activeProjectID else { return }
        expandedRows.insert(activeProjectID)
    }
}
