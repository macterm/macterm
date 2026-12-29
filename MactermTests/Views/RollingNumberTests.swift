import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The numbers of the cards that roll to a new value (issue 1372).
@MainActor
@Suite(.serialized)
struct RollingNumberTests {
    @MainActor
    @Observable
    final class Model {
        var number: Double?
        var rows: [CustomPaletteRow] = []
        init(number: Double? = nil, rows: [CustomPaletteRow] = []) {
            self.number = number
            self.rows = rows
        }
    }

    private struct SystemNumber: View {
        let model: Model
        var body: some View {
            SystemCardNumber(text: model.number.map { SystemCardText.percent($0) }, value: model.number)
        }
    }

    private struct Stats: View {
        let model: Model
        var body: some View {
            ExtensionCardStats(rows: model.rows, cardName: "Counts", size: .medium, pick: { _ in })
        }
    }

    private static func row(_ title: String, _ detail: String) -> CustomPaletteRow {
        CustomPaletteRow(title: title, subtitle: nil, detail: detail, state: nil, icon: nil, match: [], exports: [:], operand: nil)
    }

    private static let size = CGSize(width: 260, height: 90)

    /// The time of a roll in these tests.
    private static let roll = 1.0

    /// The count of different pictures of `content` after `change` that are
    /// not the last one. A roll gives many, a switch gives none, or one when
    /// a picture comes before the view updates.
    private static func picturesBetween(_ content: some View, after change: () -> Void) async throws -> Int {
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: size),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        let view = NSHostingView(rootView: content
            .environment(\.numberRollDuration, roll)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(Color.white))
        window.contentView = view
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { window.close() }
        func picture() throws -> Data {
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            return try #require(rep.tiffRepresentation)
        }
        try await Task.sleep(for: .milliseconds(200))
        let before = try picture()
        change()
        var seen: [Data] = []
        let end = ContinuousClock.now + .milliseconds(600)
        while ContinuousClock.now < end {
            let now = try picture()
            if !seen.contains(now) { seen.append(now) }
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .seconds(roll))
        let after = try picture()
        #expect(after != before)
        return seen.count(where: { $0 != before && $0 != after })
    }

    @Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion), arguments: [(0.12, 0.47), (0.09, 0.1), (0.99, 1)])
    func a_new_value_rolls(old: Double, new: Double) async throws {
        let model = Model(number: old)
        #expect(try await Self.picturesBetween(SystemNumber(model: model)) { model.number = new } >= 3)
    }

    @Test
    func a_first_value_and_a_lost_value_do_not_roll() async throws {
        let model = Model()
        #expect(try await Self.picturesBetween(SystemNumber(model: model)) { model.number = 0.47 } <= 1)
        #expect(try await Self.picturesBetween(SystemNumber(model: model)) { model.number = nil } <= 1)
    }

    /// `SystemSampler` shows the values of a time with no visible card this
    /// way.
    @Test
    func a_change_with_animations_off_does_not_roll() async throws {
        let model = Model(number: 0.12)
        let between = try await Self.picturesBetween(SystemNumber(model: model)) {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { model.number = 0.47 }
        }
        #expect(between <= 1)
    }

    @Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion))
    func a_stat_rolls_to_its_new_count() async throws {
        let model = Model(rows: [Self.row("Open", "9"), Self.row("Draft", "2")])
        let between = try await Self.picturesBetween(Stats(model: model)) {
            model.rows = [Self.row("Open", "10"), Self.row("Draft", "2")]
        }
        #expect(between >= 3)
    }

    @Test(arguments: [
        // A stat that moves takes its number with it.
        ([("Open", "9"), ("Draft", "2")], [("Draft", "2"), ("Open", "9")]),
        // Another stat in its place.
        ([("Open", "9")], [("Closed", "31")]),
        // A text with no number only switches.
        ([("Build", "passed")], [("Build", "failed")]),
        ([("Build", "none")], [("Build", "31")]),
    ])
    func a_stat_does_not_roll_into_another(old: [(String, String)], new: [(String, String)]) async throws {
        let model = Model(rows: old.map { Self.row($0.0, $0.1) })
        let between = try await Self.picturesBetween(Stats(model: model)) {
            model.rows = new.map { Self.row($0.0, $0.1) }
        }
        #expect(between <= 1)
    }

    @Test
    func stats_of_one_title_have_an_identity_each() {
        let rows = [Self.row("Open", "1"), Self.row("Open", "2")]
        let shown = ExtensionCardStats.shown(rows, size: .medium)
        #expect(shown.map(\.index) == [0, 1])
        #expect(Set(shown.map(\.id)).count == 2)
    }

    @Test(arguments: [
        ("7", 7.0), ("1,284", 1284), ("99 %", 99), ("-3", -3), ("3.5", 3.5), ("1.2k", 1200),
        ("512 MB", 512e6), ("1.2 GB", 1.2e9), ("12/30", 12), ("v2.", 2), ("none", nil), ("", nil),
    ] as [(String, Double?)])
    func the_number_of_a_stat_gives_the_direction(text: String, value: Double?) {
        #expect(StatNumber.value(in: text) == value)
    }
}
