import AppKit
import SwiftUI

/// The panels of a project screen (design 018 §1, §2): Macterm's Title,
/// Folder and Shortcuts and the extension panels, each at its cell of the
/// arrangement (`PanelLayout`, `ProjectScreenGrid`). Every panel is a
/// native `GroupBox` of its lattice size.
///
/// App chrome: system colors and materials, never the terminal theme.
struct ProjectPanelGrid: View {
    let project: Project
    let layout: ProjectScreenGrid.Layout
    /// The extension panels of the screen, by id.
    let extensionPanels: [String: ExtensionPanel]
    /// The arrangement that the context menu changes (`Screen.editable`).
    let arrangement: PanelArrangement
    /// Whether this window edits the panels (`WindowState.panelEdit`).
    let isEditing: Bool

    @Environment(AppState.self)
    private var appState
    @Environment(WindowState.self)
    private var windowState
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    /// The panel that the user drags in edit mode, and how far. A gesture
    /// state, so a cancelled drag leaves nothing behind.
    @GestureState
    private var drag: PanelDrag?

    private struct PanelDrag: Equatable {
        let panel: String
        let translation: CGSize
    }

    /// The space of the panels' area: a drag measures in it, not in the
    /// panel that moves under the pointer.
    private static let space = "ProjectPanelGrid"

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(layout.frames, id: \.panel) { frame in
                let dragged = drag?.panel == frame.panel
                // The dragged panel draws where its drop puts it, and snaps
                // from cell to cell (Ethan, issue 1036): no outline and no
                // panel under the pointer.
                let shown = dragged ? dragRect(of: frame) ?? frame.rect : frame.rect
                ProjectPanelView(
                    panel: frame.panel,
                    extensionPanel: extensionPanels[frame.panel],
                    size: frame.size,
                    project: project,
                    onLattice: layout.columns > 1
                )
                // `disabled` also stops VoiceOver and the keyboard.
                .disabled(isEditing)
                .allowsHitTesting(!isEditing)
                .frame(width: frame.rect.width, height: frame.rect.height)
                // The panel's own shape, before the chrome: a content shape
                // after it limits every hit to the panel's rect, and only the
                // quarter of the remove button inside the panel took a click
                // (UI review 0970).
                .contentShape(.rect)
                .gesture(dragGesture(for: frame), including: canDrag(frame) ? .all : .subviews)
                .contextMenu { menu(for: frame) }
                .modifier(PanelEditChrome(
                    isEditing: isEditing,
                    isBuiltIn: PanelOffer.owner(of: frame.panel) == PanelOffer.macterm,
                    title: PanelNames.title(of: frame.panel, extensionPanel: extensionPanels[frame.panel]),
                    remove: { remove(frame.panel) }
                ))
                .offset(x: shown.minX, y: shown.minY)
                // Only a snap animates: a change of the width moves no
                // panel with an animation.
                .animation(dragged && !reduceMotion ? .snappy(duration: 0.2) : nil, value: shown)
                .zIndex(dragged ? 1 : 0)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .coordinateSpace(.named(Self.space))
    }

    /// A drag moves a panel only in edit mode, and only a panel that the
    /// window holds at its full width (`PanelArrangement.canPlace`).
    private func canDrag(_ frame: ProjectScreenGrid.Frame) -> Bool {
        isEditing && PanelArrangement.canPlace(frame.size, columns: layout.columns)
    }

    /// Where each panel draws now, for the rules of an edit.
    private var drawn: [String: PanelLattice.Area] {
        Dictionary(layout.frames.compactMap { frame in frame.area.map { (frame.panel, $0) } }) { first, _ in first }
    }

    private func dragGesture(for frame: ProjectScreenGrid.Frame) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
            .updating($drag) { value, drag, _ in drag = PanelDrag(panel: frame.panel, translation: value.translation) }
            .onEnded { value in
                let target = ProjectScreenGrid.dropCell(of: frame, translation: value.translation)
                let (columns, drawn) = (layout.columns, drawn)
                appState.editPanels(in: windowState) { $0.drop(frame.panel, at: target, columns: columns, drawn: drawn) }
            }
    }

    /// Where the dragged `frame` draws now (`ProjectScreenGrid.dragRect`).
    private func dragRect(of frame: ProjectScreenGrid.Frame) -> CGRect? {
        guard let drag else { return nil }
        return ProjectScreenGrid.dragRect(of: frame, translation: drag.translation, in: arrangement, columns: layout.columns, drawn: drawn)
    }

    private func remove(_ panel: String) {
        appState.removePanel(panel, of: project, in: windowState)
    }

    @ViewBuilder
    private func menu(for frame: ProjectScreenGrid.Frame) -> some View {
        if isEditing {
            // A size wider than the window has no place to check (`canPlace`).
            let sizes = PanelNames.sizes(of: frame.panel, extensionPanel: extensionPanels[frame.panel])
                .filter { $0 == frame.size || PanelArrangement.canPlace($0, columns: layout.columns) }
            if sizes.count > 1 {
                Picker("Size", selection: Binding(
                    get: { frame.size },
                    set: { size in
                        let (columns, drawn) = (layout.columns, drawn)
                        appState.editPanels(in: windowState) { $0.resize(frame.panel, to: size, columns: columns, drawn: drawn) }
                    }
                )) {
                    ForEach(sizes, id: \.self) { size in
                        Text(size.title).tag(size)
                    }
                }
                .pickerStyle(.inline)
                Divider()
            }
            ForEach(PanelMoveDirection.allCases, id: \.self) { direction in
                let (columns, drawn) = (layout.columns, drawn)
                Button(direction.title) {
                    appState.editPanels(in: windowState) { $0.move(frame.panel, direction, columns: columns, drawn: drawn) }
                }
                .disabled(columns < 2 || arrangement.place(of: frame.panel, moved: direction, columns: columns, drawn: drawn) == nil)
            }
            Divider()
        } else {
            Button("Edit Panels") { appState.beginEditingPanels(in: windowState) }
            Divider()
        }
        Button("Remove Panel") { remove(frame.panel) }
    }

    /// A local project with a folder. A remote project has no extension
    /// panels (design 017 §4, option A).
    static func hasExtensionPanels(_ project: Project) -> Bool {
        project.hasFolder && !project.isRemote
    }

    /// What the screen of `project` draws and runs, read once for each
    /// draw of the screen (`ProjectScreenGrid.panels`).
    struct Screen {
        /// The panels that draw, in stored order.
        let placed: [PanelArrangement.Placed]
        /// The extension panels that draw, by id.
        let extensionPanels: [String: ExtensionPanel]
        /// The extension panels that run while the screen shows.
        let running: [ExtensionPanel]
        /// Every installed extension panel, for the panel gallery.
        let installed: [ExtensionPanel]
        /// The arrangement that an edit starts from (`AppState.beginEditingPanels`).
        let editable: PanelArrangement

        /// The ids of the panels that draw: the panels that the rules of an
        /// edit count (`PanelArrangement`, UI review 0970).
        var shown: Set<String> { Set(placed.map(\.panel)) }
    }

    /// The extension panels that draw: each panel of a project that has
    /// extension panels, whatever its card shows. A panel that cannot run
    /// shows why, and never hides (Ethan, UI review 0927).
    static func drawing(_ panels: [ExtensionPanel], eligible: Bool) -> Set<String> {
        eligible ? Set(panels.map(\.id)) : []
    }

    /// The screen of `project` in `window`: while the window edits the
    /// panels of `project`, its draft is the stored arrangement.
    static func screen(for project: Project, appState: AppState, window: WindowState? = nil) -> Screen {
        let read = ExtensionPanel.read(appState.customPalettes)
        let eligible = hasExtensionPanels(project)
        let drawing = drawing(read.panels, eligible: eligible)
        let draft = window?.panelEdit.flatMap { $0.projectID == project.id ? $0.arrangement : nil }
        let stored = draft ?? appState.panelLayout.stored
        let offers = read.panels.map(\.offer)
        let editable = stored.map { PanelArrangement.resolve(stored: $0, extensionOffers: offers, settled: read.settled) }
            ?? PanelArrangement.firstEdit(extensionOffers: offers, drawing: drawing)
        let panels = ProjectScreenGrid.panels(
            stored: stored,
            installed: (read.panels.map(\.offer), read.settled),
            extensionPanels: eligible,
            drawing: drawing
        )
        let byID = Dictionary(read.panels.map { ($0.id, $0) }) { first, _ in first }
        return Screen(
            placed: panels.placed,
            extensionPanels: byID.filter { drawing.contains($0.key) },
            running: panels.running.compactMap { byID[$0] },
            installed: read.panels,
            editable: editable
        )
    }
}

extension View {
    /// Runs `panels` of `project` for as long as this view shows: one loop
    /// for each panel (`ExtensionPanelSchedule`). The project screen carries
    /// it, not the grid.
    func extensionPanelRuns(_ panels: [ExtensionPanel], for project: Project) -> some View {
        modifier(ExtensionPanelRunsModifier(project: project, panels: panels))
    }
}

private struct ExtensionPanelRunsModifier: ViewModifier {
    let project: Project
    let panels: [ExtensionPanel]

    @Environment(AppState.self)
    private var appState
    @Environment(WindowState.self)
    private var windowState

    func body(content: Content) -> some View {
        content
            .task(id: TaskID(project: project.id, panels: panels.map(\.runID))) {
                let (appState, windowState, project) = (appState, windowState, project)
                await ExtensionPanelSchedule.run(
                    panels,
                    isActive: { Self.isActive(windowState, in: appState) },
                    refresh: { panel in
                        await appState.extensionPanels.refresh(panel, in: project, store: appState.customPalettes)
                    }
                )
            }
            .onAppear {
                appState.customPalettes.reloadIfChanged()
                appState.panelLayout.reloadIfChanged()
            }
    }

    private struct TaskID: Hashable {
        let project: UUID
        let panels: [String]
    }

    /// Macterm is the active app and this window is on screen: a window
    /// that is minimized, on another space or covered runs nothing.
    private static func isActive(_ windowState: WindowState, in appState: AppState) -> Bool {
        guard NSApp.isActive, let window = appState.windowRegistry.nsWindow(for: windowState) else { return false }
        return window.occlusionState.contains(.visible)
    }
}

/// One panel in the panel's frame. An extension panel is a native
/// `GroupBox`. Macterm's own panels have no box, no fill and no border: only
/// their content shows (Ethan, UI review 0935). `onLattice` is false while
/// the panels are stacked at the full width, so a small panel then shows
/// what a medium one does.
struct ProjectPanelView: View {
    let panel: String
    let extensionPanel: ExtensionPanel?
    let size: PanelSize
    let project: Project
    let onLattice: Bool

    @Environment(ProjectStore.self)
    private var projectStore

    var body: some View {
        if let extensionPanel {
            // Stacked at the full width, a small panel shows what a medium
            // one does: its rows in full, or two stats.
            ExtensionPanelView(
                panel: extensionPanel,
                project: project,
                rowStyle: onLattice && size == .small ? .titleOnly : .full,
                statsSize: onLattice || size != .small ? size : .medium
            )
        } else {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch panel {
        case PanelOffer.project.id:
            // A project with no folder (Scratch Tabs) has no path to show,
            // as the window's subtitle has none.
            ProjectNamePanel(names: SidebarTree.names(of: project, in: projectStore), path: project.hasFolder ? project.path : nil)
        case PanelOffer.shortcuts.id:
            ShortcutsPanel()
        default:
            EmptyView()
        }
    }
}

/// The project panel (design 018 §2; Ethan, UI review 0919): the project's
/// path of names, and its folder under it in one line, cut in the middle. A
/// remote project's folder is `host:path`.
struct ProjectNamePanel: View {
    let names: [String]
    let path: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ProjectPathText.text(names)
                .font(Self.nameFont)
                .foregroundStyle(.primary)
                .lineLimit(1)
            if let path {
                Text(verbatim: path)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(path)
            }
        }
        .padding(.horizontal, 4)
    }

    static let nameFont = Font.system(size: 17, weight: .semibold)
}

/// The four shortcut hints: two in each line where they fit, else one in
/// each line (the stack, where the panel is 2 rows high,
/// `PanelOffer.stackedRows`; UI review 1030).
struct ShortcutsPanel: View {
    var body: some View {
        // Both axes: one hint in each line needs the 2 rows of the stack.
        // A strip of 1 row where two hints do not fit (a long translation
        // at 2 columns) keeps two in each line, with cut labels, and draws
        // over no other panel.
        ViewThatFits {
            ShortcutHints(perLine: 2)
            ShortcutHints(perLine: 1)
            ShortcutHints(perLine: 2)
        }
    }
}

/// The four shortcut hints, `perLine` in each line.
struct ShortcutHints: View {
    /// 1 or 2: the hints are 4.
    let perLine: Int

    @State
    private var preferences = Preferences.shared

    private var shortcuts: [(HotkeyAction, String)] {
        [
            (.newTab, String(localized: "New tab")),
            (.openProject, String(localized: "New project")),
            (.toggleCommandPalette, String(localized: "Command palette")),
            (.toggleSidebar, String(localized: "Toggle sidebar")),
        ]
    }

    /// See `WelcomeView.shortcutLabel` — same rebind-observability need.
    private func shortcutLabel(for action: HotkeyAction) -> String {
        _ = preferences.hotkeyVersion
        return HotkeyRegistry.displayString(for: HotkeyRegistry.selectedShortcutString(for: action))
    }

    var body: some View {
        let hints = shortcuts
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
            ForEach(Array(stride(from: 0, to: hints.count, by: perLine)), id: \.self) { first in
                GridRow {
                    hint(hints[first])
                    if perLine > 1 {
                        hint(hints[first + 1])
                            .padding(.leading, 14)
                    }
                }
            }
        }
        .padding(.horizontal, 4)
    }

    private func hint(_ hint: (HotkeyAction, String)) -> some View {
        HStack(spacing: 8) {
            Text(hint.1)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Text(shortcutLabel(for: hint.0))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
    }
}

/// An extension panel: a title line inside the box (the extension's icon
/// and the panel's name), then as many rows or stats as its size holds
/// (design 017 §1, §3; design 018 §1; Ethan, UI review 0935). The title
/// opens the root screen of the panel's palette (Ethan, inbox 0929). A row
/// and the stats open the palette at the panel's node.
private struct ExtensionPanelView: View {
    let panel: ExtensionPanel
    let project: Project
    let rowStyle: ExtensionPanelRow.Style
    /// The size whose stats show (`ExtensionPanelStats.count`).
    let statsSize: PanelSize

    @Environment(AppState.self)
    private var appState
    @Environment(ProjectStore.self)
    private var projectStore

    var body: some View {
        let display = panel.shown(appState.extensionPanels.card(panel, in: project).display)
        GroupBox {
            VStack(alignment: .leading, spacing: ExtensionPanelMetrics.titleGap) {
                ExtensionPanelTitle(name: panel.name, icon: panel.icon, problem: oldRowsProblem(display), open: openPalette)
                content(display)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(ExtensionPanelMetrics.padding)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: panel.name))
    }

    /// The error that the title's warning glyph shows: only a failed run
    /// that kept old rows (Ethan, UI review 0940). With no old rows, the
    /// error is the one line under the title, and the title has no glyph.
    private func oldRowsProblem(_ display: ExtensionPanelCard.Display) -> String? {
        if case let .rows(_, _, problem) = display { return problem }
        return nil
    }

    @ViewBuilder
    private func content(_ display: ExtensionPanelCard.Display) -> some View {
        switch display {
        case let .rows(rows, _, _):
            switch panel.template {
            case .list:
                ExtensionPanelRows(items: items(rows), style: rowStyle, run: run)
            case .stats:
                ExtensionPanelStats(rows: rows, size: statsSize, open: openNode)
            }
        case let .problem(problem):
            // In the center of the body, as the palette's notice (Ethan,
            // UI review 0967).
            Text(verbatim: problem)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(problem)
                .padding(ExtensionPanelRow.insets)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .empty:
            Text(verbatim: ExtensionPanelCard.emptyText)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .padding(ExtensionPanelRow.insets)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loading:
            // The spinner is in the body, under the title (Ethan, UI review
            // 0894). The panel has a fixed size, so the body does too.
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var context: PaletteContext {
        PaletteContext(appState: appState, projectStore: projectStore)
    }

    /// The rows as the palette builds them, so a row here does what the
    /// same palette row does (design 017 §5).
    private func items(_ rows: [CustomPaletteRow]) -> [PaletteItem] {
        guard let node = appState.customPalettes.palette(id: panel.paletteID)?.nodes[panel.node],
              let listing = node.listing
        else { return [] }
        let scope = CustomPaletteScope(target: panel.nodeTarget)
        return rows.enumerated().map { index, row in
            scope.listedItem(row, at: index, listing: listing, nodeIcon: node.fixedIcon, context: context)
        }
    }

    private func openNode() {
        appState.openCommandPalette(scope: .custom(panel.nodeTarget))
    }

    private func openPalette() {
        guard let target = panel.titleTarget(in: appState.customPalettes) else { return }
        appState.openCommandPalette(scope: .custom(target))
    }

    /// A click on a row, in the palette's order: ⌥-click runs its `alt:`,
    /// a row that enters a node opens the palette there with the row's
    /// exports and the path of its parents (`ExtensionPanel.rowPath`),
    /// else its action. ⌥ comes from the click's own event.
    private func run(_ item: PaletteItem) {
        let option = NSApp.currentEvent?.modifierFlags.contains(.option) == true
        switch panel.click(on: item, option: option, in: appState.customPalettes) {
        case let .alt(alt): alt.action()
        case let .open(path): appState.openCommandPalette(path: path)
        case .action: item.action()
        }
    }
}

/// The insets of an extension panel inside its `GroupBox`: even (Ethan, UI
/// review 0940) and loose (UI review 0947). With the box's own 5 pt, the
/// content is 15 pt from each of the four edges, and the title and each
/// row are 10 pt apart: a row has half the gap above and below it
/// (`ExtensionPanelRow.insets`), so the bottom padding is less by that half.
enum ExtensionPanelMetrics {
    static let inset: CGFloat = 10
    static let gap: CGFloat = 10
    /// Half the gap: above and below a row, and under the title.
    static let titleGap: CGFloat = gap / 2
    static let padding = EdgeInsets(top: inset, leading: inset, bottom: inset - titleGap, trailing: inset)
    /// The space between the title and the subtitle of a row.
    static let subtitleGap: CGFloat = 2
}

/// The title line of an extension panel, inside its box: the extension's
/// icon and the panel's name, muted and not bold (Ethan, UI review 0940),
/// as a button that opens the root screen of the panel's palette (Ethan,
/// inbox 0929). After a failed
/// run that kept old rows, it has the warning glyph, with the error as its
/// help text.
struct ExtensionPanelTitle: View {
    let name: String
    let icon: PaletteIcon
    let problem: String?
    let open: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: open) {
                HStack(spacing: 6) {
                    PaletteIconImage(icon: icon)
                    Text(verbatim: name)
                        .lineLimit(1)
                }
                .foregroundStyle(.secondary)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("Opens the palette"))
            Spacer(minLength: 0)
            if let problem {
                // The glyph that a palette row with a problem has: the last
                // run failed, and the old rows are under it.
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color(nsColor: .systemRed))
                    .help(problem)
                    .accessibilityLabel(problem)
            }
        }
    }
}

/// The stats of a panel with `template: stats` (issue 0856): each row as a
/// stat, its `detail:` as a large number and its `title:` under it, with
/// the row's dot. A small panel shows 1 stat, a medium or large panel 2
/// (`count`). A row with no `detail:` is not drawn: a stat with no number
/// would be a guess. The body is one button that opens the palette at the
/// panel's node, where each row does what it does in the palette.
struct ExtensionPanelStats: View {
    let rows: [CustomPaletteRow]
    let size: PanelSize
    let open: () -> Void

    /// The stats that a size shows, side by side: small 1, medium 2. A
    /// large panel shows the 2 of a medium one: no extension gives more
    /// than two counts (the GitHub extension gives pull requests and
    /// issues). `ProjectPanelGridTests` measures that they fit.
    static func count(for size: PanelSize) -> Int {
        size == .small ? 1 : 2
    }

    /// The rows that show: the first rows with a number.
    static func shown(_ rows: [CustomPaletteRow], size: PanelSize) -> [CustomPaletteRow] {
        Array(rows.filter { $0.detail != nil }.prefix(count(for: size)))
    }

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: ExtensionPanelMetrics.gap) {
                ForEach(Array(Self.shown(rows, size: size).enumerated()), id: \.offset) { _, row in
                    ExtensionPanelStat(row: row)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.top, ExtensionPanelMetrics.titleGap)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// One stat: the number in large type, and the label under it in the
/// secondary color, with the row's dot after it. A number that does not
/// fit shrinks to half its size, then is cut with an ellipsis, so a cut
/// number never reads as a whole one.
struct ExtensionPanelStat: View {
    let row: CustomPaletteRow

    var body: some View {
        VStack(alignment: .leading, spacing: ExtensionPanelMetrics.subtitleGap) {
            Text(verbatim: row.detail ?? "")
                .font(.largeTitle.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            HStack(spacing: 4) {
                Text(verbatim: row.title)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let state = row.state {
                    PaletteRowStateDot(state: state)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The rows of a list panel: as many as the panel's height holds
/// (`ViewThatFits` picks the longest list that fits). There is no "N More"
/// row (Ethan, 2026-12-12): the rest of the list is in the palette.
struct ExtensionPanelRows: View {
    let items: [PaletteItem]
    let style: ExtensionPanelRow.Style
    let run: (PaletteItem) -> Void

    var body: some View {
        ViewThatFits(in: .vertical) {
            ForEach(Array(stride(from: items.count, through: 0, by: -1)), id: \.self) { count in
                list(count)
            }
        }
    }

    /// The first `count` rows.
    func list(_ count: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.prefix(count).enumerated()), id: \.offset) { _, item in
                ExtensionPanelRow(item: item, style: style, run: run)
            }
        }
    }
}

/// A row of a list panel: the palette row's title, subtitle, detail and
/// state dot, in system colors, as a native button. A small panel shows
/// the title only. No icon: the panel's title has the extension's icon,
/// and on each row it repeated (Ethan, UI review 0877).
struct ExtensionPanelRow: View {
    enum Style {
        /// The title, subtitle, detail and state.
        case full
        /// The title only: the rows of a small panel.
        case titleOnly
    }

    /// The insets of every row of a panel: the rows and the error line.
    /// The panel's padding has the leading and trailing inset
    /// (`ExtensionPanelMetrics`); the rows touch, so the gap between two
    /// rows is twice `vertical`, the gap under the title.
    static let insets = EdgeInsets(top: vertical, leading: 0, bottom: vertical, trailing: 0)
    static let vertical: CGFloat = ExtensionPanelMetrics.titleGap

    let item: PaletteItem
    let style: Style
    let run: (PaletteItem) -> Void

    var body: some View {
        Button { run(item) } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: ExtensionPanelMetrics.subtitleGap) {
                    Text(verbatim: item.title)
                        .lineLimit(1)
                    if style == .full, let subtitle = item.subtitle {
                        Text(verbatim: subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: 4)
                if style == .full {
                    if let detail = item.detail {
                        // Laid out before the title, as in the palette row.
                        Text(verbatim: detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .layoutPriority(2)
                    }
                    if let state = item.state {
                        PaletteRowStateDot(state: state)
                    }
                }
            }
            .padding(Self.insets)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
