import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The place and the shape of the remove button (−) of Edit Cards (Ethan, UI
/// reviews 0985, 0998 and 1005): it is a circle, its center is on the card's top-left corner, and the part outside
/// the card draws and takes a click. The real project screen runs in a
/// window that is not shown, because both are facts of the laid-out view.
/// It also measures the space between the outline and the text of Macterm's
/// own cards (UI review 1161).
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
        return Harness(
            state: state, windowState: windowState, window: window,
            corner: CGPoint(x: left, y: top)
        )
    }

    private static func capture(_ view: NSView) throws -> (rep: NSBitmapImageRep, scale: CGFloat) {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return (rep, CGFloat(rep.pixelsWide) / view.bounds.width)
    }

    /// The left edge of the card's outline, in the row of pixels at `y`:
    /// the first pixel that is not the background. The grid is centered, and
    /// a Mac with no trackpad (CI) has a scroller that takes width from it,
    /// so the edge is measured and not calculated.
    private static func firstInk(in view: NSView, y: CGFloat) throws -> CGFloat {
        let (rep, scale) = try capture(view)
        func channels(_ x: Int) -> [CGFloat] {
            guard let color = rep.colorAt(x: x, y: Int(y * scale))?.usingColorSpace(.sRGB) else { return [] }
            return [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent]
        }
        let background = channels(0)
        let first = (0 ..< rep.pixelsWide).first { x in
            zip(channels(x), background).contains { abs($0 - $1) > 0.2 }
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

    /// The card's own content is not the button: its title and its icon
    /// start under the circle.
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

    // MARK: - The text of Macterm's own cards

    /// The left and right space between the edges of a card and its text.
    private struct TextInsets {
        let left: CGFloat
        let right: CGFloat
    }

    /// The space in the project card, Shortcuts and an extension card, on
    /// the real grid. It reads the rows under the remove button.
    private static func textInsets(isEditing: Bool, appearance: NSAppearance.Name) throws -> [TextInsets] {
        let state = TestModel.appState()
        // A name that is longer than the card, so it goes to the right edge.
        let project = TestModel.project(state, name: String(repeating: "n", count: 200))
        let counts = ExtensionCard(
            id: "github/Counts", runID: "r", extensionName: "GitHub", icon: .symbol("square"), name: "Counts",
            paletteID: "github/counts", node: "counts", interval: .seconds(60), places: [.screen], size: .medium,
            template: .stats
        )
        let placed = [
            CardArrangement.Placed(card: CardOffer.project.id, size: .wide, cell: CardLattice.Cell(column: 0, row: 0)),
            CardArrangement.Placed(card: CardOffer.shortcuts.id, size: .wide, cell: CardLattice.Cell(column: 0, row: 1)),
            CardArrangement.Placed(card: counts.id, size: .medium, cell: CardLattice.Cell(column: 0, row: 2)),
        ]
        let layout = ProjectScreenGrid.layout(placed, width: 900)
        let margin: CGFloat = 20
        let view = NSHostingView(rootView: ProjectCardGrid(
            project: project, layout: layout, extensionCards: [counts.id: counts],
            arrangement: CardArrangement(screen: placed, insights: [], seen: []), isEditing: isEditing
        )
        .padding(margin)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(state)
        .environment(WindowState(activeProjectID: project.id))
        .environment(TestModel.projectStore(state)))
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: view.fittingSize),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = view
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        let (rep, scale) = try capture(view)
        func brightness(_ x: Int, _ y: Int) -> CGFloat {
            rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.brightnessComponent ?? 0
        }
        return try layout.frames.map { frame in
            let rect = frame.rect.offsetBy(dx: margin, dy: margin)
            // Inside the outline (2 pt), under the button (14 pt) and over
            // the bottom corners of the outline.
            let columns = Int((rect.minX + 3) * scale) ..< Int((rect.maxX - 3) * scale)
            let rows = Int((rect.minY + 16) * scale) ..< Int((rect.maxY - CardEditMetrics.cornerRadius - 1) * scale)
            let background = brightness(columns.lowerBound, rows.lowerBound)
            let ink = columns.filter { x in rows.contains { abs(brightness(x, $0) - background) > 0.1 } }
            return try TextInsets(
                left: CGFloat(#require(ink.first)) / scale - rect.minX,
                right: rect.maxX - CGFloat(#require(ink.last) + 1) / scale
            )
        }
    }

    /// The text is as far from the edges as in an extension card (Ethan, UI
    /// review 1161), and does not move when an edit starts or ends.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func the_text_of_the_own_cards_is_clear_of_the_outline(appearance: NSAppearance.Name) throws {
        let live = try Self.textInsets(isEditing: false, appearance: appearance)
        let editing = try Self.textInsets(isEditing: true, appearance: appearance)
        try #require(live.count == 3 && editing.count == 3)
        for (before, after) in zip(live, editing) {
            #expect(abs(before.left - after.left) <= 0.5 && abs(before.right - after.right) <= 0.5, "\(before) \(after)")
        }
        // A glyph starts up to 2 pt inside its own frame, and a cut name
        // ends up to one letter before the edge.
        let reference = editing[2].left
        for card in editing.prefix(2) {
            #expect(abs(card.left - reference) <= 2, "\(card) \(reference)")
            #expect(card.right >= reference - 2 && card.right <= reference + 12, "\(card) \(reference)")
        }
    }
}
