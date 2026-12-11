import AppKit
import SwiftUI

/// The cards of the extension widgets on a project screen (design 017 §2):
/// a native adaptive grid of `GroupBox`es, each at least `minimumWidth`
/// wide. A local project with a folder only: a remote project has no
/// widgets (§4, option A). A card with no rows to show is not drawn.
///
/// App chrome: system colors and materials, never the terminal theme.
struct ExtensionWidgetCards: View {
    let project: Project

    @Environment(AppState.self)
    private var appState
    @Environment(WindowState.self)
    private var windowState

    static let minimumWidth: CGFloat = 280
    static let spacing: CGFloat = 12
    /// Three cards and their gaps: a wide window gets two or three columns,
    /// not a row of cards across the whole screen.
    static let maximumWidth: CGFloat = 3 * minimumWidth + 2 * spacing

    static func shows(_ project: Project) -> Bool {
        project.hasFolder && !project.isRemote
    }

    private var widgets: [ExtensionWidget] {
        ExtensionWidget.all(in: appState.customPalettes)
    }

    var body: some View {
        let widgets = widgets
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: Self.minimumWidth), spacing: Self.spacing, alignment: .top)],
            alignment: .leading,
            spacing: Self.spacing
        ) {
            ForEach(widgets) { widget in
                ExtensionWidgetCardView(widget: widget, project: project)
            }
        }
        // One loop for each widget, for as long as the project screen
        // shows. The cards come and go with their rows; the runs do not.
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
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            for widget in widgets {
                Task { await refresh(widget) }
            }
        }
        .onAppear { appState.customPalettes.reloadIfChanged() }
    }

    private struct TaskID: Hashable {
        let project: UUID
        let widgets: [String]
    }

    private func refresh(_ widget: ExtensionWidget) async {
        await appState.extensionWidgets.refresh(widget, in: project, store: appState.customPalettes)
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
            .help(String(
                localized: "Open \(widget.name) in the command palette",
                comment: "Help of a widget card's title. The value is the widget name."
            ))
            if case let .rows(_, _, problem?) = display {
                // The glyph that a palette row with a problem has.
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
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(items(rows).enumerated()), id: \.offset) { _, item in
                    ExtensionWidgetRow(item: item, run: run)
                }
                if more > 0 {
                    Button(action: openNode) {
                        Text("\(more) More", comment: "The last row of a widget card: how many rows the card does not show")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 3)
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

    /// A click on a row: a row that enters a node opens the palette there,
    /// with the row's exports; ⌥-click runs its `alt:`; else its action.
    /// Decided from the click's own event, as the palette decides.
    private func run(_ item: PaletteItem) {
        if let scope = item.opensScope {
            appState.openCommandPalette(scope: scope)
        } else if NSApp.currentEvent?.modifierFlags.contains(.option) == true, let alt = item.alt {
            alt.action()
        } else {
            item.action()
        }
    }
}

/// A row of a widget card: the palette row's parts (icon, title, subtitle,
/// detail, state dot) in system colors, as a native button.
private struct ExtensionWidgetRow: View {
    let item: PaletteItem
    let run: (PaletteItem) -> Void

    var body: some View {
        Button { run(item) } label: {
            HStack(spacing: 8) {
                if let icon = item.icon {
                    PaletteIconImage(icon: icon)
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                }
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
            .padding(.vertical, 3)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
