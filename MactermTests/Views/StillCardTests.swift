import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// A card that runs nothing (`StillCard`): a preview of the card gallery and
/// a card in Edit Cards (issue 1150). It draws the same pixels as the card on
/// the project screen, and has no button for a click, the keyboard or
/// VoiceOver.
@MainActor
@Suite(.serialized)
struct StillCardTests {
    enum Part: CaseIterable {
        case title
        case rows
        case stats
        case problem
    }

    @MainActor
    private final class Runs {
        var didRun = false
    }

    private static let size = CGSize(width: 260, height: 110)

    @ViewBuilder
    private static func card(_ part: Part, run: @escaping () -> Void) -> some View {
        switch part {
        case .title:
            ExtensionCardTitle(name: "Containers", icon: .symbol("shippingbox"), problem: "docker failed", open: run)
        case .rows:
            ExtensionCardRows(
                items: [PaletteItem(id: "row", title: "api-server", subtitle: "Up 3 hours", detail: "8080", state: .ok, action: {})],
                style: .full,
                run: { _ in run() }
            )
        case .stats:
            ExtensionCardStats(
                rows: [CustomPaletteRow(
                    title: "Open pull requests", subtitle: nil, detail: "1,284", state: .warning,
                    icon: nil, match: [], exports: [:], operand: nil
                )],
                cardName: "Counts",
                size: .small,
                pick: { _ in run() }
            )
        case .problem:
            ExtensionCardProblem(text: "Not a git repository")
        }
    }

    private static func window(_ content: some View, appearance: NSAppearance.Name = .aqua) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: size),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = NSHostingView(rootView: content
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor)))
        window.alphaValue = 0
        window.orderFrontRegardless()
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    private static func pixels(_ content: some View, _ appearance: NSAppearance.Name) throws -> Data {
        let window = window(content, appearance: appearance)
        defer { window.close() }
        let view = try #require(window.contentView)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return try #require(rep.tiffRepresentation)
    }

    @Test(arguments: Part.allCases, [NSAppearance.Name.aqua, .darkAqua])
    func it_looks_as_the_card_on_the_screen(part: Part, appearance: NSAppearance.Name) throws {
        let live = try Self.pixels(Self.card(part) {}.modifier(StillCard(isStill: false, title: "Card")), appearance)
        let still = try Self.pixels(Self.card(part) {}.modifier(StillCard(isStill: true, title: "Card")), appearance)
        #expect(live == still)
        // The capture sees the faint look of `disabled`, the bug of issue
        // 1150. An error has no button, so its look is the same.
        let disabled = try Self.pixels(Self.card(part) {}.disabled(true), appearance)
        #expect((live == disabled) == (part == .problem))
    }

    /// Click in the content of the card, and say whether its action ran.
    private static func runs(_ part: Part, isStill: Bool) async throws -> Bool {
        let runs = Runs()
        let window = window(card(part) { runs.didRun = true }.modifier(StillCard(isStill: isStill, title: "Card")))
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(100))
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: 40, y: size.height - 12), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        // The click's tracking reads the mouse-up from the event queue.
        try window.postEvent(event(.leftMouseUp), atStart: false)
        try window.sendEvent(event(.leftMouseDown))
        for _ in 0 ..< 15 where !runs.didRun {
            try await Task.sleep(for: .milliseconds(20))
        }
        return runs.didRun
    }

    @Test(arguments: [Part.title, .rows, .stats])
    func a_click_runs_nothing(part: Part) async throws {
        #expect(try await Self.runs(part, isStill: false), "the click reaches a card that runs")
        #expect(try await !Self.runs(part, isStill: true))
    }

    /// The accessibility elements of a view, each as its role and its text.
    /// SwiftUI makes them only while an assistive app runs, which this
    /// attribute says. The function has no `await`, so no other test of the
    /// main actor runs before the attribute goes off again.
    private static func elements(_ content: some View) throws -> [String] {
        let app = AXUIElementCreateApplication(getpid())
        let enhanced = "AXEnhancedUserInterface" as CFString
        try #require(AXUIElementSetAttributeValue(app, enhanced, kCFBooleanTrue) == .success)
        defer { AXUIElementSetAttributeValue(app, enhanced, kCFBooleanFalse) }
        let window = window(content)
        defer { window.close() }
        /// SwiftUI's elements answer the selectors, but do not have the
        /// protocol of AppKit.
        func get(_ name: String, of element: NSObject) -> Any? {
            let selector = Selector(name)
            return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() : nil
        }
        func children(of element: NSObject) -> [String] {
            (get("accessibilityChildren", of: element) as? [NSObject] ?? []).flatMap { child in
                let role = get("accessibilityRole", of: child) as? String ?? ""
                let text = (get("accessibilityLabel", of: child) ?? get("accessibilityValue", of: child)) as? String ?? ""
                return ["\(role) \(text)"] + children(of: child)
            }
        }
        return try children(of: #require(window.contentView))
    }

    /// With no button, the keyboard has nothing to focus and VoiceOver has
    /// nothing to press.
    @Test(arguments: [Part.title, .rows, .stats])
    func it_is_one_element_and_has_no_button(part: Part) throws {
        let live = try Self.elements(Self.card(part) {}.modifier(StillCard(isStill: false, title: "Card")))
        #expect(live.contains { $0.hasPrefix("AXButton") }, "\(live)")
        let still = try Self.elements(Self.card(part) {}.modifier(StillCard(isStill: true, title: "Card")))
        #expect(still == ["AXStaticText Card"])
    }

    // MARK: - The places

    /// An extension card whose palette is not in the store, so it runs
    /// nothing. Its title is a button.
    private static let counts = ExtensionCard(
        id: "github/Counts", runID: "r", extensionName: "GitHub", icon: .symbol("number"), name: "Counts",
        paletteID: "github/counts", node: "counts", interval: .seconds(60), places: [.screen], size: .medium,
        template: .stats
    )

    private static func grid(isEditing: Bool) throws -> [String] {
        let state = TestModel.appState()
        let project = TestModel.project(state)
        let placed = CardArrangement.Placed(card: counts.id, size: .medium, cell: .init(column: 0, row: 0))
        return try elements(ProjectCardGrid(
            project: project,
            layout: ProjectScreenGrid.layout([placed], width: 900),
            extensionCards: [counts.id: counts],
            arrangement: CardArrangement(screen: [placed], insights: [], seen: []),
            isEditing: isEditing
        )
        .environment(state)
        .environment(WindowState(activeProjectID: project.id))
        .environment(TestModel.projectStore(state)))
    }

    @Test
    func edit_cards_makes_a_card_still() throws {
        let live = try Self.grid(isEditing: false)
        #expect(live.contains { $0.hasPrefix("AXButton") }, "\(live)")
        let editing = try Self.grid(isEditing: true)
        #expect(editing.filter { $0.hasPrefix("AXButton") } == ["AXButton Remove Counts"], "\(editing)")
        #expect(editing.contains("AXStaticText Counts"), "\(editing)")
    }

    @Test
    func a_gallery_preview_is_still() throws {
        let state = TestModel.appState()
        let project = TestModel.project(state)
        let item = try Self.elements(
            CardGalleryItem(project: project, offer: Self.counts.offer, extensionCard: Self.counts) { _ in }
                .environment(state)
                .environment(TestModel.projectStore(state))
        )
        #expect(item.filter { $0.hasPrefix("AXButton") } == ["AXButton Add"], "\(item)")
        #expect(item.contains("AXStaticText Counts"), "\(item)")
    }
}
