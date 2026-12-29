import SwiftUI

/// The Ports card of the project screen (design 021 §1, issue 1077): the TCP
/// ports that the processes in the project's panes listen on, so that a user
/// sees which port a development server took. A click on a port opens its
/// address in the default browser. It has the box, the title and the rows of
/// an extension card, and never hides: with no port to show, it has one short
/// line with the reason.
///
/// It is a user of the project's sampler (`SystemSamplers.ports`) while it
/// shows, with its window's gate, so it reads each 5 s and only while it is
/// visible. The panes of a remote project run on its host, so the card reads
/// nothing there.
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
        let ports = project.isRemote ? nil : SystemSamplers.shared.ports(of: project.id, in: appState).latest
        CardBox(accessibilityLabel: PortsCardContent.accessibilityLabel(ports ?? [])) {
            CardBoxTitle(name: PortsCardContent.name, symbol: "cable.connector")
        } content: {
            PortsCardContent(ports: ports, isRemote: project.isRemote, layout: layout)
        }
        .task(id: project.id) {
            guard !project.isRemote else { return }
            await SystemSamplers.shared.ports(of: project.id, in: appState).use(appState: appState, windowState: windowState)
        }
    }
}

struct PortsCardContent: View {
    /// The most rows of a card (design 021 §1). The height of its size can
    /// hold fewer.
    static let maximumRows = 10

    /// Nil before the first read.
    let ports: [ListeningPort]?
    let isRemote: Bool
    let layout: SystemCardLayout

    static var name: String {
        CardNames.title(of: CardOffer.ports.id, extensionCard: nil)
    }

    static func address(_ port: ListeningPort) -> String {
        "http://localhost:\(port.number)"
    }

    /// The name, with the first `maximumRows` ports: VoiceOver also hears
    /// the ports that a small card has no room for.
    static func accessibilityLabel(_ ports: [ListeningPort]) -> String {
        guard !ports.isEmpty else { return name }
        let numbers = ports.prefix(maximumRows).map { String($0.number) }.formatted(.list(type: .and))
        return String(localized: "Ports: \(numbers)", comment: "Ports card: the accessibility label, for example Ports: 3000 and 5173")
    }

    /// The line of a remote project: whole where the card is wide enough.
    static func remoteLine(_ layout: SystemCardLayout) -> String {
        layout == .small
            ? CardReasonView.notAvailable
            : remoteText
    }

    static var remoteText: String {
        String(localized: "Not available for a remote project", comment: "Ports card: the card shows no port of a remote project")
    }

    var body: some View {
        if isRemote {
            CardReasonView(line: Self.remoteLine(layout), text: Self.remoteText)
        } else if let ports {
            if ports.isEmpty {
                CardReasonView(
                    line: String(localized: "No open ports", comment: "Ports card: nothing listens (keep it short)"),
                    text: String(localized: "No process in the panes of this project listens on a port.")
                )
            } else {
                PortRows(ports: Array(ports.prefix(Self.maximumRows)), showsProcess: layout != .small)
            }
        }
    }
}

/// As many ports as the card's height holds, as the rows of an extension
/// card (`ExtensionCardRows`), with no "N More" row.
struct PortRows: View {
    let ports: [ListeningPort]
    let showsProcess: Bool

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
                PortRow(port: port, showsProcess: showsProcess)
            }
        }
    }
}

/// A port, and the name of its process at the trailing edge. A click opens
/// the address. The row under the pointer has a fill, so that it looks
/// clickable (Ethan, UI review 1319). The hover comes from `RowHoverTracker`,
/// never `.onHover`, and changes only the opacity of the fill. A card that
/// runs nothing (`StillCard`) shows no fill.
struct PortRow: View {
    let port: ListeningPort
    let showsProcess: Bool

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
        let address = PortsCardContent.address(port)
        Button {
            if let url = URL(string: address) { openURL(url) }
        } label: {
            HStack(spacing: 8) {
                Text(verbatim: String(port.number))
                    .monospacedDigit()
                    .layoutPriority(1)
                Spacer(minLength: 4)
                if showsProcess {
                    Text(verbatim: port.process)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .padding(ExtensionCardRow.insets)
            .padding(.horizontal, Self.overhang)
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
    }
}
