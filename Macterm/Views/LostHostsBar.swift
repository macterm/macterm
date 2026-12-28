import SwiftUI

/// The bar at the bottom of a project screen while panes of the project have
/// no connection to their host: the state, the name of the host and Connect.
/// The project screen has no pane to press a key in, so the button does what
/// that key does (`LostHost.connect`). One row for each host: a tab that
/// came from another project can have a host of its own.
struct LostHostsBar: View {
    let project: Project

    @Environment(AppState.self)
    private var appState

    var body: some View {
        let hosts = LostHost.hosts(of: appState.model.tabs(of: project.id).flatMap { $0.splitRoot.allPanes() })
        if !hosts.isEmpty {
            VStack(spacing: 0) {
                Divider()
                ForEach(hosts) { LostHostRow(name: $0.name, badge: $0.badge, connect: $0.connect) }
                    // In line with the buttons above the bar.
                    .padding(.horizontal, CardScreenBar.inset)
                    .padding(.vertical, 10)
            }
            .background(.bar)
        }
    }
}

/// One host of the bar: one line, or two when the window is narrow. The name
/// of the host gives way first. Connect keeps its whole title, and the state
/// breaks only between words.
struct LostHostRow: View {
    let name: String
    let badge: Pane.RemoteLinkBadge
    let connect: () -> Void

    /// The room that the name gets before the row takes two lines.
    private static let nameWidth: CGFloat = 60

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                state.fixedSize()
                host
                button
            }
            VStack(alignment: .leading) {
                state
                HStack {
                    host
                    button
                }
            }
        }
    }

    private var state: some View {
        HStack {
            // The spinner is over the place of the symbol, so the text does
            // not move when a try starts or ends.
            Image(systemName: "network.slash")
                .foregroundStyle(.red)
                .opacity(badge == .lost ? 1 : 0)
                .overlay {
                    if badge == .reconnecting {
                        ProgressView().controlSize(.small)
                    }
                }
                .accessibilityHidden(true)
            // Room for each title, so the name does not move either.
            ZStack(alignment: .leading) {
                ForEach(Pane.RemoteLinkBadge.allCases, id: \.self) { title in
                    Text(verbatim: title.title)
                        .opacity(title == badge ? 1 : 0)
                        .accessibilityHidden(title != badge)
                }
            }
        }
    }

    private var host: some View {
        Text(verbatim: name)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(idealWidth: Self.nameWidth, maxWidth: .infinity, alignment: .leading)
    }

    private var button: some View {
        Button("Connect", action: connect).fixedSize()
    }
}
