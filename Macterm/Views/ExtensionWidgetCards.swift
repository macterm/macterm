import AppKit
import SwiftUI

/// The cards of the extension widgets on a project screen (design 017 §2):
/// native `GroupBox`es in an adaptive grid. Only the cards that have
/// something to show are in the grid, so a hidden card leaves no gap. The
/// project screen leaves the grid out when no card shows
/// (`ExtensionWidgetCards.showsCards`), so nothing moves.
///
/// App chrome: system colors and materials, never the terminal theme.
struct ExtensionWidgetCards: View {
    let project: Project

    @Environment(AppState.self)
    private var appState

    static let minimumWidth: CGFloat = 280
    static let spacing: CGFloat = 12
    /// At most three cards in a row.
    static let maximumWidth: CGFloat = 3 * minimumWidth + 2 * spacing

    /// A local project with a folder. A remote project has no widgets
    /// (design 017 §4, option A).
    static func hasWidgets(_ project: Project) -> Bool {
        project.hasFolder && !project.isRemote
    }

    /// The widgets of `project` whose card shows now.
    static func shown(in project: Project, appState: AppState) -> [ExtensionWidget] {
        guard hasWidgets(project) else { return [] }
        return ExtensionWidget.all(in: appState.customPalettes)
            .filter { appState.extensionWidgets.card($0, in: project).display != .none }
    }

    static func showsCards(_ project: Project, appState: AppState) -> Bool {
        !shown(in: project, appState: appState).isEmpty
    }

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: Self.minimumWidth), spacing: Self.spacing, alignment: .top)],
            alignment: .leading,
            spacing: Self.spacing
        ) {
            ForEach(Self.shown(in: project, appState: appState)) { widget in
                ExtensionWidgetCardView(widget: widget, project: project)
            }
        }
    }
}

extension View {
    /// Runs the widgets of `project` for as long as this view shows: one
    /// loop for each widget (`ExtensionWidgetSchedule`). The project screen
    /// carries it, not the grid, because the grid goes away with its last
    /// card.
    func extensionWidgetRuns(for project: Project) -> some View {
        modifier(ExtensionWidgetRunsModifier(project: project))
    }
}

private struct ExtensionWidgetRunsModifier: ViewModifier {
    let project: Project

    @Environment(AppState.self)
    private var appState
    @Environment(WindowState.self)
    private var windowState

    func body(content: Content) -> some View {
        let widgets = ExtensionWidgetCards.hasWidgets(project) ? ExtensionWidget.all(in: appState.customPalettes) : []
        content
            .task(id: TaskID(project: project.id, widgets: widgets.map(\.id))) {
                let (appState, windowState, project) = (appState, windowState, project)
                await ExtensionWidgetSchedule.run(
                    widgets,
                    isActive: { Self.isActive(windowState, in: appState) },
                    refresh: { widget in
                        await appState.extensionWidgets.refresh(widget, in: project, store: appState.customPalettes)
                    }
                )
            }
            .onAppear { appState.customPalettes.reloadIfChanged() }
    }

    private struct TaskID: Hashable {
        let project: UUID
        let widgets: [String]
    }

    /// Macterm is the active app and this window is on screen: a window
    /// that is minimized, on another space or covered runs nothing.
    private static func isActive(_ windowState: WindowState, in appState: AppState) -> Bool {
        guard NSApp.isActive, let window = appState.windowRegistry.nsWindow(for: windowState) else { return false }
        return window.occlusionState.contains(.visible)
    }
}

/// One widget's card: the extension's icon and the widget's name as the
/// title, then the rows (design 017 §1, §3). The title and the "N More" row
/// open the palette at the widget's node.
private struct ExtensionWidgetCardView: View {
    let widget: ExtensionWidget
    let project: Project

    @Environment(AppState.self)
    private var appState
    @Environment(ProjectStore.self)
    private var projectStore

    var body: some View {
        let display = appState.extensionWidgets.card(widget, in: project).display
        if display != .none {
            GroupBox {
                content(display)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                header(display)
            }
        }
    }

    private func header(_ display: ExtensionWidgetCard.Display) -> some View {
        HStack(spacing: 6) {
            Button(action: openNode) {
                HStack(spacing: 6) {
                    PaletteIconImage(icon: widget.icon)
                        .foregroundStyle(.secondary)
                    Text(widget.name)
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
            if display == .loading {
                ProgressView().controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private func content(_ display: ExtensionWidgetCard.Display) -> some View {
        switch display {
        case let .rows(rows, more, _):
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(items(rows).enumerated()), id: \.offset) { _, item in
                    ExtensionWidgetRow(item: item, run: run)
                }
                if more > 0 {
                    // A row like the others, so it has the same insets and
                    // the same target.
                    Button(action: openNode) {
                        HStack(spacing: 0) {
                            Text("\(more) More", comment: "The last row of a widget card: how many rows the card does not show")
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                        .padding(ExtensionWidgetRow.insets)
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
                .padding(ExtensionWidgetRow.insets)
        case .loading,
             .none:
            EmptyView()
        }
    }

    private var context: PaletteContext {
        PaletteContext(appState: appState, projectStore: projectStore)
    }

    private var target: CustomPaletteTarget {
        CustomPaletteTarget(
            paletteID: widget.paletteID,
            node: widget.node,
            exports: [:],
            pill: PalettePill(title: widget.name, icon: widget.icon)
        )
    }

    /// The rows as the palette builds them, so a row here does what the
    /// same palette row does (design 017 §5).
    private func items(_ rows: [CustomPaletteRow]) -> [PaletteItem] {
        guard let node = appState.customPalettes.palette(id: widget.paletteID)?.nodes[widget.node],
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

/// A row of a widget card: the palette row's title, subtitle, detail and
/// state dot, in system colors, as a native button. No icon: the card's
/// title has the extension's icon, and on each row it repeated (Ethan,
/// UI review 0877).
private struct ExtensionWidgetRow: View {
    /// The insets of every row of a card: the rows, "N More" and the error
    /// line. The same on the leading and the trailing edge; the rows touch,
    /// so the gap between two rows is twice `vertical`.
    static let insets = EdgeInsets(top: vertical, leading: 6, bottom: vertical, trailing: 6)
    static let vertical: CGFloat = 4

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
