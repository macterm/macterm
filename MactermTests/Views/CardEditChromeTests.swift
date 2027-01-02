import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The place and the shape of the remove button (−) of Edit Cards (Ethan, UI
/// reviews 0985, 0998 and 1005): it is a circle, its center is on the card's top-left corner, and the part outside
/// the card draws and takes a click. The real project screen runs in a
/// window that is not shown, because both are facts of the laid-out view.
/// It also measures the text of Macterm's own cards (UI review 1189) and the
/// outlines of all cards (UI review 1201).
@MainActor
@Suite(.serialized)
struct CardEditChromeTests {
    @MainActor
    private struct Harness {
        let state: AppState
        let windowState: WindowState
        let window: NSWindow
        /// The top-left corner of the project card, from the window's top left.
        let corner: CGPoint

        var isOnScreen: Bool {
            windowState.cardEdit?.arrangement.screen.contains { $0.card == CardOffer.project.id } == true
        }
    }

    /// The project screen in edit mode. The window is lower than the cards,
    /// so the grid starts at the top with its padding.
    private func makeHarness() async throws -> Harness {
        let state = TestModel.appState()
        let project = TestModel.project(state)
        let size = CGSize(width: 900, height: 170)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: size),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let windowState = state.canonicalWindowState(for: window, proposed: WindowState(activeProjectID: project.id))
        state.noteKeyWindow(windowState)
        state.showProjectScreen(project, in: windowState)
        state.beginEditingCards(in: windowState)
        window.contentView = NSHostingView(
            rootView: EmptyProjectView(project: project)
                .environment(state)
                .environment(windowState)
                .environment(TestModel.projectStore(state))
        )
        window.appearance = NSAppearance(named: .aqua)
        window.alphaValue = 0
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(300))
        window.contentView?.layoutSubtreeIfNeeded()

        let screen = ProjectCardGrid.screen(for: project, appState: state, window: windowState)
        let layout = ProjectScreenGrid.layout(screen.placed, width: size.width)
        let frame = try #require(layout.frames.first { $0.card == CardOffer.project.id })
        let top = ProjectScreenGrid.padding + frame.rect.minY
        let left = try Self.firstInk(in: #require(window.contentView), y: top + frame.rect.height / 2)
        // The outline is outside the card.
        return Harness(
            state: state, windowState: windowState, window: window,
            corner: CGPoint(x: left + CardEditMetrics.lineWidth, y: top)
        )
    }

    private static func capture(_ view: NSView) throws -> (rep: NSBitmapImageRep, scale: CGFloat) {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return (rep, CGFloat(rep.pixelsWide) / view.bounds.width)
    }

    private static func channels(of rep: NSBitmapImageRep, x: Int, y: Int) -> [CGFloat] {
        guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return [] }
        return [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent]
    }

    /// Whether two pixels differ by more than `limit` in a color channel.
    /// Never compare two pixels by `brightnessComponent`: a blue accent color
    /// has the brightness of white.
    private static func differ(_ first: [CGFloat], _ second: [CGFloat], by limit: CGFloat) -> Bool {
        zip(first, second).contains { abs($0 - $1) > limit }
    }

    /// The left edge of the card's outline, in the row of pixels at `y`:
    /// the first pixel that is not the background. The grid is centered, and
    /// a Mac with no trackpad (CI) has a scroller that takes width from it,
    /// so the edge is measured and not calculated.
    private static func firstInk(in view: NSView, y: CGFloat) throws -> CGFloat {
        let (rep, scale) = try capture(view)
        let row = Int(y * scale)
        let background = channels(of: rep, x: 0, y: row)
        let first = (0 ..< rep.pixelsWide).first { x in
            differ(channels(of: rep, x: x, y: row), background, by: 0.2)
        }
        return try CGFloat(#require(first, "the card has an outline")) / scale
    }

    /// Click at `offset` from the corner, and say whether the card went.
    private func removes(at offset: CGSize) async throws -> Bool {
        let h = try await makeHarness()
        defer { h.window.close() }
        try #require(h.isOnScreen)
        let height = try #require(h.window.contentView).bounds.height
        let point = NSPoint(x: h.corner.x + offset.width, y: height - h.corner.y - offset.height)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: h.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        // The click's tracking reads the mouse-up from the event queue.
        try h.window.postEvent(event(.leftMouseUp), atStart: false)
        try h.window.sendEvent(event(.leftMouseDown))
        for _ in 0 ..< 25 where h.isOnScreen {
            try await Task.sleep(for: .milliseconds(20))
        }
        return !h.isOnScreen
    }

    /// The button's center, and points of its circle (about 24 pt wide) on
    /// each side of the corner.
    @Test(arguments: [
        CGSize.zero,
        CGSize(width: -6, height: -6), CGSize(width: 6, height: -6),
        CGSize(width: -6, height: 6), CGSize(width: 6, height: 6),
    ])
    func a_click_on_each_part_of_the_button_removes_the_card(offset: CGSize) async throws {
        #expect(try await removes(at: offset), "\(offset)")
    }

    /// The button is as wide as it is high: the ends of a capsule, 15 pt to
    /// each side of the corner, are not part of it.
    @Test(arguments: [CGFloat(-15), 15])
    func a_click_beside_the_circle_removes_nothing(x: CGFloat) async throws {
        #expect(try await !removes(at: CGSize(width: x, height: 0)), "\(x)")
    }

    /// The rest of the card is not the button: a click under the circle,
    /// inside the outline, does nothing.
    @Test
    func a_click_inside_the_card_removes_nothing() async throws {
        #expect(try await !removes(at: CGSize(width: 15, height: 18)))
    }

    /// The glyph draws on both sides of the card's edge, centered on the
    /// corner. A capture of a view has no glass, so the glyph stands for the
    /// button.
    @Test
    func the_glyph_draws_across_the_corner() async throws {
        let h = try await makeHarness()
        defer { h.window.close() }
        let (rep, scale) = try Self.capture(#require(h.window.contentView))
        /// Whether black ink is at `x` from the corner, 2 pt up or down.
        func hasInk(_ x: CGFloat) -> Bool {
            stride(from: CGFloat(-2), through: 2, by: 0.5).contains { y in
                let color = rep.colorAt(x: Int((h.corner.x + x) * scale), y: Int((h.corner.y + y) * scale))?
                    .usingColorSpace(.sRGB)
                return color.map { $0.alphaComponent > 0.5 && $0.brightnessComponent < 0.3 } ?? false
            }
        }
        #expect(hasInk(-3), "the part outside the card")
        #expect(hasInk(3), "the part inside the card")
    }

    // MARK: - The text and the outlines on the grid

    /// The drawn columns of one card, from the card's left and right edges
    /// in the grid: negative on the left is outside the card.
    private struct Ink {
        /// The first and last column of the card's text.
        let textLeft: CGFloat
        let textRight: CGFloat
        /// The first and last column of all that draws, the outline too.
        let left: CGFloat
        let right: CGFloat
        /// The end of the first run of the text's columns: the title icon of
        /// a card with a box.
        let firstRunEnd: CGFloat
        /// The first and last row of the text, from the card's top edge, when
        /// `ink` measured the rows. Else 0.
        var textTop: CGFloat = 0
        var textBottom: CGFloat = 0
    }

    /// A window of a screen at `scale`: 1x as on a CI runner, or 2x.
    private final class ScaledWindow: NSWindow {
        var scale: CGFloat = 1
        override var backingScaleFactor: CGFloat { scale }
    }

    /// The ink of the project card, Shortcuts and an extension card, on the
    /// real grid at `width`, in a window at `scale`. It reads the rows under
    /// the remove button.
    private static func ink(
        width: CGFloat, isEditing: Bool, appearance: NSAppearance.Name, scale: CGFloat,
        name: String = String(repeating: "n", count: 200), measuresRows: Bool = false
    ) throws -> [Ink] {
        let state = TestModel.appState()
        // By default, a name that is longer than the card, so it goes to the
        // edges.
        let project = TestModel.project(state, name: name)
        let counts = ExtensionCard(
            id: "github/Counts", runID: "r", extensionName: "GitHub", icon: .symbol("square"), name: "Counts",
            paletteID: "github/counts", node: "counts", interval: .seconds(60), places: [.screen], size: .medium,
            template: .stats
        )
        let placed = [
            CardArrangement.Placed(card: CardOffer.project.id, size: .wide, cell: CardLattice.Cell(column: 0, row: 0)),
            CardArrangement.Placed(card: CardOffer.shortcuts.id, size: .wide, cell: CardLattice.Cell(column: 0, row: 2)),
            CardArrangement.Placed(card: counts.id, size: .medium, cell: CardLattice.Cell(column: 0, row: 4)),
        ]
        let layout = ProjectScreenGrid.layout(placed, width: width)
        let margin = ProjectScreenGrid.padding
        let view = NSHostingView(rootView: ProjectCardGrid(
            project: project, layout: layout, extensionCards: [counts.id: counts],
            arrangement: CardArrangement(screen: placed, insights: [], seen: []), isEditing: isEditing
        )
        .padding(margin)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(state)
        .environment(WindowState(activeProjectID: project.id))
        .environment(TestModel.projectStore(state)))
        let window = ScaledWindow(
            contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: view.fittingSize),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.scale = scale
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = view
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        let (rep, scale) = try capture(view)
        // The bitmap has the scale of the window, not of this Mac's screen.
        try #require(scale == window.scale, "captured at \(scale)x")
        return try layout.frames.map { frame in
            let rect = frame.rect.offsetBy(dx: margin, dy: margin)
            // Under the button (14 pt) and over the bottom corners of the
            // outline.
            let rows = Int((rect.minY + 16) * scale) ..< Int((rect.maxY - CardEditMetrics.cornerRadius - 1) * scale)
            /// The first and last drawn column in `range`, against the
            /// color of its first column.
            @MainActor
            func drawn(_ range: ClosedRange<CGFloat>) throws -> (CGFloat, CGFloat, CGFloat) {
                let columns = Int(range.lowerBound * scale) ..< Int(range.upperBound * scale)
                let background = channels(of: rep, x: columns.lowerBound, y: rows.lowerBound)
                let ink = columns.filter { x in
                    rows.contains { differ(channels(of: rep, x: x, y: $0), background, by: 0.1) }
                }
                let first = try #require(ink.first)
                let runEnd = ink.enumerated().first { $0.element != first + $0.offset }.map { first + $0.offset } ?? (ink.last ?? first) + 1
                return try (
                    CGFloat(first) / scale - rect.minX,
                    CGFloat(#require(ink.last) + 1) / scale - rect.minX,
                    CGFloat(runEnd) / scale - rect.minX
                )
            }
            // Inside the outline, and inside the edge of a box.
            let inner: CGFloat = CardOffer.owner(of: frame.card) == CardOffer.macterm ? 0 : 3
            let text = try drawn(rect.minX + inner ... rect.maxX - inner)
            let all = try drawn(rect.minX - 5 ... rect.maxX + 5)
            var ink = Ink(textLeft: text.0, textRight: text.1 - rect.width, left: all.0, right: all.1 - rect.width, firstRunEnd: text.2)
            if measuresRows {
                // All rows of the card, in the columns of its text.
                let columns = Int((rect.minX + inner + 1) * scale) ..< Int((rect.maxX - inner - 1) * scale)
                let allRows = Int((rect.minY + 1) * scale) ..< Int((rect.maxY - 1) * scale)
                let background = channels(of: rep, x: columns.lowerBound, y: allRows.lowerBound)
                let inked = allRows.filter { y in
                    columns.contains { differ(channels(of: rep, x: $0, y: y), background, by: 0.1) }
                }
                ink.textTop = try CGFloat(#require(inked.first)) / scale - rect.minY
                ink.textBottom = try CGFloat(#require(inked.last) + 1) / scale - rect.minY
            }
            return ink
        }
    }

    /// The lines of Shortcuts share the height of its cell in equal bands
    /// (Ethan, issue 1604: "so it fills the card"): the text goes from near
    /// the top to near the bottom. A short project name is in the middle of
    /// its card (Ethan, issue 1604: "let's try centering the title and
    /// path"). At 4 columns and stacked.
    @Test(arguments: [CGFloat(900), 300])
    func shortcuts_fill_their_cell_and_the_project_card_is_centered(width: CGFloat) throws {
        let cards = try Self.ink(width: width, isEditing: false, appearance: .aqua, scale: 1, name: "api", measuresRows: true)
        try #require(cards.count == 3)
        let height = ProjectScreenGrid.height(CardSize.wide.span.rows)
        let shortcuts = cards[1]
        #expect(shortcuts.textTop < height * 0.15, "\(shortcuts)")
        #expect(shortcuts.textBottom > height * 0.85, "\(shortcuts)")
        // The ink of a centered text is off its middle by the glyphs' own
        // side bearings (2 pt here), and by the space over the capitals and
        // under the line that a text line keeps (6 pt here). A text at the
        // leading edge or at the top is off by far more.
        let project = cards[0]
        #expect(abs(project.textLeft + project.textRight) <= 4, "\(project)")
        #expect(project.textLeft > ExtensionCardMetrics.textInset + 20, "\(project)")
        #expect(abs(project.textTop - (height - project.textBottom)) <= 10, "\(project)")
    }

    /// The text of the own cards has the inset of the text of a card with
    /// a box (issue 1580), the project card's centered in it (issue 1604),
    /// and does not move when an edit starts or ends
    /// (Ethan, UI review 1189). The outline of every card is on its edges in the grid,
    /// its line outside them (Ethan, UI review 1201). At 4 columns, 2
    /// columns and stacked, on a screen at 1x (as on a CI runner) and 2x.
    @Test(arguments: [CGFloat(1), 2], [CGFloat(900), 360, 300])
    func the_text_is_inset_and_every_outline_is_on_the_edges_of_the_grid(scale: CGFloat, width: CGFloat) throws {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            try checkInk(scale: scale, width: width, appearance: appearance)
        }
    }

    private func checkInk(scale: CGFloat, width: CGFloat, appearance: NSAppearance.Name) throws {
        let live = try Self.ink(width: width, isEditing: false, appearance: appearance, scale: scale)
        let editing = try Self.ink(width: width, isEditing: true, appearance: appearance, scale: scale)
        try #require(live.count == 3 && editing.count == 3)
        for (before, after) in zip(live, editing) {
            #expect(abs(before.textLeft - after.textLeft) <= 0.5, "\(before) \(after)")
            #expect(abs(before.textRight - after.textRight) <= 0.5, "\(before) \(after)")
        }
        let inset = ExtensionCardMetrics.textInset
        // The project card is centered (Ethan, issue 1604): its cut name has
        // the same space on each side, at least the inset, and at most half
        // a letter more.
        let project = editing[0]
        #expect(abs(project.textLeft + project.textRight) <= 1, "\(project)")
        #expect(project.textLeft >= inset - 0.5 && project.textLeft <= inset + 10, "\(project)")
        // Shortcuts starts at the inset. A glyph starts up to 2 pt inside
        // its own frame, and a key ends up to one letter before the inset.
        let shortcuts = editing[1]
        #expect(shortcuts.textLeft >= inset - 0.5 && shortcuts.textLeft <= inset + 2, "\(shortcuts)")
        #expect(shortcuts.textRight <= -inset + 0.5 && shortcuts.textRight >= -inset - 12, "\(shortcuts)")
        // The card under them starts its content at the same inset. Its
        // first ink is its title icon, in the middle of a column of
        // `ExtensionCardMetrics.titleIconWidth` that starts at the inset, so
        // the middle of the glyph is the middle of that column. The left
        // edge of the glyph is not: it depends on the glyph and the scale.
        let under = editing[2]
        let iconMiddle = (under.textLeft + under.firstRunEnd) / 2
        #expect(abs(iconMiddle - (inset + ExtensionCardMetrics.titleIconWidth / 2)) <= 1, "\(under) at \(scale)x")
        for card in editing {
            #expect(abs(card.left + CardEditMetrics.lineWidth) <= 0.5, "\(card)")
            #expect(abs(card.right - CardEditMetrics.lineWidth) <= 0.5, "\(card)")
        }
    }
}
