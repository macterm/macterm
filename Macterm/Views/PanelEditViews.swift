import SwiftUI

/// The look of a panel in Edit Panels (design 018 §3): the accent outline
/// of an edited desktop widget, and a remove button (−) at the top-left
/// corner, as in the system's widget editing. Macterm's own panels draw no
/// box (UI review 0935), so edit mode also tints their bounds.
struct PanelEditChrome: ViewModifier {
    let isEditing: Bool
    let isBuiltIn: Bool
    let title: String
    let remove: () -> Void

    func body(content: Content) -> some View {
        content
            .background {
                if isEditing, isBuiltIn {
                    RoundedRectangle(cornerRadius: PanelEditMetrics.cornerRadius)
                        .fill(Color.accentColor.opacity(0.08))
                }
            }
            .overlay {
                if isEditing {
                    RoundedRectangle(cornerRadius: PanelEditMetrics.cornerRadius)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
            .overlay(alignment: .topLeading) {
                if isEditing {
                    // The style of the Add Panel button (Ethan, UI review
                    // 0985), as a circle (UI review 1005): the same native
                    // button, so the bezel is the click target, and the
                    // whole of it takes a click.
                    Button(action: remove) {
                        PanelScreenGlyph(systemName: "minus")
                    }
                    .panelScreenButtonStyle(shape: .circle)
                    .help(String(localized: "Remove Panel"))
                    .accessibilityLabel(Text(
                        "Remove \(title)",
                        comment: "Accessibility label of the remove button of a panel; the argument is the panel's name"
                    ))
                    // The button's center on the panel's corner, so a part
                    // of it is outside the box and the panel's icon and
                    // title stay free (Ethan, UI reviews 0985 and 0998).
                    // Not an alignment guide: the overlay ignored it, and
                    // the whole button was inside the panel. The grid's
                    // padding holds the outside part.
                    .position(.zero)
                }
            }
    }
}

enum PanelEditMetrics {
    /// The corner of the outline: the corner of a `GroupBox`.
    static let cornerRadius: CGFloat = 8
}

/// The label of a glyph button of the project screen, (+) and (−): the
/// symbol in a line of text, so the button has the height of a button with
/// a title, such as Done (Ethan, UI review 0985). An icon-only `Label` is
/// as high as its glyph, which is less than a line of text.
struct PanelScreenGlyph: View {
    let systemName: String

    var body: some View {
        Text(Image(systemName: systemName))
    }
}

/// The buttons at the bottom right of the project screen (Ethan, UI review
/// 0961): Customize, which starts Edit Panels, and in edit mode Add Panel
/// (+), which opens the panel gallery, and Done, in the same place. They
/// are over the grid, never in it, and the screen leaves room for them
/// (`safeAreaInset`), so they never cover a panel. Escape is Done too, but
/// not while the palette is up: there Escape is the palette's.
struct PanelScreenBar: View {
    let buttons: PanelScreenButtons
    let escapeEnds: Bool
    let customize: () -> Void
    let add: () -> Void
    let done: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            switch buttons {
            case .customize:
                Button("Customize", action: customize)
            case .editing:
                Button(action: add) {
                    PanelScreenGlyph(systemName: "plus")
                }
                .help(String(localized: "Add Panel"))
                .accessibilityLabel(Text("Add Panel"))
                Button("Done", action: done)
                    .keyboardShortcut(escapeEnds ? .cancelAction : nil)
            }
        }
        .panelScreenButtonStyle()
        .padding(PanelScreenBar.inset)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    /// The space between the buttons and the corner of the screen.
    static let inset: CGFloat = 20
}

extension View {
    /// The look of the Done button of a desktop widget in edit mode
    /// (`DesktopWidgetContentView.configureDoneButton`, Ethan, UI review
    /// 0968): a capsule at the regular size, glass where the window has
    /// glass (`WindowAppearance.glassSupported`), the title in the label
    /// color. Before glass, the widget's button is the `.inline` bezel,
    /// which SwiftUI does not have: a bordered capsule is the nearest. The
    /// remove button (−) of a panel has the same look (UI review 0985) with
    /// the native circle as its `shape` (UI review 1005).
    func panelScreenButtonStyle(shape: ButtonBorderShape = .capsule) -> some View {
        Group {
            if #available(macOS 26.0, *), WindowAppearance.glassSupported {
                buttonStyle(.glass)
            } else {
                buttonStyle(.bordered)
            }
        }
        .buttonBorderShape(shape)
        .controlSize(.regular)
    }
}

/// The names and sizes of a panel, for the menus, the gallery and
/// VoiceOver.
enum PanelNames {
    static func title(of id: String, extensionPanel: ExtensionPanel?) -> String {
        switch id {
        case PanelOffer.project.id: String(localized: "Project")
        case PanelOffer.shortcuts.id: String(localized: "Shortcuts", comment: "Name of the shortcuts panel of the project screen")
        default: extensionPanel?.name ?? id
        }
    }

    /// The sizes that the panel can have (`PanelOffer.sizes`).
    static func sizes(of id: String, extensionPanel: ExtensionPanel?) -> [PanelSize] {
        if let offer = PanelOffer.builtIn.first(where: { $0.id == id }) { return offer.sizes }
        return extensionPanel?.offer.sizes ?? PanelSize.extensionSizes
    }
}

extension PanelSize {
    var title: String {
        switch self {
        case .small: String(localized: "Small")
        case .medium: String(localized: "Medium")
        case .large: String(localized: "Large")
        case .wide: String(localized: "Wide", comment: "Size of a panel")
        }
    }
}

extension PanelMoveDirection {
    var title: String {
        switch self {
        case .up: String(localized: "Move Up", comment: "Context menu item that moves a panel")
        case .down: String(localized: "Move Down", comment: "Context menu item that moves a panel")
        case .left: String(localized: "Move Left", comment: "Context menu item that moves a panel")
        case .right: String(localized: "Move Right", comment: "Context menu item that moves a panel")
        }
    }
}

/// The panel gallery (design 018 §3, Add): a sidebar with Macterm and each
/// installed extension that has panels for the project screen, and each of
/// their panels that is not on the screen, as a preview with a size menu
/// and an Add button.
struct PanelGallery: View {
    let project: Project
    /// The installed extension panels (`ProjectPanelGrid.Screen.installed`):
    /// none for a project that draws no extension panel
    /// (`ProjectPanelGrid.hasExtensionPanels`).
    let installed: [ExtensionPanel]
    /// The panels on the screen now.
    let onScreen: Set<String>
    let add: (PanelOffer, PanelSize) -> Void

    @Environment(\.dismiss)
    private var dismiss
    @State
    private var source: String? = PanelOffer.macterm

    private struct Source: Identifiable {
        let id: String
        let name: String
        let icon: PaletteIcon?
    }

    private var forScreen: [ExtensionPanel] {
        installed.filter { $0.places.contains(.screen) }
    }

    private var sources: [Source] {
        var sources = [Source(id: PanelOffer.macterm, name: "Macterm", icon: nil)]
        for panel in forScreen {
            let owner = PanelOffer.owner(of: panel.id)
            if !sources.contains(where: { $0.id == owner }) {
                sources.append(Source(id: owner, name: panel.extensionName, icon: panel.icon))
            }
        }
        return sources
    }

    var body: some View {
        NavigationSplitView {
            List(sources, selection: $source) { source in
                Label {
                    Text(verbatim: source.name)
                } icon: {
                    if let icon = source.icon {
                        PaletteIconImage(icon: icon)
                    } else {
                        Image(systemName: "terminal")
                    }
                }
                .tag(source.id)
            }
            .navigationSplitViewColumnWidth(180)
        } detail: {
            detail
        }
        // The detail fits a wide preview (`PanelSize.wide`) with its padding.
        .frame(minWidth: 820, minHeight: 460)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        let items = items(of: source ?? PanelOffer.macterm)
        if items.isEmpty {
            ContentUnavailableView {
                Label("No Panels to Add", systemImage: "square.grid.2x2")
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    ForEach(items, id: \.offer.id) { item in
                        PanelGalleryItem(project: project, offer: item.offer, extensionPanel: item.panel) { size in
                            add(item.offer, size)
                        }
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func items(of source: String) -> [(offer: PanelOffer, panel: ExtensionPanel?)] {
        let all: [(offer: PanelOffer, panel: ExtensionPanel?)] = source == PanelOffer.macterm
            ? PanelOffer.builtIn.filter { $0.places.contains(.screen) }.map { ($0, nil) }
            : forScreen.filter { PanelOffer.owner(of: $0.id) == source }.map { ($0.offer, $0) }
        return all.filter { !onScreen.contains($0.offer.id) }
    }
}

/// One panel of the gallery: a preview at the size that the menu picks, the
/// menu and Add. An extension panel runs once for its preview, because only
/// the panels on the screen run.
private struct PanelGalleryItem: View {
    let project: Project
    let offer: PanelOffer
    let extensionPanel: ExtensionPanel?
    let add: (PanelSize) -> Void

    @Environment(AppState.self)
    private var appState
    @State
    private var size: PanelSize?

    var body: some View {
        let size = size ?? offer.size
        let rect = ProjectScreenGrid.rect(of: PanelLattice.Area(cell: .init(column: 0, row: 0), span: size.span))
        // The controls are over the preview: beside a wide preview they
        // went out of the sheet (UI review 0961).
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if offer.sizes.count > 1 {
                    Picker("Size", selection: Binding(get: { size }, set: { self.size = $0 })) {
                        ForEach(offer.sizes, id: \.self) { size in
                            Text(size.title).tag(size)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }
                Button("Add") { add(size) }
            }
            ProjectPanelView(panel: offer.id, extensionPanel: extensionPanel, size: size, project: project, onLattice: true)
                .disabled(true)
                .allowsHitTesting(false)
                .frame(width: rect.width, height: rect.height)
                .accessibilityLabel(Text(verbatim: PanelNames.title(of: offer.id, extensionPanel: extensionPanel)))
        }
        .task(id: extensionPanel?.runID) {
            guard let extensionPanel else { return }
            await appState.extensionPanels.refresh(extensionPanel, in: project, store: appState.customPalettes)
        }
    }
}
