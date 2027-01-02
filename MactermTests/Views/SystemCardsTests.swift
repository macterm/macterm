import AppKit
@testable import Macterm
import SwiftUI
import Testing

@MainActor
struct SystemCardsTests {
    let start = ContinuousClock.now

    // MARK: - Texts

    @Test
    func the_texts_format_the_values() {
        #expect(SystemCardText.percent(0.234) == "23%")
        #expect(SystemCardText.cores(10) == "avg of 10 cores")
        #expect(SystemCardText.rate(3_200_000) == "\(3.2.formatted()) MB/s")
        #expect(SystemCardText.rate(0) == "0 kB/s")
        #expect(SystemCardText.rate(-5) == "0 kB/s")
        #expect(SystemCardText.rate(.nan) == "0 kB/s")
        #expect(SystemCardText.bytes(16 * 1024 * 1024 * 1024) == "16 GB")
        #expect(SystemCardText.ofTotal(32 * 1024 * 1024 * 1024) == "of 32 GB")
    }

    /// A card number keeps the decimals of its unit, so that a change of a
    /// zero at the end rolls and does not fade (UI review 1488).
    @Test(arguments: [
        (999.0, "1 kB/s"), (999_600, "1.0 MB/s"), (1_000_000, "1.0 MB/s"), (1_200_000, "1.2 MB/s"),
        (12_000_000, "12.0 MB/s"), (999_960_000, "1.00 GB/s"), (3_000_000_000, "3.00 GB/s"),
    ])
    func a_rate_keeps_the_decimals_of_its_unit(bytes: Double, text: String) {
        #expect(SystemCardText.rate(bytes) == text)
    }

    @Test(arguments: [
        (UInt64(3 << 30), "3.00 GB"), (UInt64(3.01 * Double(1 << 30)), "3.01 GB"), (UInt64(12 << 30), "12.00 GB"),
        (UInt64(1023.96 * Double(1 << 20)), "1.00 GB"), (UInt64(512 << 20), "512.0 MB"),
    ])
    func a_memory_number_keeps_the_decimals_of_its_unit(bytes: UInt64, text: String) {
        #expect(SystemCardText.memoryNumber(bytes) == text)
    }

    @Test
    func a_card_number_has_the_decimal_mark_of_the_locale() {
        let german = Locale(identifier: "de_DE")
        // German puts a no-break space before the unit.
        let gigabytes = SystemCardText.size(3_000_000_000, base: 1000, locale: german) { _, _ in 2 }
        #expect(gigabytes.hasPrefix("3,00") && gigabytes.hasSuffix("GB"))
        let megabytes = SystemCardText.size(1_200_000, base: 1000, locale: german) { _, _ in 1 }
        #expect(megabytes.hasPrefix("1,2") && megabytes.hasSuffix("MB"))
    }

    @Test
    func each_card_has_a_label_with_its_values() {
        #expect(SystemCardText.cpuLabel(CPUReader.Load(usage: 0.23, cores: 8)) == "CPU, 23%, average of 8 cores")
        #expect(SystemCardText.cpuLabel(nil) == "CPU, no value yet")
        let gigabyte: UInt64 = 1024 * 1024 * 1024
        let use = MemoryReader.Use(
            total: 32 * gigabyte,
            app: 8 * gigabyte,
            wired: 2 * gigabyte,
            compressed: 2 * gigabyte,
            free: gigabyte
        )
        #expect(SystemCardText.memoryLabel(use) == "Memory, 12 GB used of 32 GB")
        #expect(SystemCardText
            .networkLabel(NetworkReader.Rate(received: 2_000_000, sent: 500_000)) == "Network, 2.0 MB/s down, 500 kB/s up")
    }

    @Test
    func a_chart_has_a_text_value() {
        let points = [SystemChart.Point(id: 0, age: -4, value: 10), SystemChart.Point(id: 1, age: -2, value: 62)]
        #expect(SystemCardText.chartValue(points) { SystemCardText.percent($0 / 100) } == "Last 2 minutes: lowest 10%, highest 62%")
        #expect(SystemCardText.chartValue([]) { "\($0)" } == "No values yet")
    }

    @Test
    func the_network_chart_value_has_both_lines() {
        let down = [SystemChart.Point(id: 0, age: -2, value: 2_000_000)]
        let up = [SystemChart.Point(id: 1000, age: -2, value: 500_000, line: 1)]
        #expect(SystemCardText.networkChartValue(down: down, up: up)
            == "Down: Last 2 minutes: lowest 2.0 MB/s, highest 2.0 MB/s. Up: Last 2 minutes: lowest 500 kB/s, highest 500 kB/s.")
    }

    @Test
    func the_memory_line_is_the_used_memory_in_percent_of_the_total() {
        let half = MemoryReader.Use(total: 200, app: 60, wired: 20, compressed: 20, free: 100)
        #expect(MemoryCardContent.usedPercent(half) == 50)
        let none = MemoryReader.Use(total: 0, app: 1, wired: 0, compressed: 0, free: 0)
        #expect(MemoryCardContent.usedPercent(none) == nil)
        let over = MemoryReader.Use(total: 10, app: 20, wired: 0, compressed: 0, free: 0)
        #expect(MemoryCardContent.usedPercent(over) == 100)
    }

    // MARK: - Charts

    @Test
    func a_chart_starts_again_after_a_pause() {
        var history = SampleHistory<Double>(cadence: .seconds(2))
        for second in [0, 2, 4, 20, 22] {
            history.append(Double(second), at: start + .seconds(second))
        }
        let points = SystemChart.points(history, at: start + .seconds(22)) { $0 }
        #expect(points.map(\.value) == [20, 22])
        #expect(points.map(\.age) == [-2, 0])
        #expect(SystemChart.points(history, at: start + .seconds(40)) { $0 }.isEmpty)
    }

    @Test
    func a_sample_with_no_value_for_the_line_is_not_zero() {
        var history = SampleHistory<Double?>(cadence: .seconds(2))
        for (second, value) in [(0, 1.0), (2, nil), (4, 3.0)] as [(Int, Double?)] {
            history.append(value, at: start + .seconds(second))
        }
        let points = SystemChart.points(history, at: start + .seconds(4)) { $0 }
        #expect(points.map(\.value) == [1, 3])
    }

    @Test
    func two_lines_never_share_an_id() {
        var history = SampleHistory<NetworkReader.Rate>(cadence: .seconds(2))
        history.append(NetworkReader.Rate(received: 1, sent: 2), at: start)
        let down = SystemChart.points(history, at: start) { $0.received }
        let up = SystemChart.points(history, at: start, line: 1) { $0.sent }
        #expect(Set((down + up).map(\.line)).count == 2)
        #expect(Set((down + up).map(\.id)).count == 2)
    }

    @Test
    func a_small_card_stacked_shows_what_a_medium_one_does() {
        #expect(SystemCardLayout(size: .small, onLattice: true) == .small)
        #expect(SystemCardLayout(size: .small, onLattice: false) == .medium)
        #expect(SystemCardLayout(size: .large, onLattice: true) == .large)
    }

    // MARK: - Sizes at the lattice

    /// The height of `content` in its box at the lattice width of `size`,
    /// in a remote project, which adds "This Mac" to the title.
    private static func height(_ content: some View, size: CardSize) -> (needed: CGFloat, card: CGFloat) {
        let width = ProjectScreenGrid.length(size.span.columns)
        let box = SystemCardBox(
            title: "Memory",
            symbol: "memorychip",
            isRemote: true,
            layout: SystemCardLayout(size: size, onLattice: true),
            accessibilityLabel: ""
        ) { content }
        let needed = NSHostingView(rootView: box.frame(width: width)).fittingSize.height
        return (needed, ProjectScreenGrid.height(size.span.rows))
    }

    /// The room that a card keeps in its size. With none, the Medium memory
    /// card fitted here and grew to 138 pt in the VM, where its text is a
    /// little taller (UI review 1176).
    private static let room: CGFloat = 4

    private static let points = (0 ..< 60).map { SystemChart.Point(id: $0, age: Double($0 * 2 - 120), value: Double($0 % 50)) }
    private static let space = DiskReader.Space(available: 120_000_000_000, total: 500_000_000_000, volumeName: "Macintosh HD")
    private static let gigabyte: UInt64 = 1024 * 1024 * 1024
    private static let use = MemoryReader.Use(
        total: 128 * gigabyte, app: 80 * gigabyte, wired: 9 * gigabyte, compressed: 12 * gigabyte,
        free: gigabyte
    )

    @Test(arguments: [CardSize.small, .medium, .large])
    func the_cpu_card_fits_each_size(size: CardSize) {
        let content = CPUCardContent(
            load: CPUReader.Load(usage: 1, cores: 32),
            points: Self.points,
            layout: SystemCardLayout(size: size, onLattice: true)
        )
        let (needed, card) = Self.height(content, size: size)
        #expect(needed + Self.room <= card, "CPU \(size): \(needed) pt of \(card) pt")
    }

    @Test(arguments: [CardSize.small, .medium, .large])
    func the_memory_card_fits_each_size(size: CardSize) {
        let content = MemoryCardContent(
            use: Self.use,
            points: Self.points,
            layout: SystemCardLayout(size: size, onLattice: true)
        )
        let (needed, card) = Self.height(content, size: size)
        #expect(needed + Self.room <= card, "Memory \(size): \(needed) pt of \(card) pt")
    }

    @Test(arguments: [CardSize.small, .medium])
    func the_network_card_fits_each_size(size: CardSize) {
        let content = NetworkCardContent(
            rate: NetworkReader.Rate(received: 987_000_000, sent: 123_400_000),
            points: Self.points,
            layout: SystemCardLayout(size: size, onLattice: true)
        )
        let (needed, card) = Self.height(content, size: size)
        #expect(needed + Self.room <= card, "Network \(size): \(needed) pt of \(card) pt")
    }

    /// A long rate with its arrow fits the text width of a small card in
    /// the one font of both rates (UI review 1235).
    @Test
    func a_long_rate_fits_a_small_card() {
        let text = SystemCardText.rate(987_600_000)
        let label = Label { Text(verbatim: text) } icon: { Image(systemName: "arrow.down") }
            .font(NetworkCardContent.rateFont)
            .monospacedDigit()
            .fixedSize()
        let width = NSHostingView(rootView: label).fittingSize.width
        // The card's inset and the 5 pt of the `GroupBox` on each side.
        let body = ProjectScreenGrid.length(CardSize.small.span.columns) - 2 * (ExtensionCardMetrics.inset + 5)
        #expect(width <= body, "\(text): \(width) pt of \(body) pt")
    }

    // MARK: - Insets

    /// The labels and the lines of the axis stay in the chart (UI review
    /// 1169), but for the half of a gridline at each end. The labels are 100,
    /// 50 and 0 from the top, evenly spaced.
    @Test(arguments: [SystemChart.largeMinHeight, 170])
    func the_percent_axis_stays_in_the_chart(height: CGFloat) throws {
        let margin: CGFloat = 10
        let chart = SystemLineChart(points: [], yDomain: 0 ... 100, showsAxis: true, accessibilityLabel: "", accessibilityValue: "")
            .frame(width: 250, height: height)
            .padding(margin)
            .background(Color.white)
        let host = NSHostingView(rootView: chart)
        host.appearance = NSAppearance(named: .aqua)
        host.frame = NSRect(x: 0, y: 0, width: 250 + 2 * margin, height: height + 2 * margin)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / host.bounds.width
        let labelsLeft = margin + 250 - SystemPercentAxis.labelWidth
        var left = CGFloat.infinity, right: CGFloat = 0, top = CGFloat.infinity, bottom: CGFloat = 0
        var labels: [(top: CGFloat, bottom: CGFloat, right: CGFloat)] = []
        for y in 0 ..< rep.pixelsHigh {
            for x in 0 ..< rep.pixelsWide {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.redComponent < 0.95 else { continue }
                left = min(left, CGFloat(x) / scale)
                right = max(right, CGFloat(x + 1) / scale)
                top = min(top, CGFloat(y) / scale)
                bottom = max(bottom, CGFloat(y + 1) / scale)
                guard CGFloat(x) / scale >= labelsLeft else { continue }
                let row = (top: CGFloat(y) / scale, bottom: CGFloat(y + 1) / scale, right: CGFloat(x + 1) / scale)
                if let last = labels.last, row.top <= last.bottom {
                    labels[labels.count - 1] = (last.top, row.bottom, max(last.right, row.right))
                } else {
                    labels.append(row)
                }
            }
        }
        try #require(labels.count == 3)
        #expect(labels[0].right > labels[1].right && labels[1].right > labels[2].right)
        let gaps = (labels[1].top - labels[0].top, labels[2].top - labels[1].top)
        #expect(abs(gaps.0 - gaps.1) <= 1, "\(gaps)")
        #expect(left == margin)
        #expect(right <= margin + 250)
        #expect(top >= margin - 1 && top <= margin)
        #expect(bottom <= margin + height + 1 && bottom >= margin + height)
    }

    /// The line goes through its points: the span is the width, and a value
    /// is its share of the height from the bottom.
    @Test
    func a_line_goes_through_its_points() {
        let points = [SystemChart.Point(id: 0, age: -120, value: 0), SystemChart.Point(id: 1, age: -60, value: 50)]
        let rect = CGRect(x: 10, y: 20, width: 100, height: 40)
        let line = SystemChartLine(points: points, yDomain: 0 ... 100).path(in: rect)
        #expect(line.boundingRect == CGRect(x: 10, y: 40, width: 50, height: 20))
        let area = SystemChartLine(points: points, yDomain: 0 ... 100, closesToBottom: true).path(in: rect)
        #expect(area.contains(CGPoint(x: 50, y: 59)))
        #expect(!area.contains(CGPoint(x: 70, y: 59)))
        #expect(SystemChartLine(points: [], yDomain: 0 ... 100).path(in: rect).isEmpty)
    }

    /// A chart that ends a card ends as far from the bottom edge of the box
    /// as from the side: the Large CPU card (UI review 1169: 10 pt and
    /// 15 pt), and the Medium CPU and Network cards (UI review 1176: 22 pt
    /// and 15 pt). Both gaps are measured at the chart, not at a glyph,
    /// whose side bearing differs between systems: the side of a Medium
    /// card is the right one, and the side of a Large card, whose axis
    /// labels are on the right, is the left one. The gaps are
    /// facts of the drawn box, so the test draws it in a window and measures
    /// the pixels, at 1x as on a CI runner.
    @Test(arguments: ["CPU large", "CPU medium", "Network medium"])
    func a_chart_has_the_same_inset_at_the_bottom_as_at_the_side(card: String) async throws {
        let points = (0 ..< 60).map { SystemChart.Point(id: $0, age: Double($0 * 2 - 118), value: 40 + Double($0 % 20)) }
        let size: CardSize = card.hasSuffix("large") ? .large : .medium
        let layout = SystemCardLayout(size: size, onLattice: true)
        let content: AnyView = card.hasPrefix("CPU")
            ? AnyView(CPUCardContent(
                load: CPUReader.Load(usage: 0.5, cores: 10),
                points: points,
                layout: layout
            ))
            : AnyView(NetworkCardContent(rate: NetworkReader.Rate(received: 987_000, sent: 12300), points: points, layout: layout))
        let width = ProjectScreenGrid.length(size.span.columns)
        let height = ProjectScreenGrid.height(size.span.rows)
        let margin: CGFloat = 20
        let view = SystemCardBox(title: card, symbol: "cpu", isRemote: false, layout: .medium, accessibilityLabel: "") { content }
            .frame(width: width, height: height)
            .padding(margin)
            .background(Color.white)
        let window = OneTimesWindow(
            contentRect: NSRect(x: 0, y: 0, width: width + 2 * margin, height: height + 2 * margin),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = NSHostingView(rootView: view)
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(300))
        let host = try #require(window.contentView)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / host.bounds.width

        func color(_ x: Int, _ y: Int) -> [CGFloat] {
            guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return [] }
            return [color.redComponent, color.greenComponent, color.blueComponent]
        }
        func differs(_ one: [CGFloat], _ other: [CGFloat], by limit: CGFloat) -> Bool {
            zip(one, other).map { abs($0 - $1) }.reduce(0, +) > limit
        }
        // The box: its fill is a little darker than the white around it.
        let white = color(1, 1)
        let rows = (0 ..< rep.pixelsHigh).filter { differs(color(rep.pixelsWide / 2, $0), white, by: 0.02) }
        let columns = (0 ..< rep.pixelsWide).filter { differs(color($0, rep.pixelsHigh / 2), white, by: 0.02) }
        let top = try #require(rows.first), bottom = try #require(rows.last)
        let left = try #require(columns.first), right = try #require(columns.last)
        // The ink in the box: the text, the chart and its gridlines.
        let fill = color(rep.pixelsWide / 2, top + 6)
        var inkLeft = Int.max, inkRight = 0, inkBottom = 0
        for y in (top + 8) ... (bottom - 8) {
            for x in (left + 8) ... (right - 8) where differs(color(x, y), fill, by: 0.12) {
                inkLeft = min(inkLeft, x)
                inkRight = max(inkRight, x)
                inkBottom = max(inkBottom, y)
            }
        }
        let side = CGFloat(size == .large ? inkLeft - left : right - inkRight) / scale
        let under = CGFloat(bottom - inkBottom) / scale
        #expect(abs(side - under) <= 2, "\(card): side \(side) pt, bottom \(under) pt")
    }

    /// The text of a medium card has a fixed column, so the chart starts at
    /// the same place on the CPU, Memory and Network cards, with a short
    /// number and with a long one (UI review 1182: a chart got narrower
    /// from 0 kB/s to 660 kB/s). The test draws the cards in a window and
    /// finds the start of each chart in a row of pixels near the bottom of
    /// the card, under the text.
    @Test
    func a_medium_chart_starts_at_the_same_place_on_each_card_and_with_each_number() async throws {
        let points = (0 ..< 60).map { SystemChart.Point(id: $0, age: Double($0 * 2 - 120), value: 40 + Double($0 % 20)) }
        let width = ProjectScreenGrid.length(CardSize.medium.span.columns)
        let height = ProjectScreenGrid.height(CardSize.medium.span.rows)
        func card(_ content: some View) -> some View {
            SystemCardBox(title: "Card", symbol: "cpu", isRemote: false, layout: .medium, accessibilityLabel: "") { content }
                .frame(width: width, height: height)
        }
        func row(long: Bool) -> some View {
            let use = MemoryReader.Use(
                total: (long ? 512 : 8) * Self.gigabyte, app: (long ? 400 : 3) * Self.gigabyte, wired: Self.gigabyte,
                compressed: Self.gigabyte, free: Self.gigabyte
            )
            let load = CPUReader.Load(usage: long ? 1 : 0.05, cores: long ? 32 : 8)
            let rate = NetworkReader.Rate(received: long ? 987_600_000 : 0, sent: long ? 660_000 : 0)
            return HStack(spacing: 0) {
                card(CPUCardContent(load: load, points: points, layout: .medium))
                card(MemoryCardContent(use: use, points: points, layout: .medium))
                card(NetworkCardContent(rate: rate, points: points, layout: .medium))
            }
        }
        let view = VStack(spacing: 0) {
            row(long: false)
            row(long: true)
        }
        .background(Color.white)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 3 * width, height: 2 * height),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = NSHostingView(rootView: view)
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(300))
        let host = try #require(window.contentView)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / host.bounds.width

        func color(_ x: CGFloat, _ y: CGFloat) -> [CGFloat] {
            guard let color = rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB) else { return [] }
            return [color.redComponent, color.greenComponent, color.blueComponent]
        }
        var starts: [CGFloat] = []
        for line in 0 ..< 2 {
            for index in 0 ..< 3 {
                let left = CGFloat(index) * width, top = CGFloat(line) * height
                let fill = color(left + width / 2, top + 4)
                // 17 pt above the bottom edge: in the chart, under the text.
                let y = top + height - 17
                let start = stride(from: left + 4, to: left + width - 4, by: 1 / scale).first { x in
                    zip(color(x, y), fill).map { abs($0 - $1) }.reduce(0, +) > 0.06
                }
                try starts.append(#require(start) - left)
            }
        }
        let first = try #require(starts.first)
        #expect(starts.allSatisfy { abs($0 - first) <= 1 }, "chart starts: \(starts)")
    }

    /// The charts of a large CPU and a large Memory card side by side start
    /// at one height (UI review 1291: the top line of the Memory chart was
    /// 1.5 pt lower). The test draws the two cards in a window and finds the
    /// top gridline of each chart: the first row under the title whose ink
    /// is across most of the card.
    @Test
    func the_large_charts_start_at_one_height() async throws {
        let points = (0 ..< 60).map { SystemChart.Point(id: $0, age: Double($0 * 2 - 120), value: 40 + Double($0 % 20)) }
        let side = ProjectScreenGrid.length(CardSize.large.span.columns)
        let height = ProjectScreenGrid.height(CardSize.large.span.rows)
        func card(_ content: some View) -> some View {
            SystemCardBox(title: "Card", symbol: "cpu", isRemote: false, layout: .medium, accessibilityLabel: "") { content }
                .frame(width: side, height: height)
        }
        let load = CPUReader.Load(usage: 0.06, cores: 10)
        let view = HStack(spacing: 0) {
            card(CPUCardContent(load: load, points: points, layout: .large))
            card(MemoryCardContent(use: Self.use, points: points, layout: .large))
        }
        .background(Color.white)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 2 * side, height: height),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = NSHostingView(rootView: view)
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(300))
        let host = try #require(window.contentView)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / host.bounds.width

        func color(_ x: CGFloat, _ y: CGFloat) -> [CGFloat] {
            guard let color = rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB) else { return [] }
            return [color.redComponent, color.greenComponent, color.blueComponent]
        }
        var tops: [CGFloat] = []
        for index in 0 ..< 2 {
            let left = CGFloat(index) * side
            let fill = color(left + side / 2, 4)
            let xs = Array(stride(from: left + 8, to: left + side - 8, by: 1 / scale))
            let top = stride(from: 32, to: height - 6, by: 1 / scale).first { y in
                let ink = xs.count { x in zip(color(x, y), fill).map { abs($0 - $1) }.reduce(0, +) > 0.03 }
                return CGFloat(ink) > CGFloat(xs.count) * 0.6
            }
            try tops.append(#require(top))
        }
        #expect(abs(tops[0] - tops[1]) < 0.5, "chart tops: \(tops)")
    }

    /// The header of a large card is high enough for its line in Korean and
    /// Chinese, whose glyphs come from another font: a line that needs more
    /// height would go into the chart.
    @Test(arguments: ["/ 16 GB", "부하 1.10 1.20 1.30", "共 16 GB", "负载 1.10 1.20 1.30", "of 16 GB"])
    func the_large_header_holds_a_line_in_each_language(line: String) {
        let text = VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: "8.38 GB").font(.system(size: 26, weight: .semibold))
            Text(verbatim: line).font(.callout)
        }
        let needed = NSHostingView(rootView: text).fittingSize.height
        #expect(needed <= SystemLargeHeader.height + 0.5, "needed \(needed), header \(SystemLargeHeader.height)")
    }

    /// The text of the small CPU, Memory and Network cards starts at one
    /// height (UI review 1199): the first line of the Network card is a
    /// smaller font than the number of the others, with less space above
    /// its capitals. The test draws the cards in a window and finds the
    /// first row of ink under the title of each card.
    @Test
    func the_text_of_the_small_cards_starts_at_one_height() async throws {
        try await expectTextTopsAgree(.small)
    }

    /// The text of the three medium cards starts at one height (UI review
    /// 1215): centered in its card, the CPU number was 10 pt lower than the
    /// Memory number, because the CPU text has fewer lines. The same
    /// measure as for the small cards, under the title, in the text column.
    @Test
    func the_text_of_the_medium_cards_starts_at_one_height() async throws {
        try await expectTextTopsAgree(.medium)
    }

    /// The three small cards have one chart each, at one place and one
    /// size (UI review 1229: only Memory had a chart). The test finds the
    /// lowest row of each chart's fill, and the top of the chart's frame is
    /// that row less `SystemChart.smallHeight`. The gauge of the Disk card
    /// ends at that row too.
    @Test
    func the_small_cards_have_charts_at_one_place() async throws {
        let bottoms = try await Self.inkRows(.small, threshold: 0.08, fromBottom: true)
        let first = try #require(bottoms.first)
        #expect(bottoms.count == 4 && bottoms.allSatisfy { abs($0 - first) <= 1 }, "chart bottoms: \(bottoms)")
    }

    private func expectTextTopsAgree(_ layout: SystemCardLayout) async throws {
        let tops = try await Self.inkRows(layout, threshold: 0.3, fromBottom: false)
        let first = try #require(tops.first)
        #expect(tops.allSatisfy { abs($0 - first) <= 1 }, "text tops: \(tops)")
    }

    /// The first row of ink of each of the four cards of `layout`, under
    /// the title (32 pt) and in the text column: from the top, or from the
    /// bottom edge up.
    private static func inkRows(_ layout: SystemCardLayout, threshold: CGFloat, fromBottom: Bool) async throws -> [CGFloat] {
        let points = (0 ..< 60).map { SystemChart.Point(id: $0, age: Double($0 * 2 - 120), value: 40 + Double($0 % 20)) }
        let size: CardSize = layout == .small ? .small : .medium
        let side = ProjectScreenGrid.length(size.span.columns)
        let height = ProjectScreenGrid.height(size.span.rows)
        func card(_ content: some View) -> some View {
            SystemCardBox(title: "Card", symbol: "cpu", isRemote: false, layout: .medium, accessibilityLabel: "") { content }
                .frame(width: side, height: height)
        }
        let view = HStack(spacing: 0) {
            card(CPUCardContent(load: CPUReader.Load(usage: 0.06, cores: 10), points: points, layout: layout))
            card(MemoryCardContent(use: Self.use, points: points, layout: layout))
            card(NetworkCardContent(rate: NetworkReader.Rate(received: 602_000, sent: 12000), points: points, layout: layout))
            card(DiskCardContent(state: .space(Self.space), layout: layout))
        }
        .background(Color.white)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 4 * side, height: height),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = NSHostingView(rootView: view)
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(300))
        let host = try #require(window.contentView)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / host.bounds.width

        func color(_ x: CGFloat, _ y: CGFloat) -> [CGFloat] {
            guard let color = rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB) else { return [] }
            return [color.redComponent, color.greenComponent, color.blueComponent]
        }
        var tops: [CGFloat] = []
        for index in 0 ..< 4 {
            let left = CGFloat(index) * side
            let fill = color(left + side / 2, 4)
            let ys = Array(stride(from: 32, to: height - 6, by: 1 / scale))
            let top = (fromBottom ? ys.reversed() : ys).first { y in
                stride(from: left + 8, to: left + min(side / 2, 15 + SystemChart.textColumn), by: 1 / scale).contains { x in
                    zip(color(x, y), fill).map { abs($0 - $1) }.reduce(0, +) > threshold
                }
            }
            try tops.append(#require(top))
        }
        return tops
    }
}

/// A window of a 1x screen, as a CI runner has.
private final class OneTimesWindow: NSWindow {
    override var backingScaleFactor: CGFloat { 1 }
}
