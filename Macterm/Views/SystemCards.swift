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

    /// A percent of one core: a process on two busy cores is 200%.
    static func corePercent(_ percent: Double) -> String {
        (percent / 100).formatted(.percent.precision(.fractionLength(0)))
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
        static let bytes = "Bytes"
        static let kind = "Kind"
        static let bar = "Bar"
    }

    /// The height of the line of a medium card, which fits the card's body.
    static let mediumHeight: CGFloat = 76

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
/// second line (`Point.line` 1) is in the secondary color.
struct SystemLineChart: View {
    let points: [SystemChart.Point]
    var yDomain: ClosedRange<Double>?
    var showsAxis = false
    let accessibilityLabel: String
    let accessibilityValue: String

    var body: some View {
        Chart(points) { point in
            AreaMark(
                x: .value(SystemChart.Plot.time, point.age),
                y: .value(SystemChart.Plot.value, point.value),
                series: .value(SystemChart.Plot.run, point.series),
                stacking: .unstacked
            )
            .foregroundStyle(style(point).opacity(0.2))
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
        .chartYAxis(showsAxis ? .automatic : .hidden)
        .chartLegend(.hidden)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: accessibilityLabel))
        .accessibilityValue(Text(verbatim: accessibilityValue))
    }

    private func style(_ point: SystemChart.Point) -> AnyShapeStyle {
        point.line == 0 ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color(nsColor: .secondaryLabelColor))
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
    let accessibilityLabel: String
    @ViewBuilder let content: Content

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: ExtensionCardMetrics.titleGap) {
                ViewThatFits(in: .horizontal) {
                    titleLine(thisMac: true)
                    titleLine(thisMac: false)
                }
                .foregroundStyle(.secondary)
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(ExtensionCardMetrics.padding)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: accessibilityLabel))
    }

    /// The title. "This Mac" goes after the name where the card is wide
    /// enough, else the symbol of a Mac stands for it (a small card).
    private func titleLine(thisMac: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
            Text(verbatim: title)
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 4)
            if isRemote {
                if thisMac {
                    Text(verbatim: SystemCardText.thisMac)
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                } else {
                    Image(systemName: "desktopcomputer")
                        .foregroundStyle(.tertiary)
                        .help(SystemCardText.thisMac)
                        .accessibilityLabel(Text(verbatim: SystemCardText.thisMac))
                }
            }
        }
    }
}

/// The large number of a system card.
private struct SystemCardNumber: View {
    let text: String?

    var body: some View {
        Text(verbatim: text ?? SystemCardText.noValue)
            .font(.system(size: 26, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(text == nil ? .tertiary : .primary)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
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
/// Large: the line with an axis, the three load averages and the 3 busiest
/// processes, which it reads only while it shows (`SystemSamplers.topProcesses`).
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
            accessibilityLabel: SystemCardText.cpuLabel(load)
        ) {
            CPUCardContent(
                load: load,
                points: SystemChart.points(samplers.cpu.history, at: .now) { $0.usage * 100 },
                top: layout == .large ? samplers.topProcesses.latest : nil,
                layout: layout
            )
        }
        .sampling(samplers.cpu)
        .sampling(samplers.topProcesses, when: layout == .large)
    }
}

struct CPUCardContent: View {
    let load: CPUReader.Load?
    let points: [SystemChart.Point]
    let top: [TopProcessReader.Process]?
    let layout: SystemCardLayout

    var body: some View {
        switch layout {
        case .small:
            VStack(alignment: .leading, spacing: 2) {
                number
                if let load { secondary(SystemCardText.cores(load.cores)) }
            }
        case .medium:
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    number
                    if let average = load?.loadAverage.first {
                        secondary(String(
                            localized: "Load \(average.formatted(.number.precision(.fractionLength(2))))",
                            comment: "CPU card: the load average of the last minute"
                        ))
                    }
                }
                chart(axis: false)
                    .frame(height: SystemChart.mediumHeight)
            }
        case .large:
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    number
                    if let text = load.flatMap({ SystemCardText.loadAverage($0.loadAverage) }) { secondary(text) }
                }
                chart(axis: true)
                    .frame(height: 80)
                processes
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

    private var processes: some View {
        VStack(alignment: .leading, spacing: ExtensionCardMetrics.subtitleGap) {
            ForEach(top ?? [], id: \.pid) { process in
                HStack {
                    Text(verbatim: process.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text(verbatim: SystemCardText.corePercent(process.percent))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

// MARK: - Memory

/// The Memory card. Small: the used memory of the total, with a gauge.
/// Medium: the used memory, the pressure, and a bar of app, wired and
/// compressed memory. Large: the same, and a 2-minute line of the used
/// memory in percent of the total, with an axis.
struct MemoryCard: View {
    let project: Project
    let size: CardSize
    let onLattice: Bool

    var body: some View {
        let sampler = SystemSamplers.shared.memory
        let use = sampler.latest
        SystemCardBox(
            title: CardNames.title(of: CardOffer.memory.id, extensionCard: nil),
            symbol: "memorychip",
            isRemote: project.isRemote,
            accessibilityLabel: SystemCardText.memoryLabel(use)
        ) {
            MemoryCardContent(
                use: use,
                usedPercent: SystemChart.points(sampler.history, at: .now) { MemoryCardContent.usedPercent($0) },
                layout: SystemCardLayout(size: size, onLattice: onLattice)
            )
        }
        .sampling(sampler)
    }
}

struct MemoryCardContent: View {
    let use: MemoryReader.Use?
    let usedPercent: [SystemChart.Point]
    let layout: SystemCardLayout

    /// The value of a sample on the Large chart: the used memory in percent
    /// of the total, on a scale of 0 to 100. The design had a line of the
    /// pressure level, but the level is "Normal" almost all the time, so
    /// that line lay flat on the bottom edge of an empty chart (UI review
    /// 1100). The pressure stays in the text over the bar.
    static func usedPercent(_ use: MemoryReader.Use) -> Double? {
        guard use.total > 0 else { return nil }
        return min(Double(use.used) / Double(use.total), 1) * 100
    }

    /// The parts of the used memory, in the order of the bar.
    static func parts(_ use: MemoryReader.Use) -> [(name: String, bytes: UInt64)] {
        [
            (String(localized: "App", comment: "Memory card: the memory of apps, as in Activity Monitor"), use.app),
            (String(localized: "Wired", comment: "Memory card: the wired memory, as in Activity Monitor"), use.wired),
            (String(localized: "Compressed", comment: "Memory card: the compressed memory, as in Activity Monitor"), use.compressed),
        ]
    }

    /// The parts as the segments of one bar, each from the end of the one
    /// before it.
    static func segments(_ parts: [(name: String, bytes: UInt64)]) -> [Segment] {
        var start = 0.0
        return parts.map { part in
            let end = start + Double(part.bytes)
            defer { start = end }
            return Segment(name: part.name, start: start, end: end)
        }
    }

    /// One part of the memory bar.
    struct Segment {
        let name: String
        let start: Double
        let end: Double
    }

    var body: some View {
        switch layout {
        case .small:
            VStack(alignment: .leading, spacing: 2) {
                SystemCardNumber(text: use.map { SystemCardText.bytes($0.used) })
                if let use {
                    secondary(SystemCardText.ofTotal(use.total))
                    Gauge(value: Double(use.used), in: 0 ... Double(max(use.total, 1))) {}
                        .gaugeStyle(.accessoryLinearCapacity)
                        .padding(.top, 4)
                        .accessibilityHidden(true)
                }
            }
        case .medium:
            summary
        case .large:
            VStack(alignment: .leading, spacing: 8) {
                summary
                usedChart
            }
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    SystemCardNumber(text: use.map { SystemCardText.bytes($0.used) })
                    if let use { secondary(SystemCardText.ofTotal(use.total)) }
                }
                Spacer(minLength: 8)
                if let use { secondary(SystemCardText.pressure(use.pressure)) }
            }
            if let use { bar(use) }
        }
    }

    private func secondary(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    private func bar(_ use: MemoryReader.Use) -> some View {
        let parts = Self.parts(use)
        let segments = Self.segments(parts)
        return Chart(segments, id: \.name) { segment in
            BarMark(
                xStart: .value(SystemChart.Plot.bytes, segment.start),
                xEnd: .value(SystemChart.Plot.bytes, segment.end),
                y: .value(SystemChart.Plot.bar, SystemChart.Plot.bar),
                height: .fixed(8)
            )
            .foregroundStyle(by: .value(SystemChart.Plot.kind, segment.name))
        }
        .chartForegroundStyleScale(domain: parts.map(\.name), range: [
            Color(nsColor: .systemBlue), Color(nsColor: .systemGreen), Color(nsColor: .systemOrange),
        ])
        .chartXScale(domain: 0 ... Double(max(use.total, 1)))
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(position: .bottom, alignment: .leading, spacing: 4)
        .frame(height: 30)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: parts.map { "\($0.name) \(SystemCardText.bytes($0.bytes))" }.joined(separator: ", ")))
    }

    private var usedChart: some View {
        SystemLineChart(
            points: usedPercent,
            yDomain: 0 ... 100,
            showsAxis: true,
            accessibilityLabel: String(
                localized: "Memory used",
                comment: "Memory card: the accessibility label of the chart of the used memory"
            ),
            accessibilityValue: SystemCardText.chartValue(usedPercent) { SystemCardText.percent($0 / 100) }
        )
    }
}

// MARK: - Network

/// The Network card: the rate down and up of the interfaces that are up and
/// not loopback. Small: the two rates. Medium: the two rates and a 2-minute
/// line of each.
struct NetworkCard: View {
    let project: Project
    let size: CardSize
    let onLattice: Bool

    var body: some View {
        let sampler = SystemSamplers.shared.network
        let rate = sampler.latest
        SystemCardBox(
            title: CardNames.title(of: CardOffer.network.id, extensionCard: nil),
            symbol: "network",
            isRemote: project.isRemote,
            accessibilityLabel: SystemCardText.networkLabel(rate)
        ) {
            NetworkCardContent(
                rate: rate,
                points: SystemChart.points(sampler.history, at: .now) { $0.received }
                    + SystemChart.points(sampler.history, at: .now, line: 1) { $0.sent },
                layout: SystemCardLayout(size: size, onLattice: onLattice)
            )
        }
        .sampling(sampler)
    }
}

struct NetworkCardContent: View {
    let rate: NetworkReader.Rate?
    let points: [SystemChart.Point]
    let layout: SystemCardLayout

    var body: some View {
        switch layout {
        case .small:
            rates
        case .medium,
             .large:
            HStack(alignment: .center, spacing: 12) {
                rates
                    .fixedSize()
                SystemLineChart(
                    points: points,
                    accessibilityLabel: String(localized: "Network rate", comment: "Network card: the accessibility label of the chart"),
                    accessibilityValue: SystemCardText.networkChartValue(
                        down: points.filter { $0.line == 0 },
                        up: points.filter { $0.line == 1 }
                    )
                )
                .frame(height: SystemChart.mediumHeight)
            }
        }
    }

    private var rates: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                Text(verbatim: rate.map { SystemCardText.rate($0.received) } ?? SystemCardText.noValue)
            } icon: {
                Image(systemName: "arrow.down")
            }
            .font(.title3.weight(.semibold))
            Label {
                Text(verbatim: rate.map { SystemCardText.rate($0.sent) } ?? SystemCardText.noValue)
            } icon: {
                Image(systemName: "arrow.up")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .monospacedDigit()
        .lineLimit(1)
    }
}

// MARK: - Sampling

extension View {
    /// Makes this card a user of `sampler` while it shows and `active` is
    /// true, with its window's gate (`CardRunGate`).
    func sampling(_ sampler: SystemSampler<some SystemReader>, when active: Bool = true) -> some View {
        modifier(SamplingModifier(sampler: sampler, active: active))
    }
}

private struct SamplingModifier<Reader: SystemReader>: ViewModifier {
    let sampler: SystemSampler<Reader>
    let active: Bool

    @Environment(AppState.self)
    private var appState
    @Environment(WindowState.self)
    private var windowState: WindowState?

    func body(content: Content) -> some View {
        content.task(id: active) {
            guard active else { return }
            let (appState, windowState) = (appState, windowState)
            await sampler.use {
                guard let windowState else { return NSApp.isActive }
                return CardRunGate.isOpen(appState.windowRegistry.nsWindow(for: windowState))
            }
        }
    }
}
