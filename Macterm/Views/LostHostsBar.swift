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
                ForEach(hosts) { LostHostRow(lost: $0) }
                    // In line with the buttons above the bar.
                    .padding(.horizontal, CardScreenBar.inset)
                    .padding(.vertical, 10)
            }
            .background(.bar)
        }
    }
}

private struct LostHostRow: View {
    let lost: LostHost

    var body: some View {
        HStack {
            // The spinner is over the place of the symbol, so the text does
            // not move when a try starts or ends.
            Image(systemName: "network.slash")
                .foregroundStyle(.red)
                .opacity(lost.badge == .lost ? 1 : 0)
                .overlay {
                    if lost.badge == .reconnecting {
                        ProgressView().controlSize(.small)
                    }
                }
                .accessibilityHidden(true)
            Text(verbatim: lost.badge.title)
            Text(verbatim: lost.name)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button("Connect") { lost.connect() }
        }
    }
}
