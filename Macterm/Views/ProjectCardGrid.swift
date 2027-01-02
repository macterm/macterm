import AppKit
import SwiftUI

/// The cards of a project screen (design 018 §1, §2): Macterm's Title,
/// Folder and Shortcuts and the extension cards, each at its cell of the
/// arrangement (`CardLayout`, `ProjectScreenGrid`). Every card is a
/// native `GroupBox` of its lattice size.
///
/// App chrome: system colors and materials, never the terminal theme.
struct ProjectCardGrid: View {
    let project: Project
    let layout: ProjectScreenGrid.Layout
    /// The extension cards of the screen, by id.
    let extensionCards: [String: ExtensionCard]
    /// The arrangement that the context menu of a card changes
    /// (`Screen.forEdit`).
    let arrangement: CardArrangement
    /// Whether this window edits the cards (`WindowState.cardEdit`).
    let isEditing: Bool

    @Environment(AppState.self)
    private var appState
    @Environment(WindowState.self)
    private var windowState
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @Environment(\.cardSlideDuration)
    private var slideDuration
    /// The card that the user drags in edit mode, and how far. A gesture
    /// state, so a cancelled drag leaves nothing behind.
    @GestureState
    private var drag: CardDrag?
    /// The card that its menu resizes or moves, until the move ends. While
    /// it is set, the cards move with the animation of a drag, and this
    /// card draws over the others.
    @State
    private var menuChange: String?
    /// The place that the screen scrolls to after a change of the menu of
    /// a card (`CardReveal`).
    @State
    private var reveal: CardReveal.Request?

    private struct CardDrag: Equatable {
        let card: String
        let translation: CGSize
    }

    /// The space of the cards' area: a drag measures in it, not in the
    /// card that moves under the pointer.
    private static let space = "ProjectCardGrid"

    var body: some View {
        // The dragged card draws where its drop puts it, and snaps from
        // cell to cell (Ethan, issue 1036): no outline and no card under
        // the pointer. The cards that it pushes aside draw at their new
        // places (issue 1047).
        let moved = dragRects
        let covered = layout.frames.map { moved[$0.card] ?? $0.rect }
        // Only a drag and a change of the menu of a card animate: a change
        // of the width moves no card with an animation.
        let motion: Animation? = (drag != nil || menuChange != nil) && !reduceMotion ? .snappy(duration: slideDuration) : nil
        ZStack(alignment: .topLeading) {
            if isEditing, layout.columns >= 2 {
                // Down to the lowest card of a drag too. The frame keeps its
                // height until the drop, so the cards do not move under the
                // pointer.
                CardLatticeLines(
                    columns: layout.columns,
                    rows: ProjectScreenGrid.rows(forHeight: max(layout.size.height, covered.map(\.maxY).max() ?? 0)),
                    covered: covered,
                    motion: motion
                )
            }
            ForEach(layout.frames, id: \.card) { frame in
                let onTop = drag?.card == frame.card || menuChange == frame.card
                let shown = moved[frame.card] ?? frame.rect
                let title = CardNames.title(of: frame.card, extensionCard: extensionCards[frame.card])
                ProjectCardView(
                    card: frame.card,
                    extensionCard: extensionCards[frame.card],
                    size: frame.size,
                    project: project,
                    onLattice: layout.columns > 1
                )
                .modifier(StillCard(isStill: isEditing, title: title))
                .frame(width: frame.rect.width, height: frame.rect.height)
                // The card's own shape, before the chrome: a content shape
                // after it limits every hit to the card's rect, and only the
                // quarter of the remove button inside the card took a click
                // (UI review 0970).
                .contentShape(.rect)
                .gesture(dragGesture(for: frame), including: canDrag(frame) ? .all : .subviews)
                .contextMenu { menu(for: frame) }
                .modifier(CardEditChrome(
                    isEditing: isEditing,
                    hasNoBox: ProjectCardView.hasNoBox(frame.card),
                    title: title,
                    remove: { remove(frame.card) }
                ))
                // Only the place animates. A new size and the content
                // that it shows apply at once, so the content stays in its
                // box under its title, and a card that changes its content
                // with its size does not fade from one to the other (UI
                // review 1387). This applies only when the place or the
                // size changes, so the card's own animations stay. Never
                // animate the place with the scoped `.animation(_:body:)`:
                // the cards then jump (UI review 1401).
                .transaction(value: shown) { $0.animation = nil }
                .modifier(CardSlide(origin: shown.origin))
                .animation(motion, value: shown)
                .zIndex(onTop ? 1 : 0)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .background(alignment: .topLeading) { CardReveal(request: reveal, motion: !reduceMotion) }
        .coordinateSpace(.named(Self.space))
        .onChange(of: layout) {
            // The new place of the card of a menu change: the screen scrolls
            // to it, as little as it takes. A size with no free place can put
            // it below the visible cards.
            guard let menuChange, let frame = layout.frames.first(where: { $0.card == menuChange }) else { return }
            reveal = CardReveal.Request(rect: frame.rect)
        }
    }

    /// A drag moves a card only in edit mode, and only a card that the
    /// window holds at its full width (`CardArrangement.canPlace`).
    private func canDrag(_ frame: ProjectScreenGrid.Frame) -> Bool {
        isEditing && CardArrangement.canPlace(frame.size, columns: layout.columns)
    }

    /// Where each card draws now, for the rules of an edit.
    private var drawn: [String: CardLattice.Area] {
        Dictionary(layout.frames.compactMap { frame in frame.area.map { (frame.card, $0) } }) { first, _ in first }
    }

    private func dragGesture(for frame: ProjectScreenGrid.Frame) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
            .updating($drag) { value, drag, _ in drag = CardDrag(card: frame.card, translation: value.translation) }
            .onEnded { value in
                let target = ProjectScreenGrid.dropCell(of: frame, translation: value.translation)
                let (columns, drawn) = (layout.columns, drawn)
                appState.editCards(in: windowState) { $0.drop(frame.card, at: target, columns: columns, drawn: drawn) }
            }
    }

    /// Where the cards of a drag draw now (`ProjectScreenGrid.dragRects`):
    /// the dragged card and the cards that it pushes aside.
    private var dragRects: [String: CGRect] {
        guard let drag, let frame = layout.frames.first(where: { $0.card == drag.card }) else { return [:] }
        return ProjectScreenGrid.dragRects(of: frame, translation: drag.translation, in: arrangement, columns: layout.columns, drawn: drawn)
    }

    private func remove(_ card: String) {
        appState.removeCard(card, of: project, in: windowState)
    }

    /// The context menu of a card, the same in and out of edit mode (Ethan,
    /// issue 1364): its sizes, the four moves and Remove Card. Outside edit
    /// mode a change is stored at once (`AppState.changeCards`).
    @ViewBuilder
    private func menu(for frame: ProjectScreenGrid.Frame) -> some View {
        let (columns, drawn) = (layout.columns, drawn)
        // A size wider than the window has no place to check (`canPlace`).
        let sizes = CardNames.sizes(of: frame.card, extensionCard: extensionCards[frame.card])
            .filter { $0 == frame.size || CardArrangement.canPlace($0, columns: columns) }
        if sizes.count > 1 {
            Picker("Size", selection: Binding(
                get: { frame.size },
                set: { size in change(frame.card) { $0.resize(frame.card, to: size, columns: columns, drawn: $1) } }
            )) {
                ForEach(sizes, id: \.self) { size in
                    Text(size.title).tag(size)
                }
            }
            .pickerStyle(.inline)
            Divider()
        }
        ForEach(CardMoveDirection.allCases, id: \.self) { direction in
            Button(direction.title) {
                change(frame.card) { $0.move(frame.card, direction, columns: columns, drawn: $1) }
            }
            .disabled(columns < 2 || arrangement.place(of: frame.card, moved: direction, columns: columns, drawn: drawn) == nil)
        }
        Divider()
        Button("Remove Card") { remove(frame.card) }
    }

    /// A size or a move from the menu of a card (`AppState.changeCards`),
    /// with the places where the cards draw when it runs.
    /// The screen then scrolls to the card (`body`'s `onChange`).
    private func change(_ card: String, _ edit: @escaping (inout CardArrangement, [String: CardLattice.Area]) -> Void) {
        menuChange = card
        appState.changeCards(
            of: project,
            in: windowState,
            columns: layout.columns,
            failure: String(localized: "Cannot edit the cards")
        ) { arrangement, change in
            edit(&arrangement, change.drawn)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + slideDuration + 0.1) {
            if menuChange == card { menuChange = nil }
        }
    }

    /// A local project with a folder. A remote project has no extension
    /// cards (design 017 §4, option A).
    static func hasExtensionCards(_ project: Project) -> Bool {
        project.hasFolder && !project.isRemote
    }

    /// What the screen of `project` draws and runs, read once for each
    /// draw of the screen (`ProjectScreenGrid.cards`).
    struct Screen {
        /// The cards that draw, in stored order.
        let placed: [CardArrangement.Placed]
        /// The extension cards that draw, by id, each as it is at its size
        /// (`ExtensionCard.at`).
        let extensionCards: [String: ExtensionCard]
        /// The extension cards that run while the screen shows, each as it
        /// is at its size, so a size change runs the node that then shows.
        let running: [ExtensionCard]
        /// Every installed extension card, for the card gallery.
        let installed: [ExtensionCard]
        /// The arrangement that an edit starts from (`AppState.beginEditingCards`).
        let editable: CardArrangement

        /// The ids of the cards that draw: the cards that the rules of an
        /// edit count (`CardArrangement`, UI review 0970).
        var shown: Set<String> { Set(placed.map(\.card)) }

        /// The arrangement that an edit and a change of the menu of a card
        /// start from: `editable` with the rows that draw no card closed
        /// (`CardArrangement.closeEmptyRows`), as the screen draws it.
        var forEdit: CardArrangement {
            var arrangement = editable
            arrangement.closeEmptyRows(counting: shown)
            return arrangement
        }

        /// Where each card draws in a window of `columns` lattice columns,
        /// for the rules of an edit.
        func drawn(columns: Int) -> [String: CardLattice.Area] {
            let width = ProjectScreenGrid.length(columns) + 2 * ProjectScreenGrid.padding
            let frames = ProjectScreenGrid.layout(placed, width: width).frames
            return Dictionary(frames.compactMap { frame in frame.area.map { (frame.card, $0) } }) { first, _ in first }
        }
    }

    /// The extension cards that draw: each card of a project that has
    /// extension cards, whatever its card shows. A card that cannot run
    /// shows why, and never hides (Ethan, UI review 0927).
    static func drawing(_ cards: [ExtensionCard], eligible: Bool) -> Set<String> {
        eligible ? Set(cards.map(\.id)) : []
    }

    /// The screen of `project` in `window`: while the window edits the
    /// cards of `project`, its draft is the stored arrangement.
    static func screen(for project: Project, appState: AppState, window: WindowState? = nil) -> Screen {
        let read = ExtensionCard.read(appState.customPalettes)
        let eligible = hasExtensionCards(project)
        let drawing = drawing(read.cards, eligible: eligible)
        let draft = window?.cardEdit.flatMap { $0.projectID == project.id ? $0.arrangement : nil }
        let stored = draft ?? appState.cardLayout.stored
        let offers = read.cards.map(\.offer)
        let editable = CardArrangement.resolve(stored: stored, extensionOffers: offers, settled: read.settled)
        let cards = ProjectScreenGrid.cards(
            stored: stored,
            installed: (read.cards.map(\.offer), read.settled),
            extensionCards: eligible,
            drawing: drawing
        )
        let sizes = Dictionary(cards.placed.map { ($0.card, $0.size) }) { first, _ in first }
        let byID = Dictionary(read.cards.map { ($0.id, $0.at(sizes[$0.id] ?? $0.size)) }) { first, _ in first }
        return Screen(
            placed: cards.placed,
            extensionCards: byID.filter { drawing.contains($0.key) },
            running: cards.running.compactMap { byID[$0] },
            installed: read.cards,
            editable: editable
        )
    }
}

extension View {
    /// Runs `cards` of `project` for as long as this view shows: one loop
    /// for each card (`ExtensionCardSchedule`). The project screen carries
    /// it, not the grid.
    func extensionCardRuns(_ cards: [ExtensionCard], for project: Project) -> some View {
        modifier(ExtensionCardRunsModifier(project: project, cards: cards))
    }
}

private struct ExtensionCardRunsModifier: ViewModifier {
    let project: Project
    let cards: [ExtensionCard]

    @Environment(AppState.self)
    private var appState
    @Environment(WindowState.self)
    private var windowState

    func body(content: Content) -> some View {
        content
            .task(id: TaskID(project: project.id, cards: cards.map(\.runID))) {
                let (appState, windowState, project) = (appState, windowState, project)
                await ExtensionCardSchedule.run(
                    cards,
                    isActive: { CardRunGate.isOpen(appState.windowRegistry.nsWindow(for: windowState)) },
                    refresh: { card, isFirst in
                        await appState.cardRuns.refresh(card, in: project, store: appState.customPalettes, isFirst: isFirst)
                    }
                )
            }
            .onAppear {
                appState.customPalettes.reloadIfChanged()
                appState.cardLayout.reloadIfChanged()
            }
    }

    private struct TaskID: Hashable {
        let project: UUID
        let cards: [String]
    }
}

/// The place of a card in the grid: an offset that SwiftUI interpolates
/// at each frame of a move. A picture of the view (`cacheDisplay`) then
/// shows a card part of the way, so a test sees whether the cards slide.
/// It does not show the frames of an `.offset`.
struct CardSlide: GeometryEffect {
    var origin: CGPoint

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(origin.x, origin.y) }
        set { origin = CGPoint(x: newValue.first, y: newValue.second) }
    }

    func effectValue(size _: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: origin.x, y: origin.y))
    }
}

/// The gridlines of edit mode (Ethan, issue 1047): an outline of each
/// free lattice cell of the window (`ProjectScreenGrid.gridCells`), so the user sees the column limit and
/// where a card can go. A cell under a card has no outline: a card's box
/// is not opaque, and lines through it read as clutter. A quiet line in the
/// separator color. It takes no mouse input, and VoiceOver does not read
/// it.
private struct CardLatticeLines: View {
    let columns: Int
    let rows: Int
    /// Where the cards draw now, the cards of a drag included.
    let covered: [CGRect]
    /// The animation of the cards: an outline fades in as a card leaves its
    /// cell, at the same time. It goes at once when a card comes, so it
    /// does not show through the box of a card that comes (UI review 1401).
    let motion: Animation?

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(ProjectScreenGrid.gridCells(columns: columns, rows: rows).enumerated()), id: \.offset) { _, area in
                let cell = ProjectScreenGrid.rect(of: area)
                let isFree = !covered.contains { $0.intersects(cell.insetBy(dx: 1, dy: 1)) }
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                    .frame(width: cell.width, height: cell.height)
                    .offset(x: cell.minX, y: cell.minY)
                    .opacity(isFree ? 1 : 0)
                    .animation(isFree ? motion : nil, value: isFree)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A card that runs nothing and looks as it does on the project screen: a
/// preview of the card gallery, and a card in Edit Cards (issue 1150). It
/// takes no mouse input, its buttons are only their labels
/// (`CardButtonStyle`), so the keyboard has nothing to focus, and VoiceOver
/// reads one element with the card's name. Never `disabled`: SwiftUI draws
/// the label of a disabled button faint.
struct StillCard: ViewModifier {
    let isStill: Bool
    let title: String

    func body(content: Content) -> some View {
        content
            .environment(\.isStillCard, isStill)
            .allowsHitTesting(!isStill)
            .accessibilityHidden(isStill)
            .background {
                // The one element, beside the hidden card and not around
                // it, so the card keeps its view when an edit starts. Only
                // its buttons change to their labels.
                if isStill {
                    Color.clear
                        .accessibilityElement()
                        .accessibilityLabel(Text(verbatim: title))
                        .accessibilityAddTraits(.isStaticText)
                }
            }
    }
}

extension EnvironmentValues {
    /// Whether the card around a view runs nothing (`StillCard`).
    @Entry var isStillCard = false
    /// The time that a card takes to slide to a new place. A test makes it
    /// longer, so that a busy runner still sees the card part of the way.
    @Entry var cardSlideDuration: Double = 0.2
}

/// The style of every button in a card: the native plain button, or only its
/// label in a card that runs nothing (`StillCard`).
struct CardButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        CardButton(configuration: configuration)
    }

    private struct CardButton: View {
        let configuration: Configuration

        @Environment(\.isStillCard)
        private var isStill

        var body: some View {
            if isStill {
                configuration.label
            } else {
                Button(configuration).buttonStyle(.plain)
            }
        }
    }
}

/// One card in the card's frame. An extension card and the Ports card are a
/// native `GroupBox` (`CardBox`). The project card and Shortcuts have no
/// box, no fill and no border: only their content shows (Ethan, UI review
/// 0935). Their text has the inset of the text of a card with a box
/// (`ExtensionCardMetrics.textInset`, issue 1580): the text of Shortcuts
/// starts where the text of the cards under it starts, and the project
/// card is centered in that inset (issue 1604). It was at the edge of the
/// card before (UI review 1189). The CPU, Memory, Network and Disk cards have the box of an
/// extension card (`SystemCardBox`, design 021). `onLattice` is false while
/// the cards are stacked at the full width, so a small card then shows
/// what a medium one does.
struct ProjectCardView: View {
    /// The cards that draw no box: the project card and Shortcuts. Edit
    /// mode tints their bounds (`CardEditChrome`).
    static func hasNoBox(_ card: String) -> Bool {
        card == CardOffer.project.id || card == CardOffer.shortcuts.id
    }

    /// The project card is in the middle of its card (Ethan, issue 1604:
    /// "let's try centering the title and path"). The other cards start at
    /// the leading edge.
    static func alignment(_ card: String) -> Alignment {
        card == CardOffer.project.id ? .center : .leading
    }

    let card: String
    let extensionCard: ExtensionCard?
    let size: CardSize
    let project: Project
    let onLattice: Bool
    /// A preview of the gallery. The Disk card then shows this Mac.
    var isPreview = false

    @Environment(ProjectStore.self)
    private var projectStore

    var body: some View {
        if let extensionCard {
            // Stacked at the full width, a small card shows what a medium
            // one does: its rows in full, or two stats.
            ExtensionCardView(
                card: extensionCard,
                project: project,
                rowStyle: onLattice && size == .small ? .titleOnly : .full,
                statsSize: onLattice || size != .small ? size : .medium
            )
        } else {
            content
                .padding(.horizontal, Self.hasNoBox(card) ? ExtensionCardMetrics.textInset : 0)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: Self.alignment(card))
        }
    }

    @ViewBuilder
    private var content: some View {
        switch card {
        case CardOffer.project.id:
            // A project with no folder (Scratch Tabs) has no path to show,
            // as the window's subtitle has none.
            ProjectNameCard(names: SidebarTree.names(of: project, in: projectStore), path: project.hasFolder ? project.path : nil)
        case CardOffer.shortcuts.id:
            ShortcutsCard()
        case CardOffer.cpu.id:
            CPUCard(project: project, size: size, onLattice: onLattice, isPreview: isPreview)
        case CardOffer.memory.id:
            MemoryCard(project: project, size: size, onLattice: onLattice, isPreview: isPreview)
        case CardOffer.network.id:
            NetworkCard(project: project, size: size, onLattice: onLattice, isPreview: isPreview)
        case CardOffer.disk.id:
            DiskCard(project: project, size: size, onLattice: onLattice, isPreview: isPreview)
        case CardOffer.ports.id:
            PortsCard(project: project, size: size, onLattice: onLattice)
        default:
            EmptyView()
        }
    }
}

/// The project card (design 018 §2; Ethan, UI review 0919): the project's
/// path of names, and its folder under it in one line, cut in the middle. A
/// remote project's folder is `host:path`. It is a whole cell high, with a
/// large title (Ethan, issue 1580: "let's increase the title's font"). Both
/// lines are centered in the card (Ethan, issue 1604).
struct ProjectNameCard: View {
    let names: [String]
    let path: String?

    var body: some View {
        VStack(alignment: .center, spacing: 4) {
            ProjectPathText.text(names)
                .font(Self.nameFont)
                .foregroundStyle(.primary)
                .lineLimit(1)
            if let path {
                Text(verbatim: path)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .appKitHelp(verbatim: path)
            }
        }
    }

    /// The size of the large number of a system card
    /// (`SystemCardNumber.size`), so the title and the numbers under it
    /// are one scale (Ethan, UI review 1595).
    static let nameSize = SystemCardNumber.size

    static let nameFont = Font.system(size: nameSize, weight: .semibold)
}

/// The six shortcut hints: two in each line where they fit, else one in
/// each line. The card is a whole cell high (issue 1580), and the lines
/// share its height in equal bands (Ethan, issue 1604: "add 2 more
/// shortcuts so it fills the card"), so the spacing follows the cell and
/// not a fixed number.
struct ShortcutsCard: View {
    var body: some View {
        ViewThatFits(in: .horizontal) {
            ShortcutHints(perLine: 2)
            ShortcutHints(perLine: 1)
        }
    }
}

/// The six shortcut hints, `perLine` in each line. Each line takes an
/// equal band of the height that the card gives, with its hints in the
/// middle of the band. The hints of a line have equal columns
/// (`ShortcutColumns`), so a line of two needs two times its widest hint,
/// and `ViewThatFits` picks one in each line before a label is cut.
struct ShortcutHints: View {
    /// 1 or 2: the hints are 6, so 3 or 6 lines.
    let perLine: Int

    /// The hints, in reading order. Quick terminal and Switch tabs came
    /// with issue 1604: both act from the project screen.
    static var shortcuts: [(HotkeyAction, String)] {
        [
            (.newTab, String(localized: "New tab")),
            (.openProject, String(localized: "New project")),
            (.toggleCommandPalette, String(localized: "Command palette")),
            (.toggleSidebar, String(localized: "Toggle sidebar")),
            (.toggleQuickTerminal, String(localized: "Quick terminal")),
            (.recentTab, String(localized: "Switch tabs")),
        ]
    }

    private func shortcutLabel(for action: HotkeyAction) -> String {
        HotkeyRegistry.displayString(for: HotkeyRegistry.selectedShortcutString(for: action))
    }

    var body: some View {
        let hints = Self.shortcuts
        VStack(spacing: 0) {
            ForEach(Array(stride(from: 0, to: hints.count, by: perLine)), id: \.self) { first in
                ShortcutColumns(spacing: 32) {
                    hint(hints[first])
                    if perLine > 1 {
                        hint(hints[first + 1])
                    }
                }
                .padding(.vertical, 1)
                .frame(maxHeight: .infinity)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func hint(_ hint: (HotkeyAction, String)) -> some View {
        HStack(spacing: 10) {
            Text(hint.1)
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Text(shortcutLabel(for: hint.0))
                .font(.system(size: 15, design: .monospaced))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
    }
}

/// Equal columns for the hints of a line: each column is as wide as the
/// widest hint of the line wants. So the ideal width of a line of two is two
/// times its widest hint, and a narrower card gets one hint in each line
/// from `ShortcutsCard`, with no cut label (issue 1604).
struct ShortcutColumns: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let ideals = subviews.map { $0.sizeThatFits(.unspecified) }
        let gaps = spacing * CGFloat(max(subviews.count - 1, 0))
        let width = proposal.width ?? (ideals.map(\.width).max() ?? 0) * CGFloat(subviews.count) + gaps
        return CGSize(width: width, height: ideals.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        guard !subviews.isEmpty else { return }
        let gaps = spacing * CGFloat(subviews.count - 1)
        let column = (bounds.width - gaps) / CGFloat(subviews.count)
        for (index, subview) in subviews.enumerated() {
            let x = bounds.minX + CGFloat(index) * (column + spacing)
            subview.place(
                at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
                proposal: ProposedViewSize(width: column, height: bounds.height)
            )
        }
    }
}

/// An extension card: a title line inside the box (the extension's icon
/// and the card's name), then as many rows or stats as its size holds
/// (design 017 §1, §3; design 018 §1; Ethan, UI review 0935). The title
/// opens the root screen of the card's palette (Ethan, inbox 0929). A row
/// and a stat do what the same palette row does (`ExtensionCard.click`).
private struct ExtensionCardView: View {
    let card: ExtensionCard
    let project: Project
    let rowStyle: ExtensionCardRow.Style
    /// The size whose stats show (`ExtensionCardStats.count`).
    let statsSize: CardSize

    @Environment(AppState.self)
    private var appState
    @Environment(ProjectStore.self)
    private var projectStore

    var body: some View {
        let display = card.shown(appState.cardRuns.card(card, in: project).display)
        CardBox(accessibilityLabel: card.name) {
            ExtensionCardTitle(name: card.name, icon: card.icon, problem: oldRowsProblem(display), open: openPalette)
        } content: {
            content(display)
        }
    }

    /// The error that the title's warning glyph shows: only a failed run
    /// that kept old rows (Ethan, UI review 0940). With no old rows, the
    /// error is in the body (`ExtensionCardProblem`), and the title has
    /// no glyph.
    private func oldRowsProblem(_ display: ExtensionCardState.Display) -> String? {
        if case let .rows(_, _, problem) = display { return problem }
        return nil
    }

    @ViewBuilder
    private func content(_ display: ExtensionCardState.Display) -> some View {
        switch display {
        case let .rows(rows, _, _):
            switch card.template {
            case .list:
                ExtensionCardRows(items: items(rows), style: rowStyle, run: run)
            case .stats:
                ExtensionCardStats(rows: rows, cardName: card.name, size: statsSize) { index in
                    // The store can lose the palette after the draw: then
                    // there is no row to pick.
                    let items = items(rows)
                    if items.indices.contains(index) { run(items[index]) }
                }
                // Another node (`at:`) has other numbers: a new size never
                // rolls from those of the node before it.
                .id(card.runID)
            }
        case let .problem(problem):
            // In the center of the body, as the palette's notice (Ethan,
            // UI review 0967).
            ExtensionCardProblem(text: problem)
        case .empty:
            Text(verbatim: ExtensionCardState.emptyText)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .padding(ExtensionCardRow.insets)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loading:
            // The spinner is in the body, under the title (Ethan, UI review
            // 0894). The card has a fixed size, so the body does too.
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
        guard let node = appState.customPalettes.palette(id: card.paletteID)?.nodes[card.node],
              let listing = node.listing
        else { return [] }
        let scope = CustomPaletteScope(target: card.nodeTarget)
        return rows.enumerated().map { index, row in
            scope.listedItem(row, at: index, listing: listing, nodeIcon: node.fixedIcon, context: context)
        }
    }

    private func openPalette() {
        guard let target = card.titleTarget(in: appState.customPalettes) else { return }
        appState.openCommandPalette(scope: .custom(target))
    }

    /// A click on a row, in the palette's order: ⌥-click runs its `alt:`,
    /// a row that enters a node opens the palette there with the row's
    /// exports and the path of its parents (`ExtensionCard.rowPath`),
    /// else its action. ⌥ comes from the click's own event.
    private func run(_ item: PaletteItem) {
        let option = NSApp.currentEvent?.modifierFlags.contains(.option) == true
        switch card.click(on: item, option: option, in: appState.customPalettes) {
        case let .alt(alt): alt.action()
        case let .open(path): appState.openCommandPalette(path: path)
        case .action: item.action()
        }
    }
}

/// The error of a card with no rows to keep, in the center of the body,
/// as the palette's notice (Ethan, UI review 0967). It wraps, so a small
/// card shows "Not a GitHub repository" whole (UI review 1073). An error that
/// does not fit in the body's font draws in the first smaller font that
/// shows all of it (UI review 1380). Only an error that is too long for
/// the smallest one is cut, and the help text has all of it.
struct ExtensionCardProblem: View {
    let text: String

    static let fonts: [Font] = [.body, .callout, .caption]

    var body: some View {
        ViewThatFits(in: .vertical) {
            ForEach(Self.fonts.indices, id: \.self) { index in
                line(Self.fonts[index])
                    .fixedSize(horizontal: false, vertical: true)
            }
            line(Self.fonts[Self.fonts.count - 1])
        }
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .appKitHelp(verbatim: text)
        .padding(ExtensionCardRow.insets)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    func line(_ font: Font) -> some View {
        Text(verbatim: text).font(font)
    }
}

/// The box of a card in the style of an extension card (Ethan, UI review
/// 0935): a native `GroupBox`, its title line, then the content under it,
/// with the insets of `ExtensionCardMetrics`. An extension card and the
/// Ports card use it (Ethan, UI review 1204: one style for both). The content's lines are rows with `ExtensionCardRow.insets`, so
/// the last row has its own half gap under it.
struct CardBox<Title: View, Content: View>: View {
    let accessibilityLabel: String
    @ViewBuilder let title: Title
    @ViewBuilder let content: Content

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: ExtensionCardMetrics.titleGap) {
                title
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(ExtensionCardMetrics.padding)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: accessibilityLabel))
    }
}

/// The title line of a card of Macterm in a `CardBox`: a symbol and the
/// card's name, muted and not bold, as the title of an extension card
/// (`ExtensionCardTitle`), with no action.
struct CardBoxTitle: View {
    let name: String
    let symbol: String
    /// The host whose values the card shows, at the trailing edge. A long
    /// name is cut in its middle, and the help text has it whole.
    var host: String?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .cardTitleIcon()
            Text(verbatim: name)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 0)
            if let host {
                Text(verbatim: host)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .appKitHelp(verbatim: host)
            }
        }
        .foregroundStyle(.secondary)
    }
}

/// The insets of an extension card inside its `GroupBox`: even (Ethan, UI
/// review 0940) and loose (UI review 0947). With the box's own 5 pt, the
/// content is 15 pt from each of the four edges, and the title and each
/// row are 9 pt apart: a row has half the gap above and below it
/// (`ExtensionCardRow.insets`), so the bottom padding is less by that half.
/// A gap of 10 pt left a large card 1 pt short of its ninth row of one
/// line, with that row's space blank under the eighth (UI review 1110).
enum ExtensionCardMetrics {
    static let inset: CGFloat = 10
    /// How far the text of a card with a box is from the card's edge: the
    /// box's own 5 pt and `inset`. The project card and Shortcuts have no
    /// box, and their text has this inset too (issue 1580): the text of
    /// Shortcuts starts where the text of the cards under it starts.
    static let textInset: CGFloat = 5 + inset
    static let gap: CGFloat = 9
    /// Half the gap: above and below a row, and under the title.
    static let titleGap: CGFloat = gap / 2
    static let padding = EdgeInsets(top: inset, leading: inset, bottom: inset - titleGap, trailing: inset)
    /// The width of the icon in the title line of every card with a box:
    /// that of the widest title symbol of Macterm's own cards
    /// (`internaldrive`, Disk). The symbols are 9 to 19 pt wide, so without
    /// it the names of cards side by side start at different places (UI
    /// review 1319).
    static let titleIconWidth: CGFloat = 19
    /// The space between the title and the subtitle of a row.
    static let subtitleGap: CGFloat = 2
}

extension View {
    /// The icon of a card's title line, in the center of a place of one
    /// width (`ExtensionCardMetrics.titleIconWidth`). A wider symbol of an
    /// extension goes past it on both sides, and the name keeps its place.
    func cardTitleIcon() -> some View {
        frame(width: ExtensionCardMetrics.titleIconWidth)
    }
}

/// The title line of an extension card, inside its box: the extension's
/// icon and the card's name, muted and not bold (Ethan, UI review 0940),
/// as a button that opens the root screen of the card's palette (Ethan,
/// inbox 0929). After a failed run that kept old rows, it has the warning
/// glyph, with the error as its help text. The glyph is at the trailing
/// edge. Where the line does not fit, the glyph takes the place of the
/// icon, so a small card keeps its name (UI review 1073).
struct ExtensionCardTitle: View {
    let name: String
    let icon: PaletteIcon
    let problem: String?
    let open: () -> Void

    /// The smallest scale of the name before it is cut.
    static let nameScale: CGFloat = 0.9

    var body: some View {
        ViewThatFits(in: .horizontal) {
            line(glyphFirst: false)
            if problem != nil { line(glyphFirst: true) }
        }
    }

    /// The line with the icon, the name, and the glyph at the trailing
    /// edge; or with the glyph in the place of the icon (`glyphFirst`).
    func line(glyphFirst: Bool) -> some View {
        HStack(spacing: 6) {
            if glyphFirst { warning.cardTitleIcon() }
            Button(action: open) {
                HStack(spacing: 6) {
                    if !glyphFirst { PaletteIconImage(icon: icon).cardTitleIcon() }
                    // "Pull Requests" is 3 pt wider than the place that a
                    // small card has for its name: a slightly smaller name,
                    // not a cut one.
                    Text(verbatim: name)
                        .lineLimit(1)
                        .minimumScaleFactor(Self.nameScale)
                }
                .foregroundStyle(.secondary)
                .contentShape(.rect)
            }
            .buttonStyle(CardButtonStyle())
            .accessibilityHint(Text("Opens the palette"))
            // Not a `Spacer`: it adds the spacing of the stack after the
            // name, and a small card has no room for that.
            .frame(maxWidth: .infinity, alignment: .leading)
            if !glyphFirst { warning }
        }
    }

    /// The glyph that a palette row with a problem has: the last run
    /// failed, and the old rows are under it.
    @ViewBuilder
    private var warning: some View {
        if let problem {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color(nsColor: .systemRed))
                .appKitHelp(verbatim: problem)
                .accessibilityLabel(problem)
        }
    }
}

/// The stats of a card with `template: stats` (issue 0856): each row as a
/// stat, its `detail:` as a large number and its `title:` under it, with
/// the row's dot. A small card shows 1 stat, a medium or large card 2
/// (`count`). A row with no `detail:` is not drawn: a stat with no number
/// would be a guess. A click on a stat does what a click on its row does
/// in a list card (`pick`, with the row's index, UI review 1073).
struct ExtensionCardStats: View {
    let rows: [CustomPaletteRow]
    /// The card's name: a stat's label that is the same text does not draw
    /// (`label(of:cardName:)`).
    let cardName: String
    let size: CardSize
    let pick: (Int) -> Void

    /// The stats that a size shows, side by side: small 1, medium 2. A
    /// large card shows the 2 of a medium one: no extension gives more
    /// than two counts in one card. `ProjectCardGridTests` measures that
    /// they fit.
    static func count(for size: CardSize) -> Int {
        size == .small ? 1 : 2
    }

    /// The indices of the rows that show: the first rows with a number.
    static func shownIndices(_ rows: [CustomPaletteRow], size: CardSize) -> [Int] {
        Array(rows.indices.filter { rows[$0].detail != nil }.prefix(count(for: size)))
    }

    /// The stats that show, each with an identity that stays with it when it
    /// moves in the list, so that its number never rolls to that of another
    /// stat: its title, and its place among the stats of the same title.
    static func shown(_ rows: [CustomPaletteRow], size: CardSize) -> [Shown] {
        var seen: [String: Int] = [:]
        return shownIndices(rows, size: size).map { index in
            let title = rows[index].title
            defer { seen[title, default: 0] += 1 }
            return Shown(id: .init(title: title, occurrence: seen[title, default: 0]), index: index)
        }
    }

    struct Shown: Identifiable {
        struct ID: Hashable {
            let title: String
            let occurrence: Int
        }

        let id: ID
        /// The index of the row in the listing.
        let index: Int
    }

    /// The label under a stat's number: the row's `title:`. It is nil when
    /// it is the card's name, because the title line shows the name (UI
    /// review 1073).
    static func label(of row: CustomPaletteRow, cardName: String) -> String? {
        row.title == cardName ? nil : row.title
    }

    var body: some View {
        HStack(alignment: .top, spacing: ExtensionCardMetrics.gap) {
            ForEach(Self.shown(rows, size: size)) { stat in
                let index = stat.index
                Button {
                    pick(index)
                } label: {
                    ExtensionCardStat(row: rows[index], label: Self.label(of: rows[index], cardName: cardName))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .contentShape(.rect)
                }
                .buttonStyle(CardButtonStyle())
                .accessibilityLabel(Text(verbatim: "\(rows[index].detail ?? "") \(rows[index].title)"))
            }
        }
        .padding(.top, ExtensionCardMetrics.titleGap)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// One stat: the number in large type, and the label under it in the
/// secondary color, with the row's dot after it. With no label, the dot
/// is after the number. A number that does not fit shrinks to half its
/// size, then is cut with an ellipsis, so a cut number never reads as a
/// whole one.
struct ExtensionCardStat: View {
    let row: CustomPaletteRow
    let label: String?

    var body: some View {
        let number = row.detail ?? ""
        VStack(alignment: .leading, spacing: ExtensionCardMetrics.subtitleGap) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                RollingNumberText(number, value: StatNumber.value(in: number))
                    .font(.largeTitle.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                if label == nil { dot }
            }
            if let label {
                HStack(spacing: 4) {
                    Text(verbatim: label)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    dot
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var dot: some View {
        if let state = row.state {
            PaletteRowStateDot(state: state)
        }
    }
}

/// The rows of a list card: as many as the card's height holds
/// (`RowsThatFit`). There is no "N More" row (Ethan, 2026-12-12): the rest
/// of the list is in the palette.
struct ExtensionCardRows: View {
    let items: [PaletteItem]
    let style: ExtensionCardRow.Style
    let run: (PaletteItem) -> Void

    var body: some View {
        // By place: two rows of an extension can have one id.
        RowsThatFit(Array(items.enumerated()), id: \.offset) { _, item in
            ExtensionCardRow(item: item, style: style, run: run)
        }
    }
}

/// The first rows of a list that fit in the height, one under the other. It
/// makes each row one time. Never give `ViewThatFits` a list of each length:
/// for 16 rows it made up to 136, and that was most of the time that a project
/// screen took to open (issue 1613).
///
/// A row that does not fit is not in the view, so no click, key or VoiceOver
/// reaches it: its own `ViewThatFits` gets no height and takes the empty view.
/// The empty view is hidden from VoiceOver. Without that, a row that showed
/// before stays an element.
///
/// The height of a row must not depend on its width, so a row does not wrap:
/// the layout measures each row at its own width.
struct RowsThatFit<Item, ID: Hashable, Row: View>: View {
    private let items: [Item]
    private let id: KeyPath<Item, ID>
    private let row: (Item) -> Row

    init(_ items: [Item], id: KeyPath<Item, ID>, @ViewBuilder row: @escaping (Item) -> Row) {
        self.items = items
        self.id = id
        self.row = row
    }

    var body: some View {
        RowsThatFitLayout {
            ForEach(items, id: id) { item in
                ViewThatFits(in: .vertical) {
                    row(item)
                    Color.clear.frame(height: 0).accessibilityHidden(true)
                }
            }
        }
    }
}

/// The layout of `RowsThatFit`.
struct RowsThatFitLayout: Layout {
    /// How many of the first rows fit in `height`. The rows after the first
    /// one that does not fit never show, also when one of them is lower.
    static func shown(_ heights: [CGFloat], in height: CGFloat) -> Int {
        var bottom: CGFloat = 0
        return heights.prefix { row in
            bottom += row
            return bottom <= height
        }.count
    }

    func makeCache(subviews: Subviews) -> [CGFloat] {
        subviews.map { $0.sizeThatFits(.unspecified).height }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache heights: inout [CGFloat]) -> CGSize {
        let shown = Self.shown(heights, in: proposal.height ?? .infinity)
        return CGSize(
            width: proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0,
            height: heights.prefix(shown).reduce(0, +)
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache heights: inout [CGFloat]) {
        let shown = Self.shown(heights, in: proposal.height ?? .infinity)
        var y = bounds.minY
        for (index, subview) in subviews.enumerated() {
            subview.place(
                at: CGPoint(x: bounds.minX, y: y),
                proposal: ProposedViewSize(width: bounds.width, height: index < shown ? nil : 0)
            )
            if index < shown { y += heights[index] }
        }
    }
}

/// A row of a list card: the palette row's title, subtitle, detail and
/// state dot, in system colors, as a native button. A small card shows
/// the title only. No icon: the card's title has the extension's icon,
/// and on each row it repeated (Ethan, UI review 0877).
struct ExtensionCardRow: View {
    enum Style {
        /// The title, subtitle, detail and state.
        case full
        /// The title only: the rows of a small card.
        case titleOnly
    }

    /// The insets of every row of a card: the rows and the error line.
    /// The card's padding has the leading and trailing inset
    /// (`ExtensionCardMetrics`); the rows touch, so the gap between two
    /// rows is twice `vertical`, the gap under the title.
    static let insets = EdgeInsets(top: vertical, leading: 0, bottom: vertical, trailing: 0)
    static let vertical: CGFloat = ExtensionCardMetrics.titleGap

    let item: PaletteItem
    let style: Style
    let run: (PaletteItem) -> Void

    /// Where a title that is too long is cut. A title of ASCII characters
    /// with no space is a name, such as a branch or a container: it keeps its
    /// end, which tells two names apart (`feature/…design`, UI review 1403).
    /// A title of words keeps its start, also in a language that writes words
    /// with no space.
    static func truncation(of title: String) -> Text.TruncationMode {
        title.allSatisfy { $0.isASCII && !$0.isWhitespace } ? .middle : .tail
    }

    var body: some View {
        Button { run(item) } label: {
            // A small card has nothing after the title, so the title has the
            // whole width: `feature/checkout` fits (UI review 1204).
            HStack(spacing: style == .full ? 8 : 0) {
                VStack(alignment: .leading, spacing: ExtensionCardMetrics.subtitleGap) {
                    Text(verbatim: item.title)
                        .lineLimit(1)
                        .truncationMode(Self.truncation(of: item.title))
                    if style == .full, let subtitle = item.subtitle {
                        Text(verbatim: subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: style == .full ? 4 : 0)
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
        .buttonStyle(CardButtonStyle())
    }
}

/// Scrolls the project screen to a card with AppKit's own scroll
/// (`NSView.scrollToVisible`), as little as it takes. It is a view behind
/// the cards, with its origin at the top left of their area, and it takes
/// no mouse input. A card draws
/// at an offset, which the layout of SwiftUI does not see, so the place
/// comes from the grid's layout.
struct CardReveal: NSViewRepresentable {
    struct Request: Equatable {
        /// The card's rect, from the top left of the cards' area.
        let rect: CGRect
        /// A new request for the same rect scrolls again.
        let id = UUID()
    }

    let request: Request?
    /// Whether the scroll animates (no Reduce Motion).
    let motion: Bool

    final class AnchorView: NSView {
        var shown: UUID?
        override var isFlipped: Bool { true }
        override func hitTest(_: NSPoint) -> NSView? {
            nil
        }
    }

    func makeNSView(context _: Context) -> AnchorView {
        AnchorView()
    }

    func updateNSView(_ view: AnchorView, context _: Context) {
        guard let request, view.shown != request.id else { return }
        view.shown = request.id
        // The rect with the grid's padding, so the card does not touch the
        // edge of the window.
        let rect = request.rect.insetBy(dx: 0, dy: -ProjectScreenGrid.padding)
        Self.scroll(view, request: request.id, to: rect, motion: motion, tries: Self.tries)
    }

    /// The turns that a scroll waits for the document view to hold the card.
    private static let tries = 30

    /// Scrolls when the document view holds the card's rect. The new layout
    /// can come a few frames after the change, and a scroll before it stops
    /// short (UI review 1401, with Reduce Motion).
    private static func scroll(_ view: AnchorView, request id: UUID, to rect: CGRect, motion: Bool, tries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(16)) {
            // A newer request owns the scroll.
            guard view.shown == id, let document = view.enclosingScrollView?.documentView else { return }
            let held = document.bounds.contains(view.convert(rect, to: document))
            guard held || tries == 0 else {
                scroll(view, request: id, to: rect, motion: motion, tries: tries - 1)
                return
            }
            NSAnimationContext.runAnimationGroup { context in
                context.allowsImplicitAnimation = motion
                view.scrollToVisible(rect)
            }
        }
    }
}
