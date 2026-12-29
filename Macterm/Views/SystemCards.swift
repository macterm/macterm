import Charts
import SwiftUI

// The CPU, Memory and Network cards of the project screen (design 021 §1
// and §4, issue 1075). They show this Mac, also in a remote project, where
// the title says "This Mac". Each card reads a shared sampler of
// `SystemSamplers` while its window's gate is open (`CardRunGate`), so a
// card that nobody can see reads nothing. A chart draws the sampler's
// 2-minute history (`SampleHistory`): a pause is a gap in the line, and a
// reading with no value yet draws nothing, never 0.

/// The texts of the system cards. Pure, so that tests check them.
enum SystemCardText {
    /// The text in place of a value that the sampler does not have yet.
    static let noValue = "—"

    /// A system card in a remote project shows this Mac, not the host.
    static var thisMac: String {
        String(localized: "This Mac", comment: "A system card in a remote project: it shows this Mac, not the host")
    }

    static func percent(_ fraction: Double) -> String {
        fraction.formatted(.percent.precision(.fractionLength(0)))
    }

    static func cores(_ count: Int) -> String {
        String(localized: "Cores: \(count)", comment: "CPU card: the number of CPU cores of this Mac")
    }

    /// The load average of 1, 5 and 15 minutes, or nil without the three.
    static func loadAverage(_ values: [Double]) -> String? {
        guard values.count == 3 else { return nil }
        let text = values.map { $0.formatted(.number.precision(.fractionLength(2))) }
        return String(
            localized: "Load \(text[0]) \(text[1]) \(text[2])",
            comment: "CPU card: the load average of the last 1, 5 and 15 minutes"
        )
    }

    static func bytes(_ count: UInt64) -> String {
        Int64(clamping: count).formatted(.byteCount(style: .memory))
    }

    /// A rate in kB/s or more: an idle network is "0 kB/s", not
    /// "Zero kB/s" or "0 bytes/s". The byte count style ignores its allowed
    /// units under 1 kB, so a rate under 1 kB/s is a measurement in kB.
    static func rate(_ bytesPerSecond: Double) -> String {
        let value = bytesPerSecond.isFinite ? max(bytesPerSecond, 0).rounded() : 0
        let bytes = value < 1000
            ? Measurement(value: value / 1000, unit: UnitInformationStorage.kilobytes).formatted(
                .measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0)))
            )
            : Int64(clamping: Int(value)).formatted(.byteCount(style: .decimal))
        return String(localized: "\(bytes)/s", comment: "Network card: a rate in bytes each second, for example 3.2 MB/s")
    }

    static func ofTotal(_ total: UInt64) -> String {
        String(localized: "of \(bytes(total))", comment: "Memory card: under the used memory, for example of 32 GB")
    }

    static func pressureName(_ pressure: MemoryReader.Pressure?) -> String {
        switch pressure {
        case .normal: String(localized: "Normal", comment: "Memory card: the memory pressure is normal")
        case .warning: String(
                localized: "memoryCard.pressure.warning",
                defaultValue: "Warning",
                comment: "Memory card: the memory pressure is at the warning level"
            )
        case .critical: String(localized: "Critical", comment: "Memory card: the memory pressure is critical")
        case nil: String(localized: "Unknown", comment: "Memory card: the memory pressure is not known")
        }
    }

    static func pressure(_ pressure: MemoryReader.Pressure?) -> String {
        String(localized: "Pressure: \(pressureName(pressure))", comment: "Memory card: the memory pressure")
    }

    static func cpuLabel(_ load: CPUReader.Load?) -> String {
        guard let load else { return String(
            localized: "CPU, no value yet",
            comment: "CPU card: the accessibility label before the first value"
        ) }
        return String(localized: "CPU, \(percent(load.usage))", comment: "CPU card: the accessibility label, for example CPU, 23%")
    }

    static func memoryLabel(_ use: MemoryReader.Use?) -> String {
        guard let use else {
            return String(localized: "Memory, no value yet", comment: "Memory card: the accessibility label before the first value")
        }
        return String(
            localized: "Memory, \(bytes(use.used)) used of \(bytes(use.total)), pressure \(pressureName(use.pressure))",
            comment: "Memory card: the accessibility label"
        )
    }

    static func networkLabel(_ rate: NetworkReader.Rate?) -> String {
        guard let rate else {
            return String(localized: "Network, no value yet", comment: "Network card: the accessibility label before the first value")
        }
        return String(
            localized: "Network, \(self.rate(rate.received)) down, \(self.rate(rate.sent)) up",
            comment: "Network card: the accessibility label"
        )
    }

    /// The text value of a chart: its lowest and highest value of the last
    /// two minutes, so that a chart is not only a picture.
    /// The text value of the Network chart: the down line and the up line.
    static func networkChartValue(down: [SystemChart.Point], up: [SystemChart.Point]) -> String {
        String(
            localized: "Down: \(chartValue(down, format: rate)). Up: \(chartValue(up, format: rate)).",
            comment: "Network card: the text value of the chart, with a line for the rate down and one for the rate up"
        )
    }

    static func chartValue(_ points: [SystemChart.Point], format: (Double) -> String) -> String {
        guard let low = points.map(\.value).min(), let high = points.map(\.value).max() else {
            return String(localized: "No values yet", comment: "A chart of a system card with no value")
        }
        return String(
            localized: "Last 2 minutes: lowest \(format(low)), highest \(format(high))",
            comment: "The text value of the chart of a system card"
        )
    }
}

/// The 2-minute line of a system card.
enum SystemChart {
    /// One point: its age in seconds (0 is now, -120 two minutes ago), its
    /// value, and its run. A gap starts a new run, so that the chart draws
    /// one line for each run and never a line across the gap.
    struct Point: Identifiable, Equatable {
        let id: Int
        let age: Double
        let value: Double
        let run: Int
        /// The line of the point, when a chart has two (Network: down, up).
        var line = 0

        var series: String { "\(line)-\(run)" }
    }

    static let span: ClosedRange<Double> = -120 ... 0
    /// The names of the plotted values. The charts ignore them for
    /// accessibility (each chart has its own label and value), so they are
    /// not text that a user reads, and stay out of the catalog.
    enum Plot {
        static let time = "Time"
        static let value = "Value"
        static let run = "Run"
        static let kind = "Kind"
    }

    /// The space between the text of a medium card and its chart (Ethan,
    /// UI review 1176: the 12 pt before was too small).
    static let textGap: CGFloat = 20
    /// The width of the text of a medium card: the widest text that a card
    /// shows, "Pressure: Unknown" in English. With a fixed column the three
    /// charts have one width, and a chart does not move when its number
    /// gets longer (UI review 1182).
    static let textColumn: CGFloat = 110
    /// The least height of the chart of a small or medium card. The chart
    /// takes the rest of the card's body, so that it ends as far from the
    /// bottom edge as from the side (UI review 1176).
    static let smallMinHeight: CGFloat = 30
    /// The height of the chart of a small card: the same for the three
    /// cards, at the bottom of the body, so that their charts are at one
    /// place and one size (UI review 1229: only Memory had a chart). The
    /// least height, because the CPU and Network cards have two lines of
    /// text over it.
    static let smallHeight: CGFloat = smallMinHeight
    /// The least height of the chart of a large card. The chart takes the
    /// rest of the card, so that no strip stays empty (UI review 1124).
    static let largeMinHeight: CGFloat = 80

    /// The y axis of a chart of 0 to 100: 0, 50 and 100 only (UI review
    /// 1169). No label goes out of the chart: the 0 is above its gridline,
    /// the 100 under its gridline, and the 50 on its gridline, so that the
    /// three labels are evenly spaced. The default labels went past the
    /// bottom of the plot, near the edge of the card (UI review 1151).
    static var percentAxis: some AxisContent {
        AxisMarks(values: [0.0, 50.0, 100.0]) { value in
            AxisGridLine()
            AxisValueLabel(anchor: percentLabelAnchor(value.as(Double.self)))
        }
    }

    /// Where a label of `percentAxis` goes against the point of its value
    /// on the trailing edge of the plot.
    static func percentLabelAnchor(_ value: Double?) -> UnitPoint {
        switch value {
        case 0: .bottomLeading
        case 100: .topLeading
        default: .leading
        }
    }

    /// The points of `history` at `now`. `value` gives nil for a sample
    /// that has no value for this line, and that is a gap too.
    static func points<Value>(
        _ history: SampleHistory<Value>,
        at now: ContinuousClock.Instant,
        line: Int = 0,
        value: (Value) -> Double?
    ) -> [Point] {
        var points: [Point] = []
        var run = 0
        for segment in history.segments {
            for sample in segment {
                guard let number = value(sample.value) else {
                    run += 1
                    continue
                }
                let age = -Double((now - sample.time).components.seconds)
                    - Double((now - sample.time).components.attoseconds) / 1e18
                points.append(Point(id: points.count + line * 1000, age: age, value: number, run: run, line: line))
            }
            run += 1
        }
        return points
    }
}

/// A 2-minute line in the accent color, with a light area under it. A
/// second line (`Point.line` 1) is in the secondary color, or in its color
/// of `lineColors`, and has no area: the two light areas mixed where they
/// overlap, and the area under the orange up line of the Network card was
/// gray (Ethan, UI review 1265).
struct SystemLineChart: View {
    let points: [SystemChart.Point]
    var yDomain: ClosedRange<Double>?
    var showsAxis = false
    /// The color of each line, when a chart has more than one and they need
    /// a key (Network). Nil: the accent color for one line.
    var lineColors: [Color]?
    let accessibilityLabel: String
    let accessibilityValue: String

    var body: some View {
        Chart(points) { point in
            if point.line == 0 {
                AreaMark(
                    x: .value(SystemChart.Plot.time, point.age),
                    y: .value(SystemChart.Plot.value, point.value),
                    series: .value(SystemChart.Plot.run, point.series),
                    stacking: .unstacked
                )
                .foregroundStyle(style(point).opacity(0.2))
            }
            LineMark(
                x: .value(SystemChart.Plot.time, point.age),
                y: .value(SystemChart.Plot.value, point.value),
                series: .value(SystemChart.Plot.run, point.series)
            )
            .foregroundStyle(style(point))
            .lineStyle(StrokeStyle(lineWidth: 1.5))
        }
        .chartXScale(domain: SystemChart.span)
        .chartYScale(domain: yDomain ?? 0 ... max(points.map(\.value).max() ?? 1, 1))
        .chartXAxis(.hidden)
        .chartYAxis { SystemChart.percentAxis }
        .chartYAxis(showsAxis ? .automatic : .hidden)
        .chartLegend(.hidden)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: accessibilityLabel))
        .accessibilityValue(Text(verbatim: accessibilityValue))
    }

    private func style(_ point: SystemChart.Point) -> AnyShapeStyle {
        if let lineColors, lineColors.indices.contains(point.line) { return AnyShapeStyle(lineColors[point.line]) }
        return point.line == 0 ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color(nsColor: .secondaryLabelColor))
    }
}

/// The box of a system card: the look of an extension card (a `GroupBox`
/// with its title inside, `ExtensionCardMetrics`), with the reading's
/// symbol and name. In a remote project the title says "This Mac", because
/// the card shows this Mac and not the host.
struct SystemCardBox<Content: View>: View {
    let title: String
    let symbol: String
    let isRemote: Bool
    let layout: SystemCardLayout
    let accessibilityLabel: String
    @ViewBuilder let content: Content

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: ExtensionCardMetrics.titleGap) {
                titleLine
                    .foregroundStyle(.secondary)
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            // The full inset at the bottom too: an extension card's padding
            // leaves half the gap there for the space under its last row,
            // and a chart has no such space (UI review 1169).
            .padding(ExtensionCardMetrics.inset)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: accessibilityLabel))
    }

    /// The title. In a small card, the symbol of a Mac always stands for
    /// "This Mac". The words fit beside a short name in some languages, and
    /// then one card of a row had the words and the others the symbol (UI
    /// review 1338).
    @ViewBuilder
    var titleLine: some View {
        if layout == .small {
            titleLine(thisMac: false)
        } else {
            ViewThatFits(in: .horizontal) {
                titleLine(thisMac: true)
                titleLine(thisMac: false)
            }
        }
    }

    /// The title line with the words or the symbol for "This Mac".
    func titleLine(thisMac: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .cardTitleIcon()
            Text(verbatim: title)
                .lineLimit(1)
                .fixedSize()
                // Not a `Spacer`: it adds the spacing of the stack one more
                // time, and a small card has no room for that.
                .frame(maxWidth: .infinity, alignment: .leading)
            if isRemote {
                if thisMac {
                    Text(verbatim: SystemCardText.thisMac)
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                } else {
                    Image(systemName: "desktopcomputer")
                        .foregroundStyle(.tertiary)
                        .appKitHelp(verbatim: SystemCardText.thisMac)
                        .accessibilityLabel(Text(verbatim: SystemCardText.thisMac))
                }
            }
        }
    }
}

/// The large number of a system card.
struct SystemCardNumber: View {
    let text: String?

    static let size: CGFloat = 26
    static let weight: Font.Weight = .semibold

    /// The space above the capitals of a line of `font`: a smaller font has
    /// less of it, so its text starts higher in a card.
    static func capTop(of font: NSFont) -> CGFloat {
        font.ascender - font.capHeight
    }

    /// How much lower the first line of the Network card goes in a small
    /// card, so that its capitals start where the number of the CPU and
    /// Memory cards starts (UI review 1199). It is the difference between
    /// the metrics of the two fonts, so it follows a change of either.
    static var networkTopInset: CGFloat {
        let number = NSFont.systemFont(ofSize: size, weight: .semibold)
        let rate = NSFont.preferredFont(forTextStyle: .body)
        return max(capTop(of: number) - capTop(of: rate), 0)
    }

    var body: some View {
        Text(verbatim: text ?? SystemCardText.noValue)
            .font(.system(size: Self.size, weight: Self.weight))
            .monospacedDigit()
            .foregroundStyle(text == nil ? .tertiary : .primary)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
}

/// The text over the chart of a large CPU or Memory card: the number, one
/// line under it, and an optional text at the trailing edge. It has a fixed
/// height, from the metrics of its two fonts, so that the charts of the two
/// cards side by side start at one height (UI review 1291: the Memory chart
/// was 1.5 pt lower, because its header was a different stack with a
/// different gap). A line in another script does not move the chart.
struct SystemLargeHeader<Trailing: View>: View {
    let number: String?
    let line: String?
    @ViewBuilder let trailing: Trailing

    /// The space between the header and the chart.
    static var gap: CGFloat { 6 }

    /// The height of the number, a gap of 2 pt and one line of callout.
    static var height: CGFloat {
        let layout = NSLayoutManager()
        let number = NSFont.systemFont(ofSize: SystemCardNumber.size, weight: .semibold)
        let callout = NSFont.preferredFont(forTextStyle: .callout)
        return ceil(layout.defaultLineHeight(for: number)) + 2 + ceil(layout.defaultLineHeight(for: callout))
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                SystemCardNumber(text: number)
                if let line {
                    Text(verbatim: line)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .frame(height: Self.height, alignment: .top)
    }
}

/// The layout of a card of `size`. Stacked at the full width, a small card
/// shows what a medium one does, as the other cards.
enum SystemCardLayout: Equatable {
    case small
    case medium
    case large

    init(size: CardSize, onLattice: Bool) {
        switch size {
        case .small: self = onLattice ? .small : .medium
        case .medium,
             .wide: self = .medium
        case .large: self = .large
        }
    }
}

// MARK: - CPU

/// The CPU card: the load of all cores. Small: the load and the cores.
/// Medium: the load, the load average of 1 minute and a 2-minute line.
/// Large: the three load averages and the line with an axis, which fills
/// the rest of the card. It has no list of processes (Ethan, UI review
/// 1124), so no card reads the processes of the Mac.
struct CPUCard: View {
    let project: Project
    let size: CardSize
    let onLattice: Bool

    var body: some View {
        let samplers = SystemSamplers.shared
        let layout = SystemCardLayout(size: size, onLattice: onLattice)
        let load = samplers.cpu.latest
        SystemCardBox(
            title: CardNames.title(of: CardOffer.cpu.id, extensionCard: nil),
            symbol: "cpu",
            isRemote: project.isRemote,
            layout: layout,
            accessibilityLabel: SystemCardText.cpuLabel(load)
        ) {
            CPUCardContent(
                load: load,
                points: SystemChart.points(samplers.cpu.history, at: .now) { $0.usage * 100 },
                layout: layout
            )
        }
        .sampling(samplers.cpu)
    }
}

struct CPUCardContent: View {
    let load: CPUReader.Load?
    let points: [SystemChart.Point]
    let layout: SystemCardLayout

    var body: some View {
        switch layout {
        case .small:
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    number
                    if let load { secondary(SystemCardText.cores(load.cores)) }
                }
                chart(axis: false).smallChart()
            }
        case .medium:
            HStack(alignment: .center, spacing: SystemChart.textGap) {
                VStack(alignment: .leading, spacing: 2) {
                    number
                    if let average = load?.loadAverage.first {
                        secondary(String(
                            localized: "Load \(average.formatted(.number.precision(.fractionLength(2))))",
                            comment: "CPU card: the load average of the last minute"
                        ))
                    }
                }
                .mediumTextColumn()
                chart(axis: false)
                    .frame(minHeight: SystemChart.smallMinHeight, idealHeight: SystemChart.smallMinHeight, maxHeight: .infinity)
            }
        case .large:
            VStack(alignment: .leading, spacing: SystemLargeHeader<EmptyView>.gap) {
                SystemLargeHeader(
                    number: load.map { SystemCardText.percent($0.usage) },
                    line: load.flatMap { SystemCardText.loadAverage($0.loadAverage) }
                ) { EmptyView() }
                chart(axis: true)
                    .frame(minHeight: SystemChart.largeMinHeight, idealHeight: SystemChart.largeMinHeight, maxHeight: .infinity)
            }
        }
    }

    private var number: some View {
        SystemCardNumber(text: load.map { SystemCardText.percent($0.usage) })
    }

    private func secondary(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    private func chart(axis: Bool) -> some View {
        SystemLineChart(
            points: points,
            yDomain: 0 ... 100,
            showsAxis: axis,
            accessibilityLabel: String(localized: "CPU load", comment: "CPU card: the accessibility label of the chart"),
            accessibilityValue: SystemCardText.chartValue(points) { SystemCardText.percent($0 / 100) }
        )
    }
}

// MARK: - Memory

/// The Memory card. Small: the used memory over a plain 2-minute chart of
/// the used memory, as the CPU card has. Medium: the used memory, the total
/// and the pressure beside that chart (Ethan, UI reviews 1182 and 1199: no
/// stacked chart in these sizes). Large: the used memory, the total and the
/// pressure over one stacked area chart of app, wired and compressed memory
/// in percent of the total, so that its top edge is the used memory (Ethan,
/// UI review 1124), with its legend and an axis, which fills the rest of
/// the card.
struct MemoryCard: View {
    let project: Project
    let size: CardSize
    let onLattice: Bool

    var body: some View {
        let sampler = SystemSamplers.shared.memory
        let use = sampler.latest
        let layout = SystemCardLayout(size: size, onLattice: onLattice)
        SystemCardBox(
            title: CardNames.title(of: CardOffer.memory.id, extensionCard: nil),
            symbol: "memorychip",
            isRemote: project.isRemote,
            layout: layout,
            accessibilityLabel: SystemCardText.memoryLabel(use)
        ) {
            MemoryCardContent(
                use: use,
                parts: MemoryCardContent.partPoints(sampler.history, at: .now),
                usedPercent: SystemChart.points(sampler.history, at: .now) { MemoryCardContent.usedPercent($0) },
                layout: layout
            )
        }
        .sampling(sampler)
    }
}

struct MemoryCardContent: View {
    let use: MemoryReader.Use?
    /// The points of the chart: one line for each part (`Point.line` is the
    /// index in `parts`), which the chart stacks.
    let parts: [SystemChart.Point]
    /// The used memory in percent, for the chart's text value.
    let usedPercent: [SystemChart.Point]
    let layout: SystemCardLayout

    /// The used memory in percent of the total, on a scale of 0 to 100: the
    /// top edge of the stacked chart.
    static func usedPercent(_ use: MemoryReader.Use) -> Double? {
        guard use.total > 0 else { return nil }
        return min(Double(use.used) / Double(use.total), 1) * 100
    }

    /// The part at `index` (`partBytes`) in percent of the total. The three
    /// parts of a sample have one sum, the used memory, which is at most 100.
    static func partPercent(_ use: MemoryReader.Use, at index: Int) -> Double? {
        guard use.total > 0 else { return nil }
        let parts = partBytes(use)
        let scale = 100 / Double(max(use.total, use.used))
        return Double(parts[index]) * scale
    }

    /// The bytes of the parts, in the order of the stack: app at the bottom,
    /// then wired, then compressed.
    static func partBytes(_ use: MemoryReader.Use) -> [UInt64] {
        [use.app, use.wired, use.compressed]
    }

    /// The names of the parts, as Activity Monitor names them, in the order
    /// of `partBytes`.
    static var partNames: [String] {
        [
            String(localized: "App", comment: "Memory card: the memory of apps, as in Activity Monitor"),
            String(localized: "Wired", comment: "Memory card: the wired memory, as in Activity Monitor"),
            String(localized: "Compressed", comment: "Memory card: the compressed memory, as in Activity Monitor"),
        ]
    }

    /// The points of the stacked chart: each part of each sample of
    /// `history`, with the part's index as its line. A sample with no value
    /// is a gap in each part, and a pause is a gap in each part too.
    static func partPoints(_ history: SampleHistory<MemoryReader.Use>, at now: ContinuousClock.Instant) -> [SystemChart.Point] {
        (0 ..< 3).flatMap { index in
            SystemChart.points(history, at: now, line: index) { partPercent($0, at: index) }
        }
    }

    var body: some View {
        switch layout {
        case .small:
            // The total under the number, as the second line of the small
            // CPU and Network cards: with the number alone, an empty band
            // was between it and the chart (UI reviews 1265 and 1281).
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    SystemCardNumber(text: use.map { SystemCardText.bytes($0.used) })
                    if let use { secondary(SystemCardText.ofTotal(use.total)) }
                }
                usedChart.smallChart()
            }
        case .medium:
            HStack(alignment: .center, spacing: SystemChart.textGap) {
                VStack(alignment: .leading, spacing: 2) {
                    SystemCardNumber(text: use.map { SystemCardText.bytes($0.used) })
                    if let use {
                        secondary(SystemCardText.ofTotal(use.total))
                        secondary(SystemCardText.pressure(use.pressure))
                    }
                }
                .mediumTextColumn()
                usedChart
                    .frame(minHeight: SystemChart.smallMinHeight, idealHeight: SystemChart.smallMinHeight, maxHeight: .infinity)
            }
        case .large:
            VStack(alignment: .leading, spacing: SystemLargeHeader<EmptyView>.gap) {
                SystemLargeHeader(
                    number: use.map { SystemCardText.bytes($0.used) },
                    line: use.map { SystemCardText.ofTotal($0.total) }
                ) {
                    if let use { secondary(SystemCardText.pressure(use.pressure)) }
                }
                MemoryStackChart(parts: parts, usedPercent: usedPercent)
                    .frame(minHeight: SystemChart.largeMinHeight, idealHeight: SystemChart.largeMinHeight, maxHeight: .infinity)
            }
        }
    }

    private func secondary(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    /// The plain chart of the used memory of a small and a medium card, as
    /// the CPU card has (Ethan, UI reviews 1182 and 1199).
    private var usedChart: some View {
        SystemLineChart(
            points: usedPercent,
            yDomain: 0 ... 100,
            accessibilityLabel: String(
                localized: "Memory used",
                comment: "Memory card: the accessibility label of the chart of the used memory"
            ),
            accessibilityValue: SystemCardText.chartValue(usedPercent) { SystemCardText.percent($0 / 100) }
        )
    }
}

/// The stacked area chart of the Large Memory card, with its axis and
/// legend: Swift Charts' own stacking of
/// one `AreaMark` for each part, on a scale of 0 to 100. Each part of each
/// run is its own series, so no area crosses a gap. The colors are fixed
/// system colors, the identity of each part (root `AGENTS.md`).
struct MemoryStackChart: View {
    let parts: [SystemChart.Point]
    let usedPercent: [SystemChart.Point]

    static let colors = [Color(nsColor: .systemBlue), Color(nsColor: .systemGreen), Color(nsColor: .systemOrange)]

    var body: some View {
        let names = MemoryCardContent.partNames
        Chart(parts) { point in
            AreaMark(
                x: .value(SystemChart.Plot.time, point.age),
                y: .value(SystemChart.Plot.value, point.value),
                series: .value(SystemChart.Plot.run, point.series),
                stacking: .standard
            )
            .foregroundStyle(by: .value(SystemChart.Plot.kind, names[point.line]))
        }
        .chartForegroundStyleScale(domain: names, range: Self.colors)
        .chartXScale(domain: SystemChart.span)
        .chartYScale(domain: 0 ... 100)
        .chartXAxis(.hidden)
        .chartYAxis { SystemChart.percentAxis }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: String(
            localized: "Memory used",
            comment: "Memory card: the accessibility label of the chart of the used memory"
        )))
        .accessibilityValue(Text(verbatim: SystemCardText.chartValue(usedPercent) { SystemCardText.percent($0 / 100) }))
        .chartLegend(position: .bottom, alignment: .leading, spacing: 4)
    }
}

// MARK: - Network

/// The Network card: the rate down and up of the hardware interfaces, each
/// byte one time (`NetworkReader`). Small: the two rates. Medium: the two rates and a 2-minute
/// line of each.
struct NetworkCard: View {
    let project: Project
    let size: CardSize
    let onLattice: Bool

    var body: some View {
        let sampler = SystemSamplers.shared.network
        let rate = sampler.latest
        let layout = SystemCardLayout(size: size, onLattice: onLattice)
        SystemCardBox(
            title: CardNames.title(of: CardOffer.network.id, extensionCard: nil),
            symbol: "network",
            isRemote: project.isRemote,
            layout: layout,
            accessibilityLabel: SystemCardText.networkLabel(rate)
        ) {
            NetworkCardContent(
                rate: rate,
                points: SystemChart.points(sampler.history, at: .now) { $0.received }
                    + SystemChart.points(sampler.history, at: .now, line: 1) { $0.sent },
                layout: layout
            )
        }
        .sampling(sampler)
    }
}

struct NetworkCardContent: View {
    /// The colors of the down and the up line, which the arrows beside the
    /// rates also have, so that the arrows are the key of the chart (UI
    /// review 1229). They are fixed system colors, the same in every theme:
    /// with the accent color, the Graphite accent and the gray of a
    /// secondary line could not be told apart.
    static let downColor = Color(nsColor: .systemBlue)
    static let upColor = Color(nsColor: .systemOrange)

    /// The font of both rates (Ethan, UI review 1235: the two lines had
    /// different sizes and styles). Down and up are equal values, so neither
    /// is the main number, and only the color of the arrow tells the lines
    /// apart. The text is regular and in the secondary color, as the second
    /// line of the CPU and Memory cards (Ethan, UI review 1265: "not bold
    /// and gray"). A long rate ("987.6 MB/s") fits the width of a small
    /// card (`SystemCardsTests`).
    static let rateFont = Font.body

    let rate: NetworkReader.Rate?
    let points: [SystemChart.Point]
    let layout: SystemCardLayout

    var body: some View {
        switch layout {
        case .small:
            VStack(alignment: .leading, spacing: 0) {
                rates
                    .padding(.top, SystemCardNumber.networkTopInset)
                chart.smallChart()
            }
        case .medium,
             .large:
            HStack(alignment: .center, spacing: SystemChart.textGap) {
                if layout == .medium {
                    rates
                        .padding(.top, SystemCardNumber.networkTopInset)
                        .mediumTextColumn()
                } else {
                    rates
                        .frame(width: SystemChart.textColumn, alignment: .leading)
                }
                chart
                    .frame(minHeight: SystemChart.smallMinHeight, idealHeight: SystemChart.smallMinHeight, maxHeight: .infinity)
            }
        }
    }

    private var chart: some View {
        SystemLineChart(
            points: points,
            lineColors: [Self.downColor, Self.upColor],
            accessibilityLabel: String(localized: "Network rate", comment: "Network card: the accessibility label of the chart"),
            accessibilityValue: SystemCardText.networkChartValue(
                down: points.filter { $0.line == 0 },
                up: points.filter { $0.line == 1 }
            )
        )
    }

    private var rates: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                Text(verbatim: rate.map { SystemCardText.rate($0.received) } ?? SystemCardText.noValue)
            } icon: {
                Image(systemName: "arrow.down")
                    .foregroundStyle(Self.downColor)
            }
            Label {
                Text(verbatim: rate.map { SystemCardText.rate($0.sent) } ?? SystemCardText.noValue)
            } icon: {
                Image(systemName: "arrow.up")
                    .foregroundStyle(Self.upColor)
            }
        }
        .font(Self.rateFont)
        // The arrows have their own colors, which win over this one.
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .lineLimit(1)
    }
}

extension View {
    /// The chart of a small card: `SystemChart.smallHeight` high, at the
    /// bottom of the body, under the text. The text is laid out first (a
    /// lower layout priority for the chart): else the stack gave the
    /// chart's flexible frame its space first, and the CPU text went 2 pt
    /// up.
    func smallChart() -> some View {
        frame(height: SystemChart.smallHeight)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .layoutPriority(-1)
    }

    /// The text column of a medium card: `SystemChart.textColumn` wide, at
    /// the top of the body, so that the text of the three medium cards
    /// starts at one height, the same distance under the title as in a
    /// small card (UI review 1215: centered, the CPU number was 10 pt lower
    /// than the Memory number).
    func mediumTextColumn() -> some View {
        frame(width: SystemChart.textColumn, alignment: .leading)
            .frame(maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - Sampling

extension View {
    /// Makes this card a user of `sampler` while it shows, with its
    /// window's gate (`CardRunGate`).
    func sampling(_ sampler: SystemSampler<some SystemReader>) -> some View {
        modifier(SamplingModifier(sampler: sampler))
    }
}

extension SystemSampler {
    /// Makes a card a user while its task runs, with its window's gate. A
    /// card with no window (the gallery's sheet) has the app's state only.
    func use(appState: AppState, windowState: WindowState?) async {
        await use {
            guard let windowState else { return NSApp.isActive }
            return CardRunGate.isOpen(appState.windowRegistry.nsWindow(for: windowState))
        }
    }
}

private struct SamplingModifier<Reader: SystemReader>: ViewModifier {
    let sampler: SystemSampler<Reader>

    @Environment(AppState.self)
    private var appState
    @Environment(WindowState.self)
    private var windowState: WindowState?

    func body(content: Content) -> some View {
        content.task {
            await sampler.use(appState: appState, windowState: windowState)
        }
    }
}
