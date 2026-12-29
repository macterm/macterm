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

/// One host of the bar: one line, two in a narrow window, three in the
/// narrowest. The name of the host gives way first, but it keeps enough room
/// to tell two hosts apart. Connect keeps its whole title. The state has one
/// size. In the narrowest window it can take a second line, but it breaks only
/// between two words.
struct LostHostRow: View {
    let name: String
    let badge: Pane.RemoteLinkBadge
    let connect: () -> Void

    /// The least room that the name has beside another part of the row. With
    /// less, it gets a line of its own.
    private static let nameWidth: CGFloat = 100

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                state.fixedSize()
                host(least: Self.nameWidth)
                button
            }
            VStack(alignment: .leading) {
                state.fixedSize()
                HStack {
                    host(least: Self.nameWidth)
                    button
                }
            }
            VStack(alignment: .leading) {
                state.fixedSize()
                host(least: 0)
                button
            }
            // No room for the symbol: the title says the state. A title
            // that is too long takes a second line, never a smaller font.
            VStack(alignment: .leading) {
                titles
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minWidth: Self.width(ofLongestWordIn: Pane.RemoteLinkBadge.allCases.map(\.title)))
                host(least: 0)
                button
            }
        }
    }

    /// The room that the state needs so that no word breaks. The row is never
    /// narrower. Chinese has no spaces, so a Chinese title
    /// is one word here and stays on one line.
    nonisolated static func width(ofLongestWordIn titles: [String]) -> CGFloat {
        let font = NSFont.preferredFont(forTextStyle: .body)
        return titles
            .flatMap { $0.split(separator: " ") }
            .map { NSAttributedString(string: String($0), attributes: [.font: font]).size().width.rounded(.up) }
            .max() ?? 0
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
            titles
        }
    }

    /// Room for each title, so the name does not move either.
    private var titles: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Pane.RemoteLinkBadge.allCases, id: \.self) { title in
                Text(verbatim: title.title)
                    .opacity(title == badge ? 1 : 0)
                    .accessibilityHidden(title != badge)
            }
        }
    }

    private func host(least width: CGFloat) -> some View {
        Text(verbatim: name)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(idealWidth: width, maxWidth: .infinity, alignment: .leading)
    }

    private var button: some View {
        Button("Connect", action: connect).fixedSize()
    }
}
