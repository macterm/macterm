import SwiftUI

/// The Ports card of the project screen (design 021 §1, issues 1077 and
/// 1371): the TCP ports that the processes in the project's panes listen on,
/// so that a user sees which port a development server took. A click on a
/// port opens its address in the default browser. It has the box, the title
/// and the rows of an extension card, and never hides: with no port to show,
/// it has one short line with the reason.
///
/// It is a user of a sampler while it shows, with its window's gate, so it
/// reads each 5 s and only while it is visible. In a local project the
/// sampler reads this Mac (`SystemSamplers.ports`), and in a remote project
/// the host's server (`SystemSamplers.hostPorts`).
struct PortsCard: View {
    let project: Project
    let size: CardSize
    let onLattice: Bool

    @Environment(AppState.self)
    private var appState
    @Environment(WindowState.self)
    private var windowState: WindowState?

    var body: some View {
        let layout = SystemCardLayout(size: size, onLattice: onLattice)
        let place = SystemCardPlace(path: project.path, isPreview: false)
        var ports: [ListeningPort]?
        var host: PortHost?
        var unavailable: HostUnavailable?
        if case let .host(destination, name) = place {
            let sampler = SystemSamplers.shared.hostPorts(of: project.id, on: destination, in: appState)
            let shown = HostPortsShown(sampler.history, at: sampler.shownAt, host: name)
            ports = shown.ports
            host = PortHost(name: name, address: shown.address)
            unavailable = shown.unavailable
        } else {
            ports = SystemSamplers.shared.ports(of: project.id, in: appState).latest
        }
        return CardBox(accessibilityLabel: PortsCardContent.accessibilityLabel(ports ?? [])) {
            CardBoxTitle(name: PortsCardContent.name, symbol: "cable.connector", host: host?.name)
        } content: {
            PortsCardContent(ports: ports, host: host, unavailable: unavailable, layout: layout)
        }
        .task(id: PortsTask(project: project.id, place: place)) {
            if case let .host(destination, _) = place {
                await SystemSamplers.shared.hostPorts(of: project.id, on: destination, in: appState)
                    .use(appState: appState, windowState: windowState)
            } else {
                await SystemSamplers.shared.ports(of: project.id, in: appState).use(appState: appState, windowState: windowState)
            }
        }
    }

    private struct PortsTask: Equatable {
        let project: UUID
        let place: SystemCardPlace
    }
}

/// The host of the ports of a remote project: its name for a text, and its
/// address for a browser.
struct PortHost: Equatable {
    let name: String
    let address: String
}

/// What a click on a port does.
enum PortLink: Equatable {
    case open(String)
    /// No click, and why.
    case closed(String)

    var isOpen: Bool {
        if case .open = self { true } else { false }
    }

    /// `localhost` is this Mac, so a port of a host opens at the host's
    /// address. A port on the host's loopback is out of reach from here.
    init(_ port: ListeningPort, on host: PortHost?) {
        guard let host else {
            self = .open("http://localhost:\(port.number)")
            return
        }
        if port.loopbackOnly {
            self = .closed(String(
                localized: "Port \(String(port.number)) listens only on the loopback address of \(host.name). This Mac cannot open it.",
                comment: "Ports card of a remote project: the help text of a port that has no click"
            ))
        } else {
            // An IPv6 address needs brackets in a URL.
            let address = host.address.contains(":") ? "[\(host.address)]" : host.address
            self = .open("http://\(address):\(port.number)")
        }
    }
}

struct PortsCardContent: View {
    /// The most rows of a card (design 021 §1). The height of its size can
    /// hold fewer.
    static let maximumRows = 10

    /// Nil before the first read.
    let ports: [ListeningPort]?
    /// Nil for this Mac.
    let host: PortHost?
    /// Why a card of a host has no port.
    let unavailable: HostUnavailable?
    let layout: SystemCardLayout

    static var name: String {
        CardNames.title(of: CardOffer.ports.id, extensionCard: nil)
    }

    /// The name, with the first `maximumRows` ports: VoiceOver also hears
    /// the ports that a small card has no room for.
    static func accessibilityLabel(_ ports: [ListeningPort]) -> String {
        guard !ports.isEmpty else { return name }
        let numbers = ports.prefix(maximumRows).map { String($0.number) }.formatted(.list(type: .and))
        return String(localized: "Ports: \(numbers)", comment: "Ports card: the accessibility label, for example Ports: 3000 and 5173")
    }

    var body: some View {
        if let unavailable {
            CardReasonView(line: unavailable.line, text: unavailable.text)
        } else if let ports {
            if ports.isEmpty {
                CardReasonView(
                    line: String(localized: "No open ports", comment: "Ports card: nothing listens (keep it short)"),
                    text: String(localized: "No process in the panes of this project listens on a port.")
                )
            } else {
                PortRows(ports: Array(ports.prefix(Self.maximumRows)), showsProcess: layout != .small, host: host)
            }
        }
    }
}

/// As many ports as the card's height holds, as the rows of an extension
/// card (`ExtensionCardRows`), with no "N More" row.
struct PortRows: View {
    let ports: [ListeningPort]
    let showsProcess: Bool
    var host: PortHost?

    var body: some View {
        ViewThatFits(in: .vertical) {
            ForEach(Array(stride(from: ports.count, through: 0, by: -1)), id: \.self) { count in
                list(count)
            }
        }
    }

    /// The first `count` ports.
    func list(_ count: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(ports.prefix(count)) { port in
                PortRow(port: port, showsProcess: showsProcess, link: PortLink(port, on: host))
            }
        }
    }
}

/// A port, and the name of its process at the trailing edge. A click opens
/// the address. A port that this Mac cannot open is dimmed, has no click and
/// no fill, and its help text says why. The row under the pointer has a fill, so that it looks
/// clickable (Ethan, UI review 1319). The hover comes from `RowHoverTracker`,
/// never `.onHover`, and changes only the opacity of the fill. A card that
/// runs nothing (`StillCard`) shows no fill.
struct PortRow: View {
    let port: ListeningPort
    let showsProcess: Bool
    let link: PortLink

    /// How far the fill, the click and the help go past the text on each
    /// side, into the inset of the card. The text keeps its place.
    static let overhang: CGFloat = 6

    @Environment(\.openURL)
    private var openURL
    @Environment(\.isStillCard)
    private var isStill
    @State
    private var isHovered = false

    var body: some View {
        switch link {
        case let .open(address):
            Button {
                if let url = URL(string: address) { openURL(url) }
            } label: {
                label
                    .background {
                        RoundedRectangle(cornerRadius: 5)
                            .fill(.quaternary)
                            .opacity(isHovered && !isStill ? 1 : 0)
                    }
                    .background(RowHoverTracker(isHovered: $isHovered))
                    .contentShape(.rect)
            }
            .buttonStyle(CardButtonStyle())
            .appKitHelp(verbatim: address)
            .accessibilityLabel(Text(verbatim: address))
            .padding(.horizontal, -Self.overhang)
        case let .closed(reason):
            label
                // As a disabled control, so that it shows with no hover.
                .foregroundStyle(.tertiary)
                .contentShape(.rect)
                .appKitHelp(verbatim: reason)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: reason))
                .padding(.horizontal, -Self.overhang)
        }
    }

    private var label: some View {
        HStack(spacing: 8) {
            Text(verbatim: String(port.number))
                .monospacedDigit()
                .layoutPriority(1)
            Spacer(minLength: 4)
            if showsProcess {
                Text(verbatim: port.process)
                    .font(.caption)
                    .foregroundStyle(link.isOpen ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
            }
        }
        .lineLimit(1)
        .padding(ExtensionCardRow.insets)
        .padding(.horizontal, Self.overhang)
    }
}
