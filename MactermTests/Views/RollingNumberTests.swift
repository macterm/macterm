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

    /// A window with `content` that nobody sees, and a function that takes
    /// its picture.
    private static func host(_ content: some View, roll: Double) -> (window: NSWindow, picture: () throws -> Data) {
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
        return (window, {
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            return try #require(rep.tiffRepresentation)
        })
    }

    /// The count of different pictures of `content` after `change` that are
    /// not the last one. A roll gives many, a switch gives none, or one when
    /// a picture comes before the view updates.
    static func picturesBetween(_ content: some View, after change: () -> Void) async throws -> Int {
        try await frames(content, after: change).between.count
    }

    /// The picture before `change`, the different pictures during the roll
    /// that are not the first or the last, and the last picture.
    static func frames(_ content: some View, after change: () -> Void) async throws -> (before: Data, between: [Data], after: Data) {
        let (window, picture) = host(content, roll: roll)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        let before = try picture()
        change()
        var seen: [Data] = []
        let end = ContinuousClock.now + .seconds(roll)
        while ContinuousClock.now < end {
            let now = try picture()
            if !seen.contains(now) { seen.append(now) }
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(400))
        let after = try picture()
        #expect(after != before)
        return (before, seen.filter { $0 != before && $0 != after }, after)
    }

    /// The gray levels of a picture, 0 to 255, one for each pixel.
    private static func grays(_ data: Data) throws -> [UInt8] {
        let rep = try #require(NSBitmapImageRep(data: data))
        let gray = try #require(rep.converting(to: .genericGray, renderingIntent: .default))
        return (0 ..< gray.pixelsHigh).flatMap { y in
            (0 ..< gray.pixelsWide).map { x in
                UInt8(clamping: Int((gray.colorAt(x: x, y: y)?.whiteComponent ?? 0) * 255))
            }
        }
    }

    /// The part of the pixels of `frame` that has more ink than both `old`
    /// and `new`: darker by more than a little, in the light look of the test
    /// host. A fade mixes the old text, the new text and the background, so
    /// no pixel gets darker than both texts. A glyph that moves puts ink
    /// where neither text has it.
    static func partOutside(_ frame: Data, inkOfBoth: [Int]) throws -> Double {
        let f = try grays(frame)
        guard f.count == inkOfBoth.count, !f.isEmpty else { return 1 }
        let outside = f.indices.count { Int(f[$0]) < inkOfBoth[$0] - 24 }
        return Double(outside) / Double(f.count)
    }

    /// For each pixel, the darker gray of `old` and `new`.
    static func inkOfBoth(old: Data, new: Data) throws -> [Int] {
        let (o, n) = try (grays(old), grays(new))
        guard o.count == n.count else { return [] }
        return o.indices.map { Int(min(o[$0], n[$0])) }
    }

    @Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion), arguments: [(0.12, 0.47), (0.05, 0.09)])
    func a_new_value_rolls(old: Double, new: Double) async throws {
        let model = Model(number: old)
        #expect(try await Self.picturesBetween(SystemNumber(model: model)) { model.number = new } >= 3)
    }

    /// The sign moves when the count of digits changes, and a roll draws it
    /// on a digit on its way. The new text fades in and the old one fades
    /// out, and no glyph moves (issue 1475).
    @Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion), arguments: [(0.09, 0.1), (0.99, 1), (1, 0.06)])
    func a_value_with_another_count_of_digits_fades(old: Double, new: Double) async throws {
        let model = Model(number: old)
        let frames = try await Self.frames(SystemNumber(model: model)) { model.number = new }
        #expect(frames.between.count >= 3)
        let ink = try Self.inkOfBoth(old: frames.before, new: frames.after)
        for frame in frames.between {
            #expect(try Self.partOutside(frame, inkOfBoth: ink) < 0.002)
        }
    }

    /// The check of the fade sees a roll, whose digits move.
    @Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion))
    func the_check_of_the_fade_sees_the_glyphs_of_a_roll_move() async throws {
        let model = Model(number: 0.12)
        let frames = try await Self.frames(SystemNumber(model: model)) { model.number = 0.47 }
        let ink = try Self.inkOfBoth(old: frames.before, new: frames.after)
        let worst = try frames.between.map { try Self.partOutside($0, inkOfBoth: ink) }.max() ?? 0
        #expect(worst >= 0.002)
    }

    /// SwiftUI ignores the duration of an animation here and rolls for
    /// 0.93 s. A short roll must be at its end long before that.
    @Test
    func a_roll_ends_at_its_time() async throws {
        let model = Model(number: 0.12)
        let (window, picture) = Self.host(SystemNumber(model: model), roll: 0.1)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        let before = try picture()
        model.number = 0.47
        let deadline = ContinuousClock.now + .seconds(5)
        while try picture() == before, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try await Task.sleep(for: .milliseconds(500))
        let atEnd = try picture()
        #expect(atEnd != before)
        try await Task.sleep(for: .milliseconds(800))
        #expect(try picture() == atEnd)
    }

    /// A card rolls at the system's own speed (issue 1475): the number is
    /// still on its way 0.45 s after the roll starts, and the roll ends
    /// before the next value of the CPU and Network cards, 2 s later.
    @Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion))
    func the_default_roll_has_the_system_speed_and_ends_before_the_next_value() async throws {
        #expect(EnvironmentValues().numberRollDuration == NumberRoll.naturalDuration)
        let model = Model(number: 0.12)
        let (window, picture) = Self.host(SystemNumber(model: model), roll: EnvironmentValues().numberRollDuration)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        let before = try picture()
        model.number = 0.47
        let deadline = ContinuousClock.now + .seconds(5)
        while try picture() == before, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let started = ContinuousClock.now
        try await Task.sleep(until: started + .milliseconds(450))
        let middle = try picture()
        // A busy runner can wake late, when the roll has ended.
        let middleWasOnTime = ContinuousClock.now < started + .milliseconds(700)
        try await Task.sleep(until: started + .milliseconds(1400))
        let atEnd = try picture()
        try await Task.sleep(until: started + .milliseconds(1900))
        #expect(atEnd != before)
        if middleWasOnTime { #expect(middle != atEnd) }
        #expect(try picture() == atEnd)
    }

    @Test
    func a_first_value_and_a_lost_value_do_not_roll() async throws {
        let model = Model()
        #expect(try await Self.picturesBetween(SystemNumber(model: model)) { model.number = 0.47 } <= 1)
        #expect(try await Self.picturesBetween(SystemNumber(model: model)) { model.number = nil } <= 1)
    }

    private final class Readings: SystemReader {
        var values: [Double?]
        init(_ values: [Double?]) {
            self.values = values
        }

        func reset() {}
        func read(at _: ContinuousClock.Instant) async -> Double? {
            values.count > 1 ? values.removeFirst() : values[0]
        }
    }

    private struct SampledNumber: View {
        let sampler: SystemSampler<Readings>
        var body: some View {
            let value = sampler.history.samples.last?.value
            SystemCardNumber(text: value.map { SystemCardText.percent($0) }, value: value)
        }
    }

    /// The pictures of a sampled number between its first reading and the
    /// last of `values`, with or without a time when the card did not show.
    private static func picturesOfSamples(_ values: [Double?], afterReturn: Bool) async throws -> Int {
        try await picturesOfReads(Readings(values), count: values.count, afterReturn: afterReturn) { SampledNumber(sampler: $0) }
    }

    /// The same for the reads of any reader, which `card` draws.
    private static func picturesOfReads<Reader: SystemReader>(
        _ reader: Reader,
        count: Int,
        afterReturn: Bool = false,
        card: (SystemSampler<Reader>) -> some View
    ) async throws -> Int {
        let clock = SystemSamplerTests.FakeClock()
        let sampler = SystemSampler(reader: reader, cadence: .seconds(2), clock: clock, observesSystem: false)
        let open = LockedBox(true)
        let id = sampler.acquire { open.value }
        defer { sampler.release(id) }
        func wait(_ condition: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(5)
            while !condition(), Date() < deadline {
                try await Task.sleep(for: .milliseconds(2))
            }
            #expect(condition(), "timed out")
        }
        try await wait { sampler.reads == 1 && clock.sleeping == 1 }
        if afterReturn {
            open.mutate { $0 = false }
            clock.advance(by: .seconds(2))
            try await wait { sampler.isWaiting }
        }
        var steps: Task<Void, any Error>?
        let between = try await picturesBetween(card(sampler)) {
            if afterReturn {
                open.mutate { $0 = true }
                sampler.gateMayHaveOpened()
            }
            steps = Task {
                while sampler.reads < count {
                    let reads = sampler.reads
                    try await wait { clock.sleeping == 1 || sampler.reads > reads }
                    if sampler.reads == reads { clock.advance(by: .seconds(2)) }
                    try await wait { sampler.reads > reads }
                }
            }
        }
        try await steps?.value
        return between
    }

    @Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion))
    func a_new_sample_rolls() async throws {
        #expect(try await Self.picturesOfSamples([0.12, 0.47], afterReturn: false) >= 3)
    }

    /// The free space of the disk has a value at the first read after a
    /// return, and the CPU, a difference, at the second one.
    @Test(arguments: [[0.12, 0.47], [0.12, nil, 0.47]] as [[Double?]])
    func the_first_sample_after_a_return_does_not_roll(values: [Double?]) async throws {
        #expect(try await Self.picturesOfSamples(values, afterReturn: true) <= 1)
    }

    private struct HostMemory: View {
        let sampler: SystemSampler<HostStatsReader>
        var body: some View {
            let shown = HostStatsShown(sampler.history, at: sampler.shownAt, host: "box")
            let used = shown.history.samples.last?.value.values?.memory?.used
            if let reason = shown.unavailable {
                CardReasonView(line: reason.line, text: reason.text)
            } else {
                SystemCardNumber(text: used.map { "\($0) GB" }, value: used.map(Double.init))
            }
        }
    }

    private struct HostDisk: View {
        let sampler: SystemSampler<DiskReader>
        var body: some View {
            let place = DiskCardContent.Place.host(destination: "box", host: "box", directory: "/")
            let readings = sampler.recentReadings
            let link: HostLink.Status = readings.last == .unreachable ? .unreachable : .connected
            DiskCardContent(state: DiskCardContent.state(place, readings: readings, link: link), layout: .small)
        }
    }

    /// The used memory of a host at each read, in turn. Nil is a lost link.
    private static func picturesOfHost(_ used: [UInt64?]) async throws -> Int {
        var left = used
        var time: Int64 = 0
        let reader = HostStatsReader {
            time += 2000
            guard let used = left.count > 1 ? left.removeFirst() : left[0] else { return .unreachable }
            return .stats(.init(timeMs: time, cpu: nil, memory: .init(total: 99, used: used), interfaces: []))
        }
        return try await picturesOfReads(reader, count: used.count) { HostMemory(sampler: $0) }
    }

    private static func picturesOfHostDisk(_ free: [Int64?]) async throws -> Int {
        var left = free
        let reader = DiskReader {
            guard let free = left.count > 1 ? left.removeFirst() : left[0] else { return .unreachable }
            return .space(.init(available: free * 1_000_000_000, total: 99_000_000_000, volumeName: "/"))
        }
        return try await picturesOfReads(reader, count: free.count) { HostDisk(sampler: $0) }
    }

    @Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion))
    func a_number_of_a_host_rolls() async throws {
        #expect(try await Self.picturesOfHost([12, 47]) >= 3)
        #expect(try await Self.picturesOfHostDisk([12, 47]) >= 3)
    }

    /// A lost host keeps its last number for 2 minutes, so the number after
    /// it can have the same shape.
    @Test
    func the_first_number_after_a_reconnect_does_not_roll() async throws {
        #expect(try await Self.picturesOfHost([12, nil, 47]) <= 1)
        #expect(try await Self.picturesOfHostDisk([12, nil, 47]) <= 1)
    }

    /// From "No server" to a number.
    @Test
    func the_line_of_a_host_with_no_server_does_not_roll() async throws {
        #expect(try await Self.picturesOfHostDisk([nil, 47]) <= 1)
        #expect(try await Self.picturesOfHost([nil, 47]) <= 1)
    }

    /// A change with animations off (`SystemSampler.catchUp`, the first run
    /// of `ExtensionCardRuns` after a return) only switches: no roll and no
    /// fade, also to another shape.
    @Test(arguments: [(0.12, 0.47), (0.09, 0.47), (1, 0.06)])
    func a_change_with_animations_off_does_not_roll(old: Double, new: Double) async throws {
        let model = Model(number: old)
        let between = try await Self.picturesBetween(SystemNumber(model: model)) {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { model.number = new }
        }
        #expect(between <= 1)
    }

    @Test(arguments: [("9 %", "47 %"), ("31", "none")])
    func a_stat_with_animations_off_does_not_fade(old: String, new: String) async throws {
        let model = Model(rows: [Self.row("Traffic", old)])
        let between = try await Self.picturesBetween(Stats(model: model)) {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { model.rows = [Self.row("Traffic", new)] }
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
        ([("Open", "9")], [("Closed", "3")]),
        // A text with no number only switches.
        ([("Build", "passed")], [("Build", "failed")]),
        ([("Build", "none")], [("Build", "31")]),
        ([("Build", "31")], [("Build", "none")]),
    ])
    func a_stat_does_not_roll_into_another(old: [(String, String)], new: [(String, String)]) async throws {
        let model = Model(rows: old.map { Self.row($0.0, $0.1) })
        let between = try await Self.picturesBetween(Stats(model: model)) {
            model.rows = new.map { Self.row($0.0, $0.1) }
        }
        #expect(between <= 1)
    }

    /// A stat with another sign, unit or count of digits fades to its new
    /// text, and no glyph moves (issue 1475).
    @Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion), arguments: [
        ("0 kB/s", "148 kB/s"), ("9 kB/s", "1 MB/s"), ("99 %", "100 %"), ("999", "1,000"),
    ])
    func a_stat_of_another_shape_fades(old: String, new: String) async throws {
        let model = Model(rows: [Self.row("Traffic", old)])
        let frames = try await Self.frames(Stats(model: model)) { model.rows = [Self.row("Traffic", new)] }
        #expect(frames.between.count >= 3)
        let ink = try Self.inkOfBoth(old: frames.before, new: frames.after)
        for frame in frames.between {
            #expect(try Self.partOutside(frame, inkOfBoth: ink) < 0.002)
        }
    }

    @Test(arguments: [
        ("12 %", "47 %", true), ("9", "10", true), ("1,284", "1,310", true), ("3.36 GB", "3.35 GB", true),
        ("99 %", "100 %", false), ("0 kB/s", "148 kB/s", false), ("9 kB/s", "1 MB/s", false),
        ("3.3 GB", "3.37 GB", false), ("999", "1,000", false), ("3", "-3", false), ("none", "3", false),
    ])
    func a_shape_is_the_sign_the_unit_and_the_places_of_the_digits(one: String, other: String, same: Bool) {
        #expect((StatNumber.shape(of: one) == StatNumber.shape(of: other)) == same)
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
        ("512 MB", 512e6), ("1.2 GB", 1.2e9), ("12/30", 12), ("v2.", 2), ("build-9", 9), ("温度-5", -5), ("none", nil), ("不一致", nil), (
            "",
            nil
        ),
    ] as [(String, Double?)])
    func the_number_of_a_stat_gives_the_direction(text: String, value: Double?) {
        #expect(StatNumber.value(in: text) == value)
    }
}
