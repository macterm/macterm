/// A host that lost panes of one project run on: what the bar of the project
/// screen shows, and what its Connect button does (`LostHostsBar`).
@MainActor
struct LostHost: Identifiable {
    let host: RemoteHost
    /// The name of the host, with no user, as the sidebar row has it.
    let name: String
    /// The panes that show the signs of a lost connection.
    private(set) var panes: [Pane]

    nonisolated var id: String { host.destination }

    /// The hosts of the lost panes, each one time, in the order of the panes.
    /// A pane that never asked for its host is not lost.
    static func hosts(of panes: [Pane]) -> [LostHost] {
        var found: [LostHost] = []
        for pane in panes where pane.looksRemoteLinkLost {
            guard let host = pane.linkHost, case let .remote(_, name, _) = pane.remoteSpec else { continue }
            if let index = found.firstIndex(where: { $0.host === host }) {
                found[index].panes.append(pane)
            } else {
                found.append(LostHost(host: host, name: name, panes: [pane]))
            }
        }
        return found
    }

    /// A try runs, or a request asks the host over its quiet link.
    var badge: Pane.RemoteLinkBadge {
        host.isReconnectingFiles || panes.contains(where: \.isRemoteReconnecting) ? .reconnecting : .lost
    }

    /// What a key in each lost pane does: connect at once, past the backoff,
    /// and the login may ask. A pane that shows a file takes no such key: its
    /// own Connect runs, with no install question, as for the other panes of the
    /// host. A host on a quiet link is asked over it first.
    func connect() {
        for pane in panes where pane.isRemoteLinkLost {
            if let session = pane.sessionName { host.retry(session) }
        }
        if panes.contains(where: { $0.sessionName == nil && $0.isRemoteLinkLost }) {
            Task { await host.connectForFiles(installs: false) }
        } else {
            host.checkQuietLink(prompts: true)
        }
    }
}
