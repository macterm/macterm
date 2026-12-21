import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// How many rows a list card of each size shows (design 018 §1). The card
/// shows the longest list that fits its body (`ExtensionCardRows`), with no
/// "N More" row. The
/// test measures each list that `ViewThatFits` can pick and takes the
/// longest that fits, with rows that have every field. The counts depend on
/// the system's metrics of a group box and a row.
@MainActor
struct ProjectCardGridTests {
    private static func items(_ count: Int, subtitle: Bool) -> [PaletteItem] {
        (0 ..< count).map { index in
            PaletteItem(
                id: "row\(index)",
                title: "api-server-\(index)",
                subtitle: subtitle ? "Up 3 hours" : nil,
                detail: "8080",
                state: .ok,
                action: {}
            )
        }
    }

    private static func height(_ view: some View) -> CGFloat {
        NSHostingView(rootView: view).fittingSize.height
    }

    /// The size of the body of a list card of `size`: the card less the
    /// group box's insets, the card's padding, and the title line inside
    /// the box with the gap under it (Ethan, UI reviews 0935 and 0940).
    private static func body(_ size: CardSize) -> CGSize {
        let inner: CGFloat = 40
        let box = NSHostingView(rootView: GroupBox {
            Color.clear.frame(width: inner, height: inner)
        }).fittingSize
        let title = NSHostingView(rootView: ExtensionCardTitle(
            name: "Containers",
            icon: .symbol("shippingbox"),
            problem: nil,
            open: {}
        )).fittingSize
        let padding = ExtensionCardMetrics.padding
        return CGSize(
            width: ProjectScreenGrid.length(size.span.columns) - (box.width - inner) - padding.leading - padding.trailing,
            height: ProjectScreenGrid.height(size.span.rows) - (box.height - inner) - padding.top - padding.bottom
                - title.height - ExtensionCardMetrics.titleGap
        )
    }

    /// The rows that a card of `size` shows of `total` rows. A run gives
    /// at most `ExtensionCardState.rowLimit` rows (`limit`).
    private static func shownRows(
        _ size: CardSize,
        of total: Int,
        subtitle: Bool = true,
        limit: Int = ExtensionCardState.rowLimit
    ) -> Int {
        let body = body(size)
        let style: ExtensionCardRow.Style = size == .small ? .titleOnly : .full
        let given = min(total, limit)
        let rows = ExtensionCardRows(items: items(given, subtitle: subtitle), style: style, run: { _ in })
        return (0 ... given).reversed().first { count in
            height(rows.list(count).frame(width: body.width)) <= body.height
        } ?? 0
    }

    /// Rows of one line: a small card 4 (title only), a medium 4, a large
    /// 10. A card has no "N More" row (Ethan, 2026-12-12).
    @Test
    func each_size_shows_its_rows_of_one_line() {
        #expect(Self.shownRows(.small, of: 20, subtitle: false) == 3)
        #expect(Self.shownRows(.medium, of: 20, subtitle: false) == 3)
        #expect(Self.shownRows(.large, of: 20, subtitle: false) == 8)
    }

    /// A large card holds every row that a run gives.
    @Test
    func a_run_gives_the_rows_that_a_large_card_holds() {
        #expect(Self.shownRows(.large, of: 20, subtitle: false, limit: 20) == ExtensionCardState.rowLimit)
    }

    /// Rows with a subtitle are two lines: a medium card 2, a large 6. A
    /// small card shows the title only, so it still shows 4.
    @Test
    func rows_with_a_subtitle_take_more_height() {
        #expect(Self.shownRows(.small, of: 20) == 3)
        #expect(Self.shownRows(.medium, of: 20) == 2)
        #expect(Self.shownRows(.large, of: 20) == 5)
    }

    @Test
    func a_short_list_shows_all_its_rows() {
        #expect(Self.shownRows(.large, of: 2) == 2)
    }

    // MARK: - Stats

    private static func stat(_ index: Int, detail: String? = "1,284") -> CustomPaletteRow {
        CustomPaletteRow(
            title: "Open pull requests \(index)",
            subtitle: nil,
            detail: detail,
            state: .warning,
            icon: nil,
            match: [],
            exports: [:],
            operand: nil
        )
    }

    /// A stats card shows 1 stat when small and 2 when medium or large,
    /// and each size holds its stats (issue 0856).
    @Test
    func each_size_holds_its_stats() {
        let rows = (0 ..< 8).map { Self.stat($0) }
        #expect(ExtensionCardStats.shown(rows, size: .small).count == 1)
        #expect(ExtensionCardStats.shown(rows, size: .medium).count == 2)
        #expect(ExtensionCardStats.shown(rows, size: .large).count == 2, "no extension gives more than two counts")
        for size in CardSize.extensionSizes {
            let body = Self.body(size)
            let stats = ExtensionCardStats(rows: rows, size: size, open: {})
            #expect(Self.height(stats.frame(width: body.width)) <= body.height, "\(size) holds its stats")
        }
    }

    /// A five-digit number fits the width of a stat of a small card at
    /// its full size, so a count does not shrink or get cut.
    @Test
    func a_five_digit_number_fits_a_small_card() {
        let row = CustomPaletteRow(
            title: "PRs",
            subtitle: nil,
            detail: "12,345",
            state: nil,
            icon: nil,
            match: [],
            exports: [:],
            operand: nil
        )
        let stat = NSHostingView(rootView: ExtensionCardStat(row: row).fixedSize()).fittingSize
        #expect(stat.width <= Self.body(.small).width)
    }

    @Test
    func a_row_with_no_number_draws_no_stat() {
        let rows = [Self.stat(0, detail: nil), Self.stat(1), Self.stat(2)]
        #expect(ExtensionCardStats.shown(rows, size: .medium).map(\.title) == ["Open pull requests 1", "Open pull requests 2"])
    }

    /// A stats card whose rows have no number shows what an empty result
    /// shows, or the error of its last run. A list card shows its rows. No
    /// card hides (Ethan, UI review 0927).
    @Test
    func a_stats_card_with_no_number_shows_the_empty_line() {
        func card(_ template: CardTemplate) -> ExtensionCard {
            ExtensionCard(
                id: "github/Counts", runID: "r", extensionName: "GitHub", icon: .symbol("number"), name: "Counts",
                paletteID: "github/counts", node: "counts", interval: .seconds(60), places: [.screen], size: .medium,
                template: template
            )
        }
        let noNumber: ExtensionCardState.Display = .rows([Self.stat(0, detail: nil)], more: 0, problem: nil)
        #expect(card(.stats).shown(noNumber) == .empty)
        let failed: ExtensionCardState.Display = .rows([Self.stat(0, detail: nil)], more: 0, problem: "gh failed")
        #expect(card(.stats).shown(failed) == .problem("gh failed"))
        #expect(card(.list).shown(noNumber) == noNumber)
        let number: ExtensionCardState.Display = .rows([Self.stat(0)], more: 0, problem: nil)
        #expect(card(.stats).shown(number) == number)
        for display in [ExtensionCardState.Display.loading, .problem("Needs gh"), .empty] {
            #expect(card(.stats).shown(display) == display)
        }
    }

    /// Every extension card of a project that has them draws, whatever its
    /// card shows (Ethan, UI review 0927). A remote project draws none.
    @Test
    func every_extension_card_of_a_local_project_draws() {
        let cards = ["docker/Containers", "github/Pull Requests"].map { id in
            ExtensionCard(
                id: id, runID: id, extensionName: "E", icon: .symbol("number"), name: id, paletteID: id, node: "n",
                interval: .seconds(60), places: [.screen], size: .medium, template: .list
            )
        }
        #expect(ProjectCardGrid.drawing(cards, eligible: true) == ["docker/Containers", "github/Pull Requests"])
        #expect(ProjectCardGrid.drawing(cards, eligible: false).isEmpty)
    }

    // MARK: - Macterm's own cards

    /// The size that a built-in card needs: its content alone, because a
    /// built-in card has no box (Ethan, UI review 0935).
    private static func fitting(_ content: some View) -> CGSize {
        NSHostingView(rootView: content).fittingSize
    }

    /// The project card and Shortcuts fit a wide strip (572 × 61 pt) with
    /// no cut line (UI review 0919): two lines of text each. Measured on
    /// macOS 27: the project card 187 × 37 pt, Shortcuts 277 × 36 pt.
    @Test
    func the_built_in_cards_fit_a_wide_strip() {
        let strip = CGSize(width: ProjectScreenGrid.length(4), height: ProjectScreenGrid.height(1))
        let project = Self.fitting(ProjectNameCard(names: ["Work", "api"], path: "admin@192.0.2.1:/srv/app"))
        let shortcuts = Self.fitting(ShortcutHints(perLine: 2))
        #expect(project.height <= strip.height)
        #expect(shortcuts.height <= strip.height)
        #expect(shortcuts.width <= strip.width)
    }

    /// In the stack, Shortcuts shows one hint in each line, in its stacked
    /// rows, with no cut label (UI review 1030: a screen 264 pt wide cut
    /// "New project" with two hints in each line).
    @Test
    func shortcuts_fit_the_stack_of_a_narrow_window() {
        let layout = ProjectScreenGrid.layout(
            [CardArrangement.Placed(card: CardOffer.shortcuts.id, size: .wide, cell: CardLattice.Cell(column: 0, row: 0))],
            width: 264
        )
        #expect(layout.columns == 1)
        let frame = layout.frames[0].rect
        let twoInALine = Self.fitting(ShortcutHints(perLine: 2))
        let oneInALine = Self.fitting(ShortcutHints(perLine: 1))
        #expect(twoInALine.width > frame.width)
        #expect(oneInALine.width <= frame.width)
        #expect(oneInALine.height <= frame.height)
        // At 2 columns the strip is 280 pt wide and 1 row high: two hints
        // in each line still fit there.
        #expect(twoInALine.width <= ProjectScreenGrid.length(2))
    }
}

/// Edit Cards in the context menu of a card and of the project screen shows
/// its keybind, and follows a rebind. A closed menu answers no chord, so
/// `KeyRouter` stays the one owner of the keybind (issue 1083,
/// `ContextMenuKeybind`). The real project screen runs in a window that is
/// not shown.
@MainActor
@Suite(.serialized)
struct ProjectCardMenuTests {
    private struct Harness {
        let window: NSWindow
        let view: NSView
        let windowState: WindowState
        /// The middle of the first row of cards, from the view's top.
        let cardY: CGFloat
    }

    private let action = HotkeyAction.editCards

    private func makeHarness() async throws -> Harness {
        let state = TestModel.appState()
        let project = TestModel.project(state)
        let size = CGSize(width: 900, height: 900)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: size),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let windowState = state.canonicalWindowState(for: window, proposed: WindowState(activeProjectID: project.id))
        state.noteKeyWindow(windowState)
        state.showProjectScreen(project, in: windowState)
        let view = NSHostingView(
            rootView: EmptyProjectView(project: project)
                .environment(state)
                .environment(windowState)
                .environment(TestModel.projectStore(state))
        )
        window.contentView = view
        window.alphaValue = 0
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(300))
        view.layoutSubtreeIfNeeded()

        let screen = ProjectCardGrid.screen(for: project, appState: state, window: windowState)
        let layout = ProjectScreenGrid.layout(screen.placed, width: size.width)
        let frame = try #require(layout.frames.first)
        return Harness(window: window, view: view, windowState: windowState, cardY: ProjectScreenGrid.padding + frame.rect.midY)
    }

    /// The menu that a right click at `point` (from the view's top left) opens.
    private func menu(at point: CGPoint, in harness: Harness) -> NSMenu? {
        let location = harness.view.convert(point, to: nil)
        guard let event = NSEvent.mouseEvent(
            with: .rightMouseDown, location: location, modifierFlags: [], timestamp: 0,
            windowNumber: harness.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ) else { return nil }
        return harness.view.menu(for: event)
    }

    /// The menu of the first card in the first row. The grid is centered,
    /// so the card's left edge is found and not calculated.
    private func cardMenu(in harness: Harness) -> NSMenu? {
        for x in stride(from: CGFloat(0), to: harness.view.bounds.width, by: 10) {
            if let menu = menu(at: CGPoint(x: x, y: harness.cardY), in: harness),
               menu.items.contains(where: { $0.title == "Remove Card" }) {
                return menu
            }
        }
        return nil
    }

    /// The menu of the screen, under the cards.
    private func screenMenu(in harness: Harness) -> NSMenu? {
        menu(at: CGPoint(x: harness.view.bounds.midX, y: harness.view.bounds.maxY - 20), in: harness)
    }

    private func editCards(in menu: NSMenu?) throws -> NSMenuItem {
        try #require(menu?.items.first { $0.title == "Edit Cards" })
    }

    /// Sets the binding of Edit Cards for one test, and puts back the
    /// binding from before.
    private func withBinding(_ shortcut: String, _ body: () async throws -> Void) async throws {
        let prior = Preferences.defaults.string(forKey: action.defaultsKey)
        defer {
            HotkeyRegistry.setShortcutString(prior ?? action.defaultShortcut, for: action)
            if prior == nil { Preferences.defaults.removeObject(forKey: action.defaultsKey) }
        }
        HotkeyRegistry.setShortcutString(shortcut, for: action)
        try await body()
    }

    @Test
    func edit_cards_shows_its_keybind_and_answers_no_chord() async throws {
        try await withBinding("cmd+opt+e") {
            let harness = try await makeHarness()
            defer { harness.window.close() }

            let card = try editCards(in: cardMenu(in: harness))
            #expect(card.keyEquivalent == "e")
            #expect(card.keyEquivalentModifierMask == [.command, .option])
            let screenMenu = screenMenu(in: harness)
            #expect(screenMenu?.items.contains { $0.title == "Remove Card" } == false)
            let screen = try editCards(in: screenMenu)
            #expect(screen.keyEquivalent == "e")
            #expect(screen.keyEquivalentModifierMask == [.command, .option])

            // The menus are closed: the chord reaches no item.
            let chord = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.command, .option], timestamp: 0,
                windowNumber: harness.window.windowNumber, context: nil, characters: "e",
                charactersIgnoringModifiers: "e", isARepeat: false, keyCode: 14
            ))
            #expect(!harness.window.performKeyEquivalent(with: chord))
            #expect(harness.windowState.cardEdit == nil)
        }
    }

    @Test
    func edit_cards_follows_a_rebind_and_a_clear() async throws {
        try await withBinding("cmd+opt+e") {
            let harness = try await makeHarness()
            defer { harness.window.close() }

            HotkeyRegistry.setShortcutString("cmd+opt+j", for: action)
            try await Task.sleep(for: .milliseconds(300))
            #expect(try editCards(in: cardMenu(in: harness)).keyEquivalent == "j")
            #expect(try editCards(in: screenMenu(in: harness)).keyEquivalent == "j")

            HotkeyRegistry.setShortcutString("none", for: action)
            try await Task.sleep(for: .milliseconds(300))
            #expect(try editCards(in: cardMenu(in: harness)).keyEquivalent.isEmpty)
            #expect(try editCards(in: screenMenu(in: harness)).keyEquivalent.isEmpty)
        }
    }
}
