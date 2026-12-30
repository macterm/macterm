import SwiftUI

/// The Disk card of the project screen (design 021 §1, issue 1076): the free
/// space of the volume of the project's folder, over a gauge of the used
/// space. A remote project shows the volume on its host. It has the box and
/// the texts of the system cards (`SystemCardBox`), and never hides: with no
/// space to show, it has one short line with the reason.
///
/// It is a user of a shared sampler (`SystemSamplers`) while it shows, with
/// its window's gate, so it reads each 30 s and only while it is visible.
struct DiskCard: View {
    let project: Project
    let size: CardSize
    let onLattice: Bool
    /// A preview of the gallery shows a volume of this Mac
    /// (`DiskCardContent.Place.init(path:isPreview:)`).
    var isPreview = false

    @Environment(AppState.self)
    private var appState
    @Environment(WindowState.self)
    private var windowState: WindowState?
    @State
    private var source: Source?

    /// The sampler, with the place that it reads: after a change of the
    /// project, the card never shows the last project's space.
    private struct Source {
        let place: DiskCardContent.Place
        let sampler: SystemSampler<DiskReader>
    }

    var body: some View {
        let place = DiskCardContent.Place(path: project.path, isPreview: isPreview)
        let sampler = source.flatMap { $0.place == place ? $0.sampler : nil }
        let state = DiskCardContent.state(place, readings: sampler?.recentReadings ?? [])
        let layout = SystemCardLayout(size: size, onLattice: onLattice)
        SystemCardBox(
            title: DiskCardContent.name,
            symbol: "internaldrive",
            // The space is the host's, so only a preview is of this Mac.
            isRemote: isPreview && project.isRemote,
            layout: layout,
            accessibilityLabel: DiskCardContent.accessibilityLabel(state)
        ) {
            DiskCardContent(state: state, layout: layout)
        }
        .task(id: place) {
            guard let sampler = await SystemSamplers.shared.disk(for: place) else { return }
            // The look for the volume does not stop with the task, so a late
            // answer must not replace the source of a newer place.
            guard !Task.isCancelled else { return }
            source = Source(place: place, sampler: sampler)
            await sampler.use(appState: appState, windowState: windowState)
        }
    }
}

extension SystemSamplers {
    /// The sampler of a place, or nil for a project with no folder.
    func disk(for place: DiskCardContent.Place) async -> SystemSampler<DiskReader>? {
        switch place {
        case let .local(path): await disk(for: URL(fileURLWithPath: path))
        case let .host(destination, _, directory): disk(destination: destination, directory: directory)
        case .noFolder: nil
        }
    }
}

struct DiskCardContent: View {
    /// The folder whose volume the card shows.
    enum Place: Hashable {
        case local(String)
        case host(destination: String, host: String, directory: String)
        case noFolder

        /// The place of a project. A preview reads this Mac: the volume of
        /// a local project, else the volume of the home folder.
        init(path: String, isPreview: Bool) {
            switch ProjectPath.parse(path) {
            case let .local(root)?:
                self = .local(ProjectPath.canonicalLocal(root))
            case _ where isPreview:
                self = .local(ProjectPath.currentHome)
            case let .remote(user, host, directory)?:
                self = .host(destination: HostCommands.destination(user: user, host: host), host: host, directory: directory)
            case nil:
                self = .noFolder
            }
        }
    }

    enum State: Equatable {
        /// No read answered yet.
        case reading
        case space(DiskReader.Space)
        case unavailable(Unavailable)
    }

    /// Why the card has no space: a short line, and the whole reason as its
    /// help text (`CardReasonView`). The line has no host name, because a long
    /// name was cut (UI review 1172): `text` names the host.
    enum Unavailable: Equatable {
        case noFolder
        case unreadable(host: String?)
        case noServer(host: String)

        var line: String {
            switch self {
            case .noFolder: String(
                    localized: "No folder",
                    comment: "Disk card: a project with no folder, such as Scratch Tabs (keep it short)"
                )
            case .unreadable: CardReasonView.notAvailable
            case .noServer: String(
                    localized: "No server",
                    comment: "Disk card: no Macterm server answers on the host (short; the help text names the host)"
                )
            }
        }

        var text: String {
            switch self {
            case .noFolder: String(
                    localized: "This project has no folder.",
                    comment: "Disk card: a project with no folder, such as Scratch Tabs"
                )
            case .unreadable(host: nil): String(localized: "Macterm cannot read the disk of this project's folder.")
            case let .unreadable(host: host?): String(
                    localized: "Macterm cannot read the disk of this project's folder on \(host).",
                    comment: "Disk card: the folder of a remote project, on the named host"
                )
            case let .noServer(host): String(
                    localized: "No connection to a Macterm server on \(host).",
                    comment: "Disk card: Macterm cannot read on the host of a remote project"
                )
            }
        }
    }

    /// The height of the gauge's bar. The native view is 20 pt high, with
    /// the bar in its middle, so the bar ended 6 pt over the place where the
    /// chart of a system card ends.
    static let gaugeHeight: CGFloat = 8

    let state: State
    let layout: SystemCardLayout

    static var name: String {
        CardNames.title(of: CardOffer.disk.id, extensionCard: nil)
    }

    /// What the card shows of the last two minutes of readings, oldest
    /// first. A host that does not answer keeps the last space for that
    /// time, so that a flaky link does not blank the card.
    static func state(_ place: Place, readings: [DiskReader.Reading]) -> State {
        if place == .noFolder { return .unavailable(.noFolder) }
        for reading in readings.reversed() {
            switch reading {
            case let .space(space): return .space(space)
            case .unreadable:
                guard case let .host(_, host, _) = place else { return .unavailable(.unreadable(host: nil)) }
                return .unavailable(.unreadable(host: host))
            case .unreachable: continue
            }
        }
        guard !readings.isEmpty, case let .host(_, host, _) = place else { return .reading }
        return .unavailable(.noServer(host: host))
    }

    /// The used part of the volume, from 0 to 1.
    static func usedFraction(_ space: DiskReader.Space) -> Double {
        guard space.total > 0 else { return 0 }
        return min(max(1 - Double(space.available) / Double(space.total), 0), 1)
    }

    /// A size as Finder counts it, in 3 digits, so that each size has the
    /// full type size in a small card ("494 GB", not "494.38 GB").
    static func bytes(_ count: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.isAdaptive = false
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: count)
    }

    /// The number of the card: the 3 digits of Finder, with the zeros at the
    /// end, so that "12.6 GB" rolls to "12.0 GB" and does not fade to
    /// "12 GB" (UI review 1488). The count of decimals changes only with the
    /// count of digits before the point.
    static func number(_ count: Int64) -> String {
        SystemCardText.size(Double(count), base: 1000) { _, value in value < 10 ? 2 : value < 100 ? 1 : 0 }
    }

    static func freeOfTotal(_ total: Int64) -> String {
        String(localized: "free of \(bytes(total))", comment: "Disk card: under the free space, for example free of 500 GB (keep it short)")
    }

    static func accessibilityLabel(_ state: State) -> String {
        switch state {
        case .reading:
            String(localized: "Disk, no value yet", comment: "Disk card: the accessibility label before the first value")
        case let .space(space):
            String(
                localized: "Disk, \(bytes(space.available)) free of \(bytes(space.total))",
                comment: "Disk card: the accessibility label"
            )
        case .unavailable:
            // The reason is a text of its own in the card.
            name
        }
    }

    var body: some View {
        switch state {
        case .reading: values(nil)
        case let .space(space): values(space)
        case let .unavailable(reason): CardReasonView(line: reason.line, text: reason.text)
        }
    }

    private func values(_ space: DiskReader.Space?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    SystemCardNumber(text: space.map { Self.number($0.available) }, value: space.map { Double($0.available) })
                    if let space { secondary(Self.freeOfTotal(space.total)) }
                }
                .layoutPriority(1)
                if layout != .small, let volume = space?.volumeName {
                    Spacer(minLength: 8)
                    secondary(volume)
                        .truncationMode(.middle)
                        .appKitHelp(verbatim: volume)
                }
            }
            if let space {
                Gauge(value: Self.usedFraction(space)) { EmptyView() }
                    .gaugeStyle(.accessoryLinearCapacity)
                    .tint(.accentColor)
                    .accessibilityLabel(Text("Disk space used", comment: "Disk card: the accessibility label of the gauge"))
                    .frame(height: Self.gaugeHeight)
                    // After the text, as `View.smallChart`: else the flexible
                    // frame took the height of the number, which shrank.
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .layoutPriority(-1)
            }
        }
    }

    private func secondary(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
}
