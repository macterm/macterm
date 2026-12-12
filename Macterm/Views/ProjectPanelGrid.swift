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

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(layout.frames, id: \.panel) { frame in
                ProjectPanelView(
                    panel: frame.panel,
                    extensionPanel: extensionPanels[frame.panel],
                    size: frame.size,
                    project: project,
                    onLattice: layout.columns > 1
                )
                .frame(width: frame.rect.width, height: frame.rect.height)
                .offset(x: frame.rect.minX, y: frame.rect.minY)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .animation(.default, value: layout)
    }

    /// A local project with a folder. A remote project has no extension
    /// panels (design 017 §4, option A).
    static func hasExtensionPanels(_ project: Project) -> Bool {
        project.hasFolder && !project.isRemote
    }

    /// The panels of the arrangement that draw on the screen of `project`,
    /// in stored order. A panel of an extension that is not installed, a
    /// panel with nothing to show and the Folder of a project with no
    /// folder draw nothing.
    static func shown(
        in project: Project,
        extensionPanels panels: [String: ExtensionPanel],
        appState: AppState
    ) -> [PanelArrangement.Placed] {
        appState.panelLayout.arrangement(in: appState.customPalettes).screen.filter { placed in
            switch placed.panel {
            case PanelOffer.title.id,
                 PanelOffer.shortcuts.id: true
            case PanelOffer.folder.id: project.hasFolder
            default: panels[placed.panel].map { appState.extensionPanels.card($0, in: project).display != .none } ?? false
            }
        }
    }

    /// The extension panels that are on the screen of `project`: the ones
    /// that run while the screen shows.
    static func extensionPanels(in project: Project, appState: AppState) -> [ExtensionPanel] {
        guard hasExtensionPanels(project) else { return [] }
        let placed = Set(appState.panelLayout.arrangement(in: appState.customPalettes).screen.map(\.panel))
        return ExtensionPanel.all(in: appState.customPalettes).filter { $0.places.contains(.screen) && placed.contains($0.id) }
    }
}

extension View {
    /// Runs the extension panels of `project` for as long as this view
    /// shows: one loop for each panel (`ExtensionPanelSchedule`). The project
    /// screen carries it, not the grid, because the grid goes away with its
    /// last panel.
    func extensionPanelRuns(for project: Project) -> some View {
        modifier(ExtensionPanelRunsModifier(project: project))
    }
}

private struct ExtensionPanelRunsModifier: ViewModifier {
    let project: Project

    @Environment(AppState.self)
    private var appState
    @Environment(WindowState.self)
    private var windowState

    func body(content: Content) -> some View {
        let panels = ProjectPanelGrid.extensionPanels(in: project, appState: appState)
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

/// One panel: its content in a native `GroupBox` that fills the panel's
/// frame. `onLattice` is false while the panels are stacked at the full
/// width, so a small panel then shows what a medium one does.
private struct ProjectPanelView: View {
    let panel: String
    let extensionPanel: ExtensionPanel?
    let size: PanelSize
    let project: Project
    let onLattice: Bool

    @Environment(ProjectStore.self)
    private var projectStore

    var body: some View {
        GroupBox {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var small: Bool {
        onLattice && size == .small
    }

    @ViewBuilder
    private var content: some View {
        switch panel {
        case PanelOffer.title.id:
            TitlePanel(names: SidebarTree.names(of: project, in: projectStore), lines: small ? 2 : 1)
        case PanelOffer.folder.id:
            FolderPanel(path: project.path)
        case PanelOffer.shortcuts.id:
            ShortcutsPanel()
        default:
            if let extensionPanel {
                ExtensionPanelView(panel: extensionPanel, project: project, rowStyle: small ? .titleOnly : .full)
            }
        }
    }
}

/// The project's path of names (design 018 §2). A small panel wraps it to
/// two lines.
private struct TitlePanel: View {
    let names: [String]
    let lines: Int

    var body: some View {
        ProjectPathText.text(names)
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(lines)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
    }
}

/// The project's folder in one line, cut in the middle. A remote project's
/// path is `host:path`.
private struct FolderPanel: View {
    let path: String

    var body: some View {
        Text(verbatim: path)
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.enabled)
            .help(path)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
    }
}

/// The four shortcut hints.
private struct ShortcutsPanel: View {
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
        VStack(alignment: .leading, spacing: 6) {
            ForEach(shortcuts, id: \.0) { action, label in
                HStack(spacing: 10) {
                    Text(label)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(shortcutLabel(for: action))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }
}

/// An extension panel: the extension's icon and the panel's name as the
/// title, then as many rows as its size holds (design 017 §1, §3; design
/// 018 §1). The title and the "N More" row open the palette at the
/// panel's node.
private struct ExtensionPanelView: View {
    let panel: ExtensionPanel
    let project: Project
    let rowStyle: ExtensionPanelRow.Style

    @Environment(AppState.self)
    private var appState
    @Environment(ProjectStore.self)
    private var projectStore

    var body: some View {
        let display = appState.extensionPanels.card(panel, in: project).display
        VStack(alignment: .leading, spacing: 4) {
            header(display)
                .padding(.horizontal, ExtensionPanelRow.insets.leading)
            content(display)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func header(_ display: ExtensionPanelCard.Display) -> some View {
        HStack(spacing: 6) {
            Button(action: openNode) {
                HStack(spacing: 6) {
                    PaletteIconImage(icon: panel.icon)
                        .foregroundStyle(.secondary)
                    Text(panel.name)
                        .lineLimit(1)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if let problem = display.problem {
                // The glyph that a palette row with a problem has: the last
                // run failed, with old rows under it or none.
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color(nsColor: .systemRed))
                    .help(problem)
                    .accessibilityLabel(problem)
            }
        }
        .font(.headline)
    }

    @ViewBuilder
    private func content(_ display: ExtensionPanelCard.Display) -> some View {
        switch display {
        case let .rows(rows, more, _):
            ExtensionPanelRows(items: items(rows), more: more, style: rowStyle, run: run, openMore: openNode)
        case let .problem(problem):
            Text(verbatim: problem)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(problem)
                .padding(ExtensionPanelRow.insets)
        case .loading:
            // The spinner is in the body, not beside the title (Ethan, UI
            // review 0894). The panel has a fixed size, so the body does too.
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .none:
            EmptyView()
        }
    }

    private var context: PaletteContext {
        PaletteContext(appState: appState, projectStore: projectStore)
    }

    private var target: CustomPaletteTarget {
        CustomPaletteTarget(
            paletteID: panel.paletteID,
            node: panel.node,
            exports: [:],
            pill: PalettePill(title: panel.name, icon: panel.icon)
        )
    }

    /// The rows as the palette builds them, so a row here does what the
    /// same palette row does (design 017 §5).
    private func items(_ rows: [CustomPaletteRow]) -> [PaletteItem] {
        guard let node = appState.customPalettes.palette(id: panel.paletteID)?.nodes[panel.node],
              let listing = node.listing
        else { return [] }
        let scope = CustomPaletteScope(target: target)
        return rows.enumerated().map { index, row in
            scope.listedItem(row, at: index, listing: listing, nodeIcon: node.icon, context: context)
        }
    }

    private func openNode() {
        appState.openCommandPalette(scope: .custom(target))
    }

    /// A click on a row, in the palette's order: ⌥-click runs its `alt:`,
    /// a row that enters a node opens the palette there with the row's
    /// exports, else its action. ⌥ comes from the click's own event.
    private func run(_ item: PaletteItem) {
        if NSApp.currentEvent?.modifierFlags.contains(.option) == true, let alt = item.alt {
            alt.action()
        } else if let scope = item.opensScope {
            appState.openCommandPalette(scope: scope)
        } else {
            item.action()
        }
    }
}

/// The rows of a list panel: as many as the panel's height holds, then
/// "N More" for the rest (`ViewThatFits` picks the longest list that fits).
/// The count is the rows that the run did not give (`more`) plus the rows
/// that do not fit.
struct ExtensionPanelRows: View {
    let items: [PaletteItem]
    let more: Int
    let style: ExtensionPanelRow.Style
    let run: (PaletteItem) -> Void
    let openMore: () -> Void

    var body: some View {
        ViewThatFits(in: .vertical) {
            ForEach(Array(stride(from: items.count, through: 0, by: -1)), id: \.self) { count in
                list(count)
            }
        }
    }

    /// The first `count` rows and the "N More" row when rows are left.
    func list(_ count: Int) -> some View {
        let hidden = more + items.count - count
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.prefix(count).enumerated()), id: \.offset) { _, item in
                ExtensionPanelRow(item: item, style: style, run: run)
            }
            if hidden > 0 {
                // A row like the others, so it has the same insets and the
                // same target.
                Button(action: openMore) {
                    HStack(spacing: 0) {
                        Text("\(hidden) More", comment: "The last row of a panel card: how many rows the card does not show")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(ExtensionPanelRow.insets)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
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

    /// The insets of every row of a panel: the rows, "N More" and the error
    /// line. The same on the leading and the trailing edge; the rows touch,
    /// so the gap between two rows is twice `vertical`.
    static let insets = EdgeInsets(top: vertical, leading: 6, bottom: vertical, trailing: 6)
    static let vertical: CGFloat = 4

    let item: PaletteItem
    let style: Style
    let run: (PaletteItem) -> Void

    var body: some View {
        Button { run(item) } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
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
