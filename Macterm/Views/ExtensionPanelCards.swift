import AppKit
import SwiftUI

/// The cards of the extension panels on a project screen (design 017 §2):
/// native `GroupBox`es in an adaptive grid. Only the cards that have
/// something to show are in the grid, so a hidden card leaves no gap. The
/// project screen leaves the grid out when no card shows, and shows its
/// shortcut hints in its place (`ExtensionPanelCards.showsCards`).
///
/// App chrome: system colors and materials, never the terminal theme.
struct ExtensionPanelCards: View {
    let project: Project

    @Environment(AppState.self)
    private var appState

    static let minimumWidth: CGFloat = 280
    static let spacing: CGFloat = 12
    /// At most three cards in a row.
    static let maximumWidth: CGFloat = 3 * minimumWidth + 2 * spacing

    /// A local project with a folder. A remote project has no panels
    /// (design 017 §4, option A).
    static func hasPanels(_ project: Project) -> Bool {
        project.hasFolder && !project.isRemote
    }

    /// The panels of `project` whose card shows now.
    static func shown(in project: Project, appState: AppState) -> [ExtensionPanel] {
        guard hasPanels(project) else { return [] }
        return screenPanels(in: appState.customPalettes)
            .filter { appState.extensionPanels.card($0, in: project).display != .none }
    }

    /// The panels that can show on the project screen (`place:`).
    @MainActor
    static func screenPanels(in store: CustomPaletteStore) -> [ExtensionPanel] {
        ExtensionPanel.all(in: store).filter { $0.places.contains(.screen) }
    }

    static func showsCards(_ project: Project, appState: AppState) -> Bool {
        !shown(in: project, appState: appState).isEmpty
    }

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: Self.minimumWidth), spacing: Self.spacing, alignment: .topLeading)],
            alignment: .leading,
            spacing: Self.spacing
        ) {
            ForEach(Self.shown(in: project, appState: appState)) { panel in
                ExtensionPanelCardView(panel: panel, project: project)
            }
        }
    }
}

extension View {
    /// Runs the panels of `project` for as long as this view shows: one
    /// loop for each panel (`ExtensionPanelSchedule`). The project screen
    /// carries it, not the grid, because the grid goes away with its last
    /// card.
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
        let panels = ExtensionPanelCards.hasPanels(project) ? ExtensionPanelCards.screenPanels(in: appState.customPalettes) : []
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
            .onAppear { appState.customPalettes.reloadIfChanged() }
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

/// One panel's card: the extension's icon and the panel's name as the
/// title, then the rows (design 017 §1, §3). The title and the "N More" row
/// open the palette at the panel's node.
private struct ExtensionPanelCardView: View {
    let panel: ExtensionPanel
    let project: Project

    @Environment(AppState.self)
    private var appState
    @Environment(ProjectStore.self)
    private var projectStore

    var body: some View {
        let display = appState.extensionPanels.card(panel, in: project).display
        if display != .none {
            GroupBox {
                content(display)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                header(display)
            }
            // The card fills its column, whatever its content, so a card is
            // never only as wide as its title (UI review 0893).
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func header(_ display: ExtensionPanelCard.Display) -> some View {
        HStack(spacing: 6) {
            Button(action: openNode) {
                HStack(spacing: 6) {
                    PaletteIconImage(icon: panel.icon)
                        .foregroundStyle(.secondary)
                    Text(panel.name)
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
    }

    @ViewBuilder
    private func content(_ display: ExtensionPanelCard.Display) -> some View {
        switch display {
        case let .rows(rows, more, _):
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(items(rows).enumerated()), id: \.offset) { _, item in
                    ExtensionPanelRow(item: item, run: run)
                }
                if more > 0 {
                    // A row like the others, so it has the same insets and
                    // the same target.
                    Button(action: openNode) {
                        HStack(spacing: 0) {
                            Text("\(more) More", comment: "The last row of a panel card: how many rows the card does not show")
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                        .padding(ExtensionPanelRow.insets)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        case let .problem(problem):
            Text(verbatim: problem)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(problem)
                .padding(ExtensionPanelRow.insets)
        case .loading:
            // The spinner is in the body, not beside the title, and the
            // body has a fixed height while it loads (Ethan, UI review 0894).
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, minHeight: ExtensionPanelRow.loadingHeight)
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
            scope.listedItem(row, at: index, listing: listing, nodeIcon: node.fixedIcon, context: context)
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

/// A row of a panel card: the palette row's title, subtitle, detail and
/// state dot, in system colors, as a native button. No icon: the card's
/// title has the extension's icon, and on each row it repeated (Ethan,
/// UI review 0877).
private struct ExtensionPanelRow: View {
    /// The insets of every row of a card: the rows, "N More" and the error
    /// line. The same on the leading and the trailing edge; the rows touch,
    /// so the gap between two rows is twice `vertical`.
    static let insets = EdgeInsets(top: vertical, leading: 6, bottom: vertical, trailing: 6)
    static let vertical: CGFloat = 4
    /// The height of a card's body during its first run: about three rows
    /// with one line each.
    static let loadingHeight: CGFloat = 72

    let item: PaletteItem
    let run: (PaletteItem) -> Void

    var body: some View {
        Button { run(item) } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: item.title)
                        .lineLimit(1)
                    if let subtitle = item.subtitle {
                        Text(verbatim: subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: 4)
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
            .padding(Self.insets)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
