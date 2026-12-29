import SwiftUI

/// The look of a card in Edit Cards (design 018 §3): the accent outline
/// of an edited desktop widget, and a remove button (−) at the top-left
/// corner, as in the system's widget editing. The project card and
/// Shortcuts draw no box (UI review 0935), so edit mode also tints their
/// bounds.
///
/// Every card has its outline, its tint and its remove button at the same
/// place: the edges of the card in the grid (Ethan, UI review 1201). The
/// line itself is outside those edges, because the text of the project card
/// and Shortcuts starts at them (UI review 1189).
struct CardEditChrome: ViewModifier {
    let isEditing: Bool
    let hasNoBox: Bool
    let title: String
    let remove: () -> Void

    func body(content: Content) -> some View {
        content
            .background {
                if isEditing, hasNoBox {
                    RoundedRectangle(cornerRadius: CardEditMetrics.cornerRadius)
                        .fill(Color.accentColor.opacity(0.08))
                }
            }
            .overlay {
                if isEditing {
                    RoundedRectangle(cornerRadius: CardEditMetrics.cornerRadius + CardEditMetrics.lineWidth)
                        .strokeBorder(Color.accentColor, lineWidth: CardEditMetrics.lineWidth)
                        .padding(-CardEditMetrics.lineWidth)
                }
            }
            .overlay(alignment: .topLeading) {
                if isEditing {
                    // The style of the Add Card button (Ethan, UI review
                    // 0985), as a circle (UI review 1005): the same native
                    // button, so the bezel is the click target, and the
                    // whole of it takes a click.
                    Button(action: remove) {
                        CardScreenGlyph(systemName: "minus")
                    }
                    .cardScreenButtonStyle(shape: .circle)
                    .appKitHelp(verbatim: String(localized: "Remove Card"))
                    .accessibilityLabel(Text(
                        "Remove \(title)",
                        comment: "Accessibility label of the remove button of a card; the argument is the card's name"
                    ))
                    // The button's center on the card's corner, so a part
                    // of it is outside the box and the card's icon and
                    // title stay free (Ethan, UI reviews 0985 and 0998).
                    // Not an alignment guide: the overlay ignored it, and
                    // the whole button was inside the card. The grid's
                    // padding holds the outside part.
                    .position(.zero)
                }
            }
    }
}

enum CardEditMetrics {
    /// The corner of the tint and of the inner edge of the outline: the
    /// corner of a `GroupBox`.
    static let cornerRadius: CGFloat = 8
    /// The width of the outline, which is all outside the card.
    static let lineWidth: CGFloat = 2
}

/// The label of a glyph button of the project screen, (+) and (−): the
/// symbol in a line of text, so the button has the height of a button with
/// a title, such as Done (Ethan, UI review 0985). An icon-only `Label` is
/// as high as its glyph, which is less than a line of text.
struct CardScreenGlyph: View {
    let systemName: String

    var body: some View {
        Text(Image(systemName: systemName))
    }
}

/// The buttons at the bottom right of the project screen (Ethan, UI review
/// 0961): Customize, which starts Edit Cards, and in edit mode Add Card
/// (+), which opens the card gallery, and Done, in the same place. They
/// are over the grid, never in it, and the screen leaves room for them
/// (`safeAreaInset`), so they never cover a card. Escape is Done too, but
/// not while the palette is up: there Escape is the palette's.
struct CardScreenBar: View {
    let buttons: CardScreenButtons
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
                    CardScreenGlyph(systemName: "plus")
                }
                .appKitHelp(verbatim: String(localized: "Add Card"))
                .accessibilityLabel(Text("Add Card"))
                Button("Done", action: done)
                    .keyboardShortcut(escapeEnds ? .cancelAction : nil)
            }
        }
        .cardScreenButtonStyle()
        .padding(CardScreenBar.inset)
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
    /// remove button (−) of a card has the same look (UI review 0985) with
    /// the native circle as its `shape` (UI review 1005).
    func cardScreenButtonStyle(shape: ButtonBorderShape = .capsule) -> some View {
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

/// The names and sizes of a card, for the menus, the gallery and
/// VoiceOver.
enum CardNames {
    static func title(of id: String, extensionCard: ExtensionCard?) -> String {
        switch id {
        case CardOffer.project.id: String(localized: "Project")
        case CardOffer.shortcuts.id: String(localized: "Shortcuts", comment: "Name of the shortcuts card of the project screen")
        case CardOffer.git.id: String(localized: "Git")
        case CardOffer.cpu.id: String(localized: "CPU")
        case CardOffer.memory.id: String(localized: "Memory", comment: "Name of the card of the memory of this Mac")
        case CardOffer.network.id: String(localized: "Network", comment: "Name of the card of the network rate of this Mac")
        case CardOffer.disk.id: String(localized: "Disk", comment: "Name of the card of the free disk space of the project's volume")
        case CardOffer.ports.id: String(
                localized: "Ports",
                comment: "Name of the card of the TCP ports that the project's processes listen on"
            )
        default: extensionCard?.name ?? id
        }
    }

    /// The sizes that the card can have (`CardOffer.sizes`).
    static func sizes(of id: String, extensionCard: ExtensionCard?) -> [CardSize] {
        if let offer = CardOffer.builtIn.first(where: { $0.id == id }) { return offer.sizes }
        return extensionCard?.offer.sizes ?? CardSize.extensionSizes
    }
}

extension CardSize {
    var title: String {
        switch self {
        case .small: String(localized: "Small")
        case .medium: String(localized: "Medium")
        case .large: String(localized: "Large")
        case .wide: String(localized: "Wide", comment: "Size of a card")
        }
    }
}

extension CardMoveDirection {
    var title: String {
        switch self {
        case .up: String(localized: "Move Up", comment: "Context menu item that moves a card")
        case .down: String(localized: "Move Down", comment: "Context menu item that moves a card")
        case .left: String(localized: "Move Left", comment: "Context menu item that moves a card")
        case .right: String(localized: "Move Right", comment: "Context menu item that moves a card")
        }
    }
}

/// The card gallery (design 018 §3, Add): a sidebar with Macterm and each
/// installed extension that has cards for the project screen, and each of
/// their cards that is not on the screen, as a preview with a size menu
/// and an Add button.
struct CardGallery: View {
    let project: Project
    /// The installed extension cards (`ProjectCardGrid.Screen.installed`):
    /// none for a project that draws no extension card
    /// (`ProjectCardGrid.hasExtensionCards`).
    let installed: [ExtensionCard]
    /// The cards on the screen now.
    let onScreen: Set<String>
    let add: (CardOffer, CardSize) -> Void

    @Environment(\.dismiss)
    private var dismiss
    @State
    private var source: String? = CardOffer.macterm

    private struct Source: Identifiable {
        let id: String
        let name: String
        let icon: PaletteIcon?
    }

    private var forScreen: [ExtensionCard] {
        installed.filter { $0.places.contains(.screen) }
    }

    private var sources: [Source] {
        var sources = [Source(id: CardOffer.macterm, name: "Macterm", icon: nil)]
        for card in forScreen {
            let owner = CardOffer.owner(of: card.id)
            if !sources.contains(where: { $0.id == owner }) {
                sources.append(Source(id: owner, name: card.extensionName, icon: card.icon))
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
        // The detail fits a wide preview (`CardSize.wide`) with its padding.
        .frame(minWidth: 820, minHeight: 460)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        let items = items(of: source ?? CardOffer.macterm)
        if items.isEmpty {
            ContentUnavailableView {
                Label("No Cards to Add", systemImage: "square.grid.2x2")
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    ForEach(items, id: \.offer.id) { item in
                        CardGalleryItem(project: project, offer: item.offer, extensionCard: item.card) { size in
                            add(item.offer, size)
                        }
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func items(of source: String) -> [(offer: CardOffer, card: ExtensionCard?)] {
        let all: [(offer: CardOffer, card: ExtensionCard?)] = source == CardOffer.macterm
            ? CardOffer.builtIn.filter { $0.places.contains(.screen) }.map { ($0, nil) }
            : forScreen.filter { CardOffer.owner(of: $0.id) == source }.map { ($0.offer, $0) }
        return all.filter { !onScreen.contains($0.offer.id) }
    }
}

/// One card of the gallery: a preview at the size that the menu picks, the
/// menu and Add. An extension card runs once for its preview, because only
/// the cards on the screen run. Another size runs it again only when the
/// card shows another node there (`ExtensionCard.at`).
struct CardGalleryItem: View {
    let project: Project
    let offer: CardOffer
    let extensionCard: ExtensionCard?
    let add: (CardSize) -> Void

    @Environment(AppState.self)
    private var appState
    @State
    private var size: CardSize?

    var body: some View {
        let size = size ?? offer.size
        let extensionCard = extensionCard?.at(size)
        let rect = ProjectScreenGrid.rect(of: CardLattice.Area(cell: .init(column: 0, row: 0), span: size.span))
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
            ProjectCardView(card: offer.id, extensionCard: extensionCard, size: size, project: project, onLattice: true, isPreview: true)
                .modifier(StillCard(isStill: true, title: CardNames.title(of: offer.id, extensionCard: extensionCard)))
                .frame(width: rect.width, height: rect.height)
        }
        .task(id: extensionCard?.runID) {
            guard let extensionCard else { return }
            await appState.cardRuns.refresh(extensionCard, in: project, store: appState.customPalettes)
        }
    }
}
