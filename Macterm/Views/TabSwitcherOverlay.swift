import AppKit
import SwiftUI

// MARK: - Overlay

/// Transient tab switcher shown while the Recent Tab shortcut is held (#344).
///
/// Deliberately not the command palette: the palette is a search surface with
/// a text field and a focus handoff, while this is a heads-up display for a
/// gesture that starts and ends inside one key-hold. It shares the palette's
/// chrome (`glassPanel`) so the two read as the same family of floating
/// surfaces, but not its scrim — the gesture is over in under a second, and
/// dimming the window the user is switching *within* hides the very thing
/// they are choosing between.
///
/// The panel takes the pointer: hovering a card moves the selection, clicking
/// one commits to it. Only the panel does — nothing else in the overlay draws
/// a background, so presses outside it fall through to the terminal
/// underneath. Note that a click here is necessarily a *modifier*-click, since
/// releasing the modifier is what ends the gesture.
///
/// With the strip up, cycling moves the selection only — the tab behind it and
/// the pane holding focus stay put until the modifier is released (see
/// `AppState.cycleRecentTab`). So the strip is the whole interface for the
/// gesture: it has to show where the next press lands, not just confirm where
/// the last one did.
/// One tab in the strip: where it sits in the cycle, its 1-based number in
/// the project (what the numbered tab icons show), and the tab itself.
struct TabSwitcherEntry {
    let index: Int
    let number: Int
    let tab: TerminalTab
}

struct TabSwitcherOverlay: View {
    @Environment(AppState.self)
    private var appState

    var body: some View {
        if let projectID = appState.activeProjectID, appState.tabCycleTabIDs.count > 1 {
            TabSwitcherStrip(
                entries: tabs(in: appState.model.tabs(of: projectID)),
                selection: appState.tabCycleSelection,
                paneAspect: appState.paneContainerAspect,
                onHover: { appState.focusTabCycle(at: $0) },
                onClick: { index in
                    guard let projectID = appState.activeProjectID else { return }
                    appState.commitTabCycle(projectID: projectID, at: index)
                }
            )
            // Centered: the strip is the whole interface for the gesture
            // (the window behind it does not change until release), so it
            // belongs where the eye already is rather than tucked at an
            // edge — and centering is also what makes it a plausible
            // pointer target.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
        }
    }

    /// The cycle order resolved to live tabs, dropping any that closed
    /// mid-gesture so the strip can't render a hole. Each entry carries the
    /// tab's own 1-based position in the project too, because the numbered
    /// icon variants show that number — not the tab's place in the cycle.
    private func tabs(in projectTabs: [TerminalTab]) -> [TabSwitcherEntry] {
        appState.tabCycleTabIDs.enumerated().compactMap { index, id in
            guard let position = projectTabs.firstIndex(where: { $0.id == id }) else { return nil }
            return TabSwitcherEntry(index: index, number: position + 1, tab: projectTabs[position])
        }
    }
}

// MARK: - Strip

/// The cards themselves, wrapped into centered rows (`CenteredRows`) at the
/// width the window leaves inside `windowMargin`, so a wide window shows more
/// of the order per row and a narrow one still shows a readable card.
///
/// The panel hugs its rows while they fit the window's height and becomes a
/// vertical scroll view when they don't (`ViewThatFits`). An earlier cut
/// rejected a scroll view because the gesture is keyboard-only and over in
/// under a second, so there is nothing to scroll *with* — that still holds for
/// the keyboard: a step keeps the selected card centered on its own, so nobody
/// has to scroll to follow it. The scroll view exists for the Unlimited
/// candidate count, where the rows can outgrow any window: the pointer is
/// available for the whole hold (a click here is a modifier-click already), so
/// a wheel over the panel reaches the rows the selection is not on. A hover
/// never scrolls — the hovered card is under the pointer, so it is already
/// visible, and centering it would slide the rows away under the cursor (see
/// `HoverSelectionTracker`).
private struct TabSwitcherStrip: View {
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    let entries: [TabSwitcherEntry]
    let selection: Int
    /// Width over height of the region the panes actually fill, so cards are
    /// shaped like the thing they picture. nil before anything was measured.
    let paneAspect: CGFloat?
    /// Pointer handlers, both taking a card's index in the cycle order.
    let onHover: (Int) -> Void
    let onClick: (Int) -> Void

    private static let spacing: CGFloat = 10
    /// Inset from the panel's edge to the cards. The preview inside a card
    /// carries `TabSwitcherCard.selectionHalo` on top of this, so the gap the
    /// eye actually reads — panel edge to picture — is the sum, equally on
    /// every side. Anything that pads one axis and not the other shows up
    /// immediately here: the card used to carry a stray `.padding(.vertical, 2)`
    /// (left over from a uniform padding that was removed around it), which
    /// made the top gap 20 against 18 at the sides.
    private static let insets: CGFloat = 14
    /// Clear space between the panel and the window edges — applied as padding
    /// on both axes, so it bounds the rows' width and the panel's height as a
    /// layout fact rather than a number the wrapping has to agree with.
    private static let windowMargin: CGFloat = 48

    @State
    private var hoverTracker = HoverSelectionTracker()
    /// The width the rows laid out at inside the scroll view, so the panel can
    /// hug them there too. nil until the scroll view has laid out once.
    @State
    private var scrolledRowsWidth: CGFloat?

    var body: some View {
        // One card tree, built once: `ViewThatFits` keeps every candidate it
        // measures in the graph, so two copies of the rows would mean every
        // card body — and every pane preview — evaluating twice per tick.
        let rows = cards.padding(Self.insets)

        ScrollViewReader { proxy in
            ViewThatFits(in: .vertical) {
                rows

                ScrollView(.vertical) {
                    rows.onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
                        scrolledRowsWidth = $0
                    }
                }
                .scrollIndicators(.visible)
                // A vertical scroll view is greedy in width, so left alone it
                // would stretch the panel to the window margins with the rows
                // centered inside — a different panel shape from the hugging
                // one above, and a hit-testable band beside the rows that
                // stops clicks reaching the terminal. Sized to the rows
                // instead, from the width they lay out at: only the content
                // knows it, and the same rows come out at that width again.
                .frame(maxWidth: scrolledRowsWidth)
            }
            // Once, outside the branch: `ViewThatFits` reports the chosen
            // child's size, so the glass still hugs whichever is showing.
            .glassPanel()
            // `initial: true`: the strip is born with the selection already
            // advanced (the first press both starts the cycle and moves), so
            // the scroll view has to find it, not just follow it. In the
            // hugging branch there is nothing to scroll and this is a no-op.
            .onChange(of: selection, initial: true) { _, index in
                guard !hoverTracker.isHoverSelection(index),
                      let tabID = entries.first(where: { $0.index == index })?.tab.id
                else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) {
                    proxy.scrollTo(tabID, anchor: .center)
                }
            }
        }
        .padding(Self.windowMargin)
    }

    private var cards: some View {
        CenteredRows(spacing: Self.spacing) {
            ForEach(entries, id: \.tab.id) { entry in
                TabSwitcherCard(
                    tab: entry.tab,
                    number: entry.number,
                    isSelected: entry.index == selection,
                    paneAspect: paneAspect
                )
                .onContinuousHover { phase in
                    guard case .active = phase,
                          hoverTracker.noteHover(over: entry.index, current: selection)
                    else { return }
                    onHover(entry.index)
                }
                .onTapGesture { onClick(entry.index) }
                .id(entry.tab.id)
            }
        }
    }
}

/// Wraps its children into rows at the width it is proposed and centers each
/// row. The native form of "how many cards fit": the layout answers from the
/// width it is actually given, so the panel's padding and the rows' spacing
/// can never disagree with a capacity computed beside them.
private struct CenteredRows: Layout {
    let spacing: CGFloat

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let rows = rows(fitting: proposal.width, subviews: subviews)
        return CGSize(
            width: rows.map(\.width).max() ?? 0,
            height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        )
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        var y = bounds.minY
        for row in rows(fitting: bounds.width, subviews: subviews) {
            var x = bounds.minX + (bounds.width - row.width) / 2
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: .unspecified)
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    /// Greedy: a row takes children until the next would not fit. A row is
    /// never empty, so a child wider than the width still gets one of its own.
    private func rows(fitting width: CGFloat?, subviews: Subviews) -> [Row] {
        let limit = width ?? .infinity
        var rows: [Row] = []
        var row = Row()
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            if !row.indices.isEmpty, row.width + spacing + size.width > limit {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}

// MARK: - Card

/// One tab: a miniature of its split layout with each pane's own preview and
/// name, over the tab's title row.
struct TabSwitcherCard: View {
    let tab: TerminalTab
    /// The tab's 1-based number in the project, for the numbered tab icons.
    let number: Int
    let isSelected: Bool
    let paneAspect: CGFloat?

    /// Height of the preview at a comfortably wide pane region. A narrow
    /// (portrait) one grows TALLER instead of the card growing wider than its
    /// picture — see `previewHeight(forPaneAspect:)`.
    private static let basePreviewHeight: CGFloat = 140
    /// Ceiling on that growth, so an extremely tall pane region can't turn the
    /// strip into a wall.
    private static let maxPreviewHeight: CGFloat = 190
    /// Width a narrow card is grown toward — enough to carry an icon and some
    /// title. Reached by making the preview taller, NEVER by padding the card
    /// wider than its picture: a card with surplus width has to distribute it,
    /// and centering that surplus is what made the side padding drift away
    /// from the top padding as the window changed shape.
    private static let widthTarget: CGFloat = 116
    static let fallbackAspect = PaneMosaic.fallbackAspect
    private static let cornerRadius: CGFloat = 8
    /// Halo left around the preview for the selection fill to show in at
    /// full strength. The panes hide the fill at 100% window opacity, and
    /// cover it in part below that.
    private static let selectionHalo: CGFloat = 4

    /// Aspect to lay out at, floored so a degenerate measurement can't divide
    /// the height into something enormous.
    private static func safeAspect(_ aspect: CGFloat?) -> CGFloat {
        max(aspect ?? fallbackAspect, 0.2)
    }

    /// Preview height for a pane region: the base, grown toward `widthTarget`
    /// when the region is narrow, capped.
    static func previewHeight(forPaneAspect aspect: CGFloat?) -> CGFloat {
        min(maxPreviewHeight, max(basePreviewHeight, widthTarget / safeAspect(aspect)))
    }

    /// The card's width — exactly its preview plus the halo, at every aspect.
    /// Keeping the two equal is what makes the panel's padding uniform by
    /// construction: there is no surplus for a layout to distribute.
    static func width(forPaneAspect aspect: CGFloat?) -> CGFloat {
        (previewHeight(forPaneAspect: aspect) * safeAspect(aspect)).rounded() + selectionHalo * 2
    }

    private var cardWidth: CGFloat { Self.width(forPaneAspect: paneAspect) }

    var body: some View {
        // Preview, title row and card are all exactly `cardWidth`: the preview
        // because the card's width is derived from it, the title row because
        // it asks for the same. Nothing here is wider than its content, so
        // there is no surplus to center and the panel's padding reads the same
        // on every side at every window shape.
        VStack(alignment: .leading, spacing: 6) {
            PaneMosaic(node: tab.shownRoot)
                // The mosaic gets the pane region's real proportions, so every
                // leaf inside it gets its own pane's proportions, and the
                // frames of a pane of this window fill it with no cut.
                .aspectRatio(Self.safeAspect(paneAspect), contentMode: .fit)
                .frame(height: Self.previewHeight(forPaneAspect: paneAspect))
                // The gaps between leaves are the miniature split dividers,
                // and they are deliberately untinted: whatever sits behind the
                // card shows through them — the selection fill on the selected
                // one, the glass panel on the rest — so a divider reads as a
                // gap in the picture rather than as a drawn line. That does
                // mean two cards of the same layout differ by their backdrop,
                // which is the intent, not a regression to fix with a fill.
                .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                )
                // The selection is a fill hugging the PREVIEW, evenly on all
                // four sides and concentric with its corner, rather than a
                // stroke around the whole card. A card-sized box was the wrong
                // shape for it: the preview takes the pane region's aspect, so
                // on a portrait window it sits well inside a card widened to
                // hold the title, and the highlight framed empty panel instead
                // of the picture.
                .padding(Self.selectionHalo)
                .background(
                    RoundedRectangle(
                        cornerRadius: Self.cornerRadius + Self.selectionHalo,
                        style: .continuous
                    )
                    .fill(isSelected ? Color.primary.opacity(0.14) : .clear)
                )

            HStack(spacing: 6) {
                // The sidebar's own glyph: the chosen tab icon, the agent
                // logo in its brand color, and the status badge. An earlier
                // cut drew a hardcoded terminal symbol and its own spinner
                // here, so the icon preference did nothing on these cards.
                // Deliberately unframed: when "None" leaves nothing to draw
                // it contributes no view and no spacing, and the title stays
                // flush with the preview's edge.
                // Tinted with the title, so the whole row brightens on the
                // selected card rather than a white title beside a dim icon.
                TabGlyph(
                    tab: tab,
                    index: number,
                    tint: isSelected ? .primary : .secondary
                )
                Text(tab.sidebarRowTitle)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            // Inset by the halo so the icon's leading edge lands on the
            // preview's own edge rather than the highlight's.
            .padding(.horizontal, Self.selectionHalo)
            .frame(width: cardWidth, alignment: .leading)
        }
        // The whole card takes the hover and the click. A translucent leaf
        // has a hole in its fill where the picture is, and the picture takes
        // no clicks.
        .contentShape(Rectangle())
    }
}

// MARK: - Pane mosaic

/// The tab's split tree, laid out at card scale with the branches' real
/// ratios, so a 2x2 grid looks like a 2x2 grid. Each leaf renders its frozen
/// preview with the pane's name over it. The sidebar's preview shows it too
/// (`SidebarTabPreview`).
struct PaneMosaic: View {
    let node: SplitNode
    /// Whether the background of a pane at the edge of the mosaic goes on
    /// into the safe area (the sidebar's preview card).
    var fillsSafeArea = false
    /// The opacity of each pane's background. The tab switcher and the
    /// sidebar's hover card both keep the default, the window's.
    var backgroundOpacity: CGFloat = Self.windowOpacity
    /// The fill of the gaps between panes, or nil for none (the tab switcher:
    /// the card's backdrop shows through them). The hover card fills only the
    /// gaps, and not the area under the panes, because the panes can be
    /// translucent.
    var dividerColor: Color?

    /// The window's opacity (Settings → Appearance → Background opacity), so
    /// that what is behind a card shows through it as through the window
    /// (Ethan, issues 1136 and 1360). Opaque under Reduce Transparency.
    static var windowOpacity: CGFloat {
        opacity(
            window: Preferences.shared.windowOpacity,
            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        )
    }

    static func opacity(window: Double, reduceTransparency: Bool) -> CGFloat {
        reduceTransparency ? 1 : CGFloat(window)
    }

    /// Aspect assumed before anything has been measured. Only reachable for a
    /// tab whose panes have never been on screen this run.
    static let fallbackAspect: CGFloat = 16.0 / 10.0

    /// Gap between panes — the miniature of the split divider. Enough to read
    /// as a division at this scale without eating the previews.
    private static let gap: CGFloat = 2

    var body: some View {
        switch node {
        case let .pane(pane):
            PaneMosaicLeaf(pane: pane, fillsSafeArea: fillsSafeArea, backgroundOpacity: backgroundOpacity)
        case let .split(branch):
            GeometryReader { geo in
                let ratio = min(max(branch.ratio, 0.05), 0.95)
                switch branch.direction {
                case .horizontal:
                    let first = max(0, (geo.size.width - Self.gap) * ratio)
                    HStack(spacing: 0) {
                        child(branch.first).frame(width: first)
                        divider.frame(width: Self.gap)
                        child(branch.second)
                    }
                case .vertical:
                    let first = max(0, (geo.size.height - Self.gap) * ratio)
                    VStack(spacing: 0) {
                        child(branch.first).frame(height: first)
                        divider.frame(height: Self.gap)
                        child(branch.second)
                    }
                }
            }
        }
    }

    private func child(_ node: SplitNode) -> PaneMosaic {
        PaneMosaic(node: node, fillsSafeArea: fillsSafeArea, backgroundOpacity: backgroundOpacity, dividerColor: dividerColor)
    }

    /// The gap. At the edge of the mosaic it goes on into the safe area, as
    /// the panes do.
    private var divider: some View {
        Color.clear.background(dividerColor ?? .clear, ignoresSafeAreaEdges: fillsSafeArea ? .all : [])
    }
}

/// One pane of a mosaic: its stored picture over its background.
///
/// Below full opacity the picture has its background in it
/// (`PanePreviewCapture.translucentImage`), so the backdrop of the leaf leaves
/// a hole where the picture is: two layers of a translucent color are darker
/// than the window.
private struct PaneMosaicLeaf: View {
    let pane: Pane
    let fillsSafeArea: Bool
    let backgroundOpacity: CGFloat

    @Environment(AppState.self)
    private var appState

    var body: some View {
        let preview = appState.panePreviews[pane.id]
        let paneColor = Color(nsColor: preview?.background ?? MactermTheme.nsBg)
        // An opaque pane fill stays opaque, as in the window.
        let opaque = backgroundOpacity >= 0.999 || preview?.paneFill == true
        let background = opaque ? paneColor : paneColor.opacity(backgroundOpacity)
        // The pane's background is what defines this leaf's size. The preview
        // goes in an `overlay`, never in the layout: a `resizable` image sized
        // `.fill` reports its own (full-frame) dimensions, so as a ZStack child
        // it grew the leaf past its frame and carried the name chip out of the
        // clipped area with it — the chips were being drawn below the card.
        if !opaque {
            // The picture has its background in it, or there is no picture
            // yet. The leaf's own frame gets the fill with a hole where the
            // picture is, and the strips at its edges fill the safe area.
            let translucent = appState.tabCycler.translucentPicture(of: pane.id, opacity: backgroundOpacity)
            let cursorRow = preview?.cursorRow
            Color.clear
                .overlay {
                    if let translucent { Self.picture(translucent, cursorRow: cursorRow, videos: preview?.videos ?? []) }
                }
                .clipped()
                .background {
                    GeometryReader { leaf in
                        let box = CGRect(origin: .zero, size: leaf.size)
                        let placed = PanePicturePlacement.frame(of: translucent?.size ?? .zero, in: leaf.size, cursorRow: cursorRow)
                        Path { path in
                            path.addRect(box)
                            path.addRect(placed.intersection(box))
                        }
                        .fill(background, style: FillStyle(eoFill: true))
                    }
                }
                .overlay(alignment: .top) {
                    Self.strip(background, height: 0, edges: [.top, .leading, .trailing], fills: fillsSafeArea)
                }
                .overlay(alignment: .bottom) {
                    Self.strip(background, height: 0, edges: [.bottom, .leading, .trailing], fills: fillsSafeArea)
                }
                .overlay(alignment: .leading) {
                    Self.strip(background, width: 0, edges: .leading, fills: fillsSafeArea)
                }
                .overlay(alignment: .trailing) {
                    Self.strip(background, width: 0, edges: .trailing, fills: fillsSafeArea)
                }
        } else {
            Rectangle()
                .fill(background)
                .overlay {
                    if let image = preview?.image { Self.picture(image, cursorRow: preview?.cursorRow, videos: preview?.videos ?? []) }
                }
                .clipped()
                .background(fillsSafeArea ? background : .clear, ignoresSafeAreaEdges: fillsSafeArea ? .all : [])
        }
    }

    /// A line of no width or height at one edge of a leaf. Its fill goes into
    /// the safe area at `edges` only, so it does not cover the leaf.
    private static func strip(
        _ color: Color, width: CGFloat? = nil, height: CGFloat? = nil, edges: Edge.Set, fills: Bool
    ) -> some View {
        Color.clear
            .frame(width: width, height: height)
            .background(color, ignoresSafeAreaEdges: fills ? edges : [])
    }

    /// The picture at its place in the leaf (`PanePicturePlacement`), with
    /// the videos that play on it (issue 1309). The leaf cuts what goes past
    /// its edges. The picture takes no clicks.
    private static func picture(
        _ image: NSImage, cursorRow: ClosedRange<CGFloat>?, videos: [PanePreviewVideo]
    ) -> some View {
        GeometryReader { leaf in
            let placed = PanePicturePlacement.frame(of: image.size, in: leaf.size, cursorRow: cursorRow)
            ZStack(alignment: .topLeading) {
                Image(nsImage: image)
                    .resizable()
                    .frame(width: placed.width, height: placed.height)
                    .offset(x: placed.minX, y: placed.minY)
                ForEach(videos) { video in
                    PanePreviewVideoLayer(video: video, placed: placed)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Where the picture of a pane goes in its box of a card (issue 1219). The
/// box has the shape of the hovered window's pane area. A pane that another
/// window draws has the shape of that window, so its picture does not fit
/// its box.
///
/// - The picture fills the box, from the left edge, and keeps its
///   proportions. The box cuts the rest.
/// - A picture that is wider than its box shows at least
///   `minimumWidthShown` of its width: the scale is smaller, and the empty
///   part is under the picture.
/// - A picture that is taller than its box shows its top, unless the
///   cursor's row does not fit. Then the cursor's row is at the bottom edge,
///   so the newest lines and the prompt show. The picture then starts on
///   the edge of a whole row, so the top shows no half letters, and the gap
///   under the cursor's row is less than one row. A new shell, with its
///   prompt at the top, shows from the top.
/// - A picture with no cursor row (a document, a terminal whose cursor
///   libghostty did not give) shows its top. A full-screen program has a
///   cursor row too, and it is where the program puts its cursor: in an
///   editor, the line that is edited.
enum PanePicturePlacement {
    /// The least part of a wide picture's width that a box shows. Half,
    /// from a comparison for UI review 1303: a cut to the box's height left
    /// about 10 characters of each pane of a split tab, and the whole width
    /// made the text too small to read.
    static let minimumWidthShown: CGFloat = 0.5

    /// The frame of a picture of `size` in a box of `box`, with its origin
    /// at the box's top-left corner. Zero for an empty size.
    static func frame(of size: CGSize, in box: CGSize, cursorRow: ClosedRange<CGFloat>?) -> CGRect {
        guard size.width > 0, size.height > 0, box.width > 0, box.height > 0 else { return .zero }
        let fit = min(box.width / size.width, box.height / size.height)
        let fill = max(box.width / size.width, box.height / size.height)
        let widthLimit = box.width / (size.width * minimumWidthShown)
        let scale = max(fit, min(fill, widthLimit))
        let width = size.width * scale, height = size.height * scale
        var top: CGFloat = 0
        if height > box.height, let cursorRow {
            let cursorBottom = min(cursorRow.upperBound * height, height)
            if cursorBottom > box.height { top = -firstWholeRow(from: cursorBottom - box.height, cursorRow: cursorRow, height: height) }
        }
        return CGRect(x: 0, y: top, width: width, height: height)
    }

    /// The first edge of a row at or under `start`, counted in the rows of
    /// the cursor's height from the cursor's row. A card that starts there
    /// shows no half row at its top (Ethan, UI review 1313). The gap that
    /// this leaves under the cursor's row is less than one row.
    static func firstWholeRow(from start: CGFloat, cursorRow: ClosedRange<CGFloat>, height: CGFloat) -> CGFloat {
        let rowHeight = (cursorRow.upperBound - cursorRow.lowerBound) * height
        let cursorTop = cursorRow.lowerBound * height
        guard rowHeight > 0, cursorTop > start else { return start }
        let rows = ((cursorTop - start) / rowHeight + 0.001).rounded(.down)
        return cursorTop - rows * rowHeight
    }
}
