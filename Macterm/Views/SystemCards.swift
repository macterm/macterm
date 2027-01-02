import SwiftUI

// The CPU, Memory and Network cards of the project screen (design 021 §1
// and §4, issues 1075 and 1370). They show this Mac, and in a remote project
// the host (`SystemCardPlace`). Each card reads a shared sampler of
// `SystemSamplers`, which also runs for a placed card that nobody sees
// (`SystemSamplers.follow`). A chart draws the sampler's 2-minute history
// (`SampleHistory.unbroken`): after a pause it starts again, and a reading
// with no value yet draws nothing, never 0.

/// The texts of the system cards. Pure, so that tests check them.
enum SystemCardText {
    /// The text in place of a value that the sampler does not have yet.
    static let noValue = "—"

    /// A preview in a remote project whose host does not answer shows this
    /// Mac.
    static var thisMac: String {
        String(localized: "This Mac", comment: "A system card in a remote project: it shows this Mac, not the host")
    }

    static func percent(_ fraction: Double) -> String {
        fraction.formatted(.percent.precision(.fractionLength(0)))
    }

    static func cores(_ count: Int) -> String {
        String(localized: "avg of \(count) cores", comment: "CPU card: under the CPU use, which is the average of all CPU cores")
    }

    static func bytes(_ count: UInt64) -> String {
        Int64(clamping: count).formatted(.byteCount(style: .memory))
    }

    /// A rate in kB/s or more, with the decimals of macOS for each unit
    /// (kB 0, MB 1, GB and TB 2) and the zeros at the end, so that 1.2 MB/s
    /// rolls to "1.0 MB/s" and does not fade to "1 MB/s" (UI review 1488).
    /// An idle network is "0 kB/s", not "Zero kB/s" or "0 bytes/s".
    static func rate(_ bytesPerSecond: Double) -> String {
        let bytes = size(bytesPerSecond, base: 1000) { unit, _ in [0, 1, 2, 2][unit] }
        return String(localized: "\(bytes)/s", comment: "Network card: a rate in bytes each second, for example 3.2 MB/s")
    }

    /// The number of the Memory card: the digits of macOS for memory
    /// (1,024 bytes in a kB), with a fixed count of decimals for each unit,
    /// so that "3.01 GB" rolls to "3.00 GB" and does not fade to "3 GB"
    /// (UI review 1488). A total keeps `bytes`.
    static func memoryNumber(_ count: UInt64) -> String {
        size(Double(count), base: 1024) { unit, _ in [0, 1, 2, 2][unit] }
    }

    /// A size in kB, MB, GB or TB, rounded to `decimals` of its unit, with
    /// the zeros at the end. A value that rounds up to `base` of its unit
    /// takes the next unit, and the decimals of the rounded value.
    static func size(
        _ bytes: Double,
        base: Double,
        locale: Locale = .autoupdatingCurrent,
        decimals: (_ unit: Int, _ value: Double) -> Int
    ) -> String {
        let units: [UnitInformationStorage] = [.kilobytes, .megabytes, .gigabytes, .terabytes]
        var value = (bytes.isFinite ? max(bytes, 0) : 0) / base
        var unit = 0
        while true {
            let scale = pow(10, Double(decimals(unit, value)))
            let rounded = (value * scale).rounded() / scale
            if rounded >= base, unit < units.count - 1 {
                value /= base
                unit += 1
                continue
            }
            let style = NumberFormatStyleConfiguration.Precision.fractionLength(decimals(unit, rounded))
            return Measurement(value: rounded, unit: units[unit]).formatted(
                .measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(style)).locale(locale)
            )
        }
    }

    static func ofTotal(_ total: UInt64) -> String {
        String(localized: "of \(bytes(total))", comment: "Memory card: under the used memory, for example of 32 GB")
    }

    static func cpuLabel(_ load: CPUReader.Load?) -> String {
        guard let load else { return String(
            localized: "CPU, no value yet",
            comment: "CPU card: the accessibility label before the first value"
        ) }
        return String(
            localized: "CPU, \(percent(load.usage)), average of \(load.cores) cores",
            comment: "CPU card: the accessibility label, for example CPU, 23%, average of 10 cores"
        )
    }

    static func memoryLabel(_ use: MemoryReader.Use?) -> String {
        guard let use else {
            return String(localized: "Memory, no value yet", comment: "Memory card: the accessibility label before the first value")
        }
        return String(
            localized: "Memory, \(bytes(use.used)) used of \(bytes(use.total))",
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

/// Whose values a system card shows.
enum SystemCardPlace: Equatable {
    /// This Mac. `isRemote`: in a remote project, so the title says so.
    case thisMac(isRemote: Bool)
    case host(destination: String, name: String)

    /// The place of a card of a project. A remote project shows its host. A
    /// preview of the gallery shows the host when `hostAnswers`, else this
    /// Mac.
    @MainActor
    init(path: String, isPreview: Bool, hostAnswers: @MainActor (String) -> Bool = SystemCardPlace.hasServer) {
        guard case let .remote(user, host, _)? = ProjectPath.parse(path) else {
            self = .thisMac(isRemote: false)
            return
        }
        let destination = HostCommands.destination(user: user, host: host)
        self = isPreview && !hostAnswers(destination) ? .thisMac(isRemote: true) : .host(destination: destination, name: host)
    }

    @MainActor
    private static func hasServer(_ destination: String) -> Bool {
        guard let link = RemoteHosts.shared.hosts[destination]?.link else { return false }
        return link.connection.serverHello.level >= MactermProtocol.SystemStats.since
    }
}

/// What a system card draws.
struct SystemCardReading<Value> {
    var latest: Value?
    var points: [SystemChart.Point]
    /// Why a card of a host has no value.
    var unavailable: HostUnavailable?

    /// From the sampler of this Mac, or from that of `place`'s host. `lines`
    /// gives the lines of the chart.
    @MainActor
    init<Local: SystemReader>(
        _ place: SystemCardPlace,
        local: SystemSampler<Local>,
        value: (HostStatsReader.Values) -> Value?,
        lines: [(Value) -> Double?]
    ) where Local.Value == Value {
        switch place {
        case .thisMac:
            latest = local.latest
            points = Self.points(local.history, at: local.shownAt, lines: lines) { $0 }
        case let .host(destination, name):
            let sampler = SystemSamplers.shared.host(destination)
            let shown = HostStatsShown(sampler.history, at: sampler.shownAt, host: name)
            latest = shown.history.latest(at: shown.at).flatMap { $0.value.values.flatMap(value) }
            points = Self.points(shown.history, at: shown.at, lines: lines) { $0.values.flatMap(value) }
            unavailable = shown.unavailable
        }
    }

    private static func points<Sample>(
        _ history: SampleHistory<Sample>,
        at now: ContinuousClock.Instant,
        lines: [(Value) -> Double?],
        value: (Sample) -> Value?
    ) -> [SystemChart.Point] {
        lines.enumerated().flatMap { index, line in
            SystemChart.points(history, at: now, line: index) { value($0).flatMap(line) }
        }
    }
}

/// The 2-minute line of a system card.
enum SystemChart {
    /// One point: its age in seconds (0 is now, -120 two minutes ago) and
    /// its value.
    struct Point: Identifiable, Equatable {
        let id: Int
        let age: Double
        let value: Double
        /// The line of the point, when a chart has two (Network: down, up).
        var line = 0
    }

    static let span: ClosedRange<Double> = -120 ... 0
    /// The space between the text of a medium card and its chart (Ethan,
    /// UI review 1176: the 12 pt before was too small).
    static let textGap: CGFloat = 20
    /// The width of the text of a medium card: more than the widest text
    /// that a card shows ("avg of 32 cores" in English). With a fixed column the three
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

    /// The points of `history` at `now`. `value` gives nil for a sample
    /// that has no value for this line, and it has no point.
    static func points<Value>(
        _ history: SampleHistory<Value>,
        at now: ContinuousClock.Instant,
        line: Int = 0,
        value: (Value) -> Double?
    ) -> [Point] {
        history.unbroken(at: now).enumerated().compactMap { index, sample in
            guard let number = value(sample.value) else { return nil }
            let age = -Double((now - sample.time).components.seconds)
                - Double((now - sample.time).components.attoseconds) / 1e18
            return Point(id: index + line * 1000, age: age, value: number, line: line)
        }
    }
}

/// A 2-minute line in the accent color, with a light area under it. A
/// second line (`Point.line` 1, the upload of the Network card) is thin,
/// dashed and in the secondary color, with no area. It differs by shape, not
/// by hue only: the Graphite accent is gray, as the secondary color is
/// (issue 1366). Two areas mixed where they overlap (UI review 1265).
///
/// It draws paths, not Swift Charts: a `Chart` takes 4 to 7 ms to show for the
/// first time and a path 0.3 ms, and a project screen waits for each one
/// (issue 1613). The line, the area and the axis are those that Swift Charts
/// drew, to the pixel on macOS 27.
struct SystemLineChart: View {
    let points: [SystemChart.Point]
    var yDomain: ClosedRange<Double>?
    var showsAxis = false
    let accessibilityLabel: String
    let accessibilityValue: String

    static let lineStyle = StrokeStyle(lineWidth: 1.5)
    static let secondLineStyle = StrokeStyle(lineWidth: 1, dash: [3, 3])

    var body: some View {
        Group {
            if showsAxis {
                HStack(spacing: SystemPercentAxis.labelGap) {
                    plot.background { SystemPercentAxis.Gridlines() }
                    SystemPercentAxis.Labels()
                }
            } else {
                plot
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: accessibilityLabel))
        .accessibilityValue(Text(verbatim: accessibilityValue))
    }

    private var plot: some View {
        let domain = yDomain ?? 0 ... max(points.map(\.value).max() ?? 1, 1)
        let first = points.filter { $0.line == 0 }
        let second = points.filter { $0.line == 1 }
        return ZStack {
            SystemChartLine(points: first, yDomain: domain, closesToBottom: true)
                .fill(Color.accentColor.opacity(0.2))
            SystemChartLine(points: first, yDomain: domain)
                .stroke(Color.accentColor, style: Self.lineStyle)
            if !second.isEmpty {
                SystemChartLine(points: second, yDomain: domain)
                    .stroke(Color(nsColor: .secondaryLabelColor), style: Self.secondLineStyle)
            }
        }
    }
}

/// The line through the points of a chart: `SystemChart.span` is the width,
/// and `yDomain` the height. `closesToBottom` gives the area under the line.
struct SystemChartLine: Shape {
    let points: [SystemChart.Point]
    let yDomain: ClosedRange<Double>
    var closesToBottom = false

    func path(in rect: CGRect) -> Path {
        let span = SystemChart.span
        let places = points.map { point in
            CGPoint(
                x: rect.minX + (point.age - span.lowerBound) / (span.upperBound - span.lowerBound) * rect.width,
                y: rect.maxY - (point.value - yDomain.lowerBound) / (yDomain.upperBound - yDomain.lowerBound) * rect.height
            )
        }
        guard let first = places.first, let last = places.last else { return Path() }
        var path = Path()
        path.addLines(places)
        if closesToBottom {
            path.addLine(to: CGPoint(x: last.x, y: rect.maxY))
            path.addLine(to: CGPoint(x: first.x, y: rect.maxY))
            path.closeSubpath()
        }
        return path
    }
}

/// The y axis of a chart of 0 to 100: 0, 50 and 100 only (UI review 1169).
/// No label goes out of the chart: the 0 is above its gridline, the 100 under
/// its gridline, and the 50 on its gridline, so that the three labels are
/// evenly spaced. Labels on their gridlines went past the bottom of the plot,
/// near the edge of the card (UI review 1151).
enum SystemPercentAxis {
    static let fontSize: CGFloat = 11
    /// The space between the plot and the labels.
    static let labelGap: CGFloat = 4

    /// The width of the widest label in whole points, so that the plot ends
    /// at a whole point.
    static var labelWidth: CGFloat {
        ceil(("100" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize)]).width)
    }

    /// A line of 1 pt through each value: half of the first and of the last
    /// is out of the plot.
    struct Gridlines: View {
        var body: some View {
            VStack(spacing: 0) {
                line
                Spacer(minLength: 0)
                line
                Spacer(minLength: 0)
                line
            }
            .padding(.vertical, -0.5)
        }

        private var line: some View {
            Rectangle()
                .fill(Color(nsColor: .tertiaryLabelColor).opacity(0.5))
                .frame(height: 1)
        }
    }

    struct Labels: View {
        var body: some View {
            ZStack(alignment: .leading) {
                label("100").frame(maxHeight: .infinity, alignment: .top)
                label("50")
                label("0").frame(maxHeight: .infinity, alignment: .bottom)
            }
            .frame(width: labelWidth, alignment: .leading)
        }

        private func label(_ text: String) -> some View {
            Text(verbatim: text)
                .font(.system(size: fontSize))
                .foregroundStyle(.secondary)
                .fixedSize()
                .padding(.vertical, 4)
        }
    }
}

/// The box of a system card: the look of an extension card (a `GroupBox`
/// with its title inside, `ExtensionCardMetrics`), with the reading's
/// symbol and name. `isRemote`: the card shows this Mac in a remote project,
/// so the title says "This Mac".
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
    /// The value of `text`, for the direction of its roll.
    let value: Double?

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
        let shown = text ?? SystemCardText.noValue
        RollingNumberText(shown, value: value)
            .font(.system(size: Self.size, weight: Self.weight))
            .monospacedDigit()
            .foregroundStyle(text == nil ? .tertiary : .primary)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
}

/// The text over the chart of a large CPU or Memory card: the number and one
/// line under it. It has a fixed height, from the metrics of its two fonts,
/// so that the charts of the two cards side by side start at one height (UI
/// review 1291: the Memory chart was 1.5 pt lower, because its header was a
/// different stack with a different gap). A line in another script does not
/// move the chart.
struct SystemLargeHeader: View {
    let number: String?
    let value: Double?
    let line: String?

    /// The space between the header and the chart.
    static let gap: CGFloat = 6

    /// The height of the number, a gap of 2 pt and one line of callout.
    static var height: CGFloat {
        let layout = NSLayoutManager()
        let number = NSFont.systemFont(ofSize: SystemCardNumber.size, weight: .semibold)
        let callout = NSFont.preferredFont(forTextStyle: .callout)
        return ceil(layout.defaultLineHeight(for: number)) + 2 + ceil(layout.defaultLineHeight(for: callout))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            SystemCardNumber(text: number, value: value)
            if let line {
                Text(verbatim: line)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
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

/// The CPU card: the load of all cores, with "avg of <n> cores" under it at
/// each size. Small and medium have a 2-minute line. Large: the line with an
/// axis, which fills the rest of the card. It has no list of processes
/// (Ethan, UI review 1124), so no card reads the processes of the Mac.
struct CPUCard: View {
    let project: Project
    let size: CardSize
    let onLattice: Bool
    var isPreview = false

    var body: some View {
        let place = SystemCardPlace(path: project.path, isPreview: isPreview)
        let layout = SystemCardLayout(size: size, onLattice: onLattice)
        let sampler = SystemSamplers.shared.cpu
        let reading = SystemCardReading(place, local: sampler, value: \.cpu, lines: [{ $0.usage * 100 }])
        SystemCardBox(
            title: CardNames.title(of: CardOffer.cpu.id, extensionCard: nil),
            symbol: "cpu",
            isRemote: place == .thisMac(isRemote: true),
            layout: layout,
            accessibilityLabel: reading.unavailable == nil
                ? SystemCardText.cpuLabel(reading.latest) : CardNames.title(of: CardOffer.cpu.id, extensionCard: nil)
        ) {
            if let reason = reading.unavailable {
                CardReasonView(line: reason.line, text: reason.text)
            } else {
                CPUCardContent(load: reading.latest, points: reading.points, layout: layout)
            }
        }
        .sampling(sampler, at: place)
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
                    if let load { secondary(SystemCardText.cores(load.cores)) }
                }
                .mediumTextColumn()
                chart(axis: false)
                    .frame(minHeight: SystemChart.smallMinHeight, idealHeight: SystemChart.smallMinHeight, maxHeight: .infinity)
            }
        case .large:
            VStack(alignment: .leading, spacing: SystemLargeHeader.gap) {
                SystemLargeHeader(
                    number: load.map { SystemCardText.percent($0.usage) },
                    value: load?.usage,
                    line: load.map { SystemCardText.cores($0.cores) }
                )
                chart(axis: true)
                    .frame(minHeight: SystemChart.largeMinHeight, idealHeight: SystemChart.largeMinHeight, maxHeight: .infinity)
            }
        }
    }

    private var number: some View {
        SystemCardNumber(text: load.map { SystemCardText.percent($0.usage) }, value: load?.usage)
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

/// The Memory card: the used memory and the total, over a 2-minute chart of
/// the used memory in percent, as the CPU card has (Ethan, UI reviews 1182
/// and 1199, and issue 1366: one chart, no stack of the parts). The large
/// chart has an axis and fills the rest of the card.
struct MemoryCard: View {
    let project: Project
    let size: CardSize
    let onLattice: Bool
    var isPreview = false

    var body: some View {
        let place = SystemCardPlace(path: project.path, isPreview: isPreview)
        let layout = SystemCardLayout(size: size, onLattice: onLattice)
        let sampler = SystemSamplers.shared.memory
        let reading = SystemCardReading(place, local: sampler, value: \.memory, lines: [MemoryCardContent.usedPercent])
        SystemCardBox(
            title: CardNames.title(of: CardOffer.memory.id, extensionCard: nil),
            symbol: "memorychip",
            isRemote: place == .thisMac(isRemote: true),
            layout: layout,
            accessibilityLabel: reading.unavailable == nil
                ? SystemCardText.memoryLabel(reading.latest) : CardNames.title(of: CardOffer.memory.id, extensionCard: nil)
        ) {
            if let reason = reading.unavailable {
                CardReasonView(line: reason.line, text: reason.text)
            } else {
                MemoryCardContent(use: reading.latest, points: reading.points, layout: layout)
            }
        }
        .sampling(sampler, at: place)
    }
}

struct MemoryCardContent: View {
    let use: MemoryReader.Use?
    /// The used memory in percent of the total.
    let points: [SystemChart.Point]
    let layout: SystemCardLayout

    /// The used memory in percent of the total, on a scale of 0 to 100.
    static func usedPercent(_ use: MemoryReader.Use) -> Double? {
        guard use.total > 0 else { return nil }
        return min(Double(use.used) / Double(use.total), 1) * 100
    }

    var body: some View {
        switch layout {
        case .small:
            // The total under the number, as the second line of the small
            // CPU and Network cards: with the number alone, an empty band
            // was between it and the chart (UI reviews 1265 and 1281).
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    number
                    if let use { total(use) }
                }
                chart(axis: false).smallChart()
            }
        case .medium:
            HStack(alignment: .center, spacing: SystemChart.textGap) {
                VStack(alignment: .leading, spacing: 2) {
                    number
                    if let use { total(use) }
                }
                .mediumTextColumn()
                chart(axis: false)
                    .frame(minHeight: SystemChart.smallMinHeight, idealHeight: SystemChart.smallMinHeight, maxHeight: .infinity)
            }
        case .large:
            VStack(alignment: .leading, spacing: SystemLargeHeader.gap) {
                SystemLargeHeader(
                    number: use.map { SystemCardText.memoryNumber($0.used) },
                    value: use.map { Double($0.used) },
                    line: use.map { SystemCardText.ofTotal($0.total) }
                )
                chart(axis: true)
                    .frame(minHeight: SystemChart.largeMinHeight, idealHeight: SystemChart.largeMinHeight, maxHeight: .infinity)
            }
        }
    }

    private var number: some View {
        SystemCardNumber(text: use.map { SystemCardText.memoryNumber($0.used) }, value: use.map { Double($0.used) })
    }

    private func total(_ use: MemoryReader.Use) -> some View {
        Text(verbatim: SystemCardText.ofTotal(use.total))
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    private func chart(axis: Bool) -> some View {
        SystemLineChart(
            points: points,
            yDomain: 0 ... 100,
            showsAxis: axis,
            accessibilityLabel: String(
                localized: "Memory used",
                comment: "Memory card: the accessibility label of the chart of the used memory"
            ),
            accessibilityValue: SystemCardText.chartValue(points) { SystemCardText.percent($0 / 100) }
        )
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
    var isPreview = false

    var body: some View {
        let place = SystemCardPlace(path: project.path, isPreview: isPreview)
        let layout = SystemCardLayout(size: size, onLattice: onLattice)
        let sampler = SystemSamplers.shared.network
        let reading = SystemCardReading(place, local: sampler, value: \.network, lines: [{ $0.received }, { $0.sent }])
        SystemCardBox(
            title: CardNames.title(of: CardOffer.network.id, extensionCard: nil),
            symbol: "network",
            isRemote: place == .thisMac(isRemote: true),
            layout: layout,
            accessibilityLabel: reading.unavailable == nil
                ? SystemCardText.networkLabel(reading.latest) : CardNames.title(of: CardOffer.network.id, extensionCard: nil)
        ) {
            if let reason = reading.unavailable {
                CardReasonView(line: reason.line, text: reason.text)
            } else {
                NetworkCardContent(rate: reading.latest, points: reading.points, layout: layout)
            }
        }
        .sampling(sampler, at: place)
    }
}

struct NetworkCardContent: View {
    /// The font of both rates (Ethan, UI review 1235: the two lines had
    /// different sizes and styles). Down and up are equal values, so neither
    /// is the main number, and only the arrow tells the lines apart. The text is regular and in the secondary color, as the second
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
            accessibilityLabel: String(localized: "Network rate", comment: "Network card: the accessibility label of the chart"),
            accessibilityValue: SystemCardText.networkChartValue(
                down: points.filter { $0.line == 0 },
                up: points.filter { $0.line == 1 }
            )
        )
    }

    private func rateText(_ value: Double?) -> some View {
        let text = value.map(SystemCardText.rate) ?? SystemCardText.noValue
        return RollingNumberText(text, value: value)
    }

    private var rates: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                rateText(rate?.received)
            } icon: {
                Image(systemName: "arrow.down")
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.accentColor)
            }
            Label {
                rateText(rate?.sent)
            } icon: {
                Image(systemName: "arrow.up")
                    .fontWeight(.light)
            }
        }
        .font(Self.rateFont)
        // The arrows have the style of their lines (Ethan, UI review 1265):
        // down in the accent color, up lighter and in the secondary color.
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

    /// Makes this card a user of the sampler of its place: `local` for this
    /// Mac, else the host's.
    @MainActor
    @ViewBuilder
    func sampling(_ local: SystemSampler<some SystemReader>, at place: SystemCardPlace) -> some View {
        switch place {
        case .thisMac: sampling(local)
        case let .host(destination, _): sampling(SystemSamplers.shared.host(destination))
        }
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
        // Another sampler (another host) is another use.
        content.task(id: ObjectIdentifier(sampler)) {
            await sampler.use(appState: appState, windowState: windowState)
        }
    }
}
