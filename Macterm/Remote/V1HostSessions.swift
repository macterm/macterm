import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "V1HostSessions")

/// The v1 zmx sessions on remote hosts, and their end, for the box "End old
/// sessions on your hosts" of the What's New sheet (design/002 Decision,
/// issue 0198).
///
/// Only a name that a v1 pane saved (`workspaces_v3.json`) ends, on the host
/// of that pane, with the host's zmx: `zmx kill <name>`, as v1 ended a remote
/// pane's session. The v2 server keeps its sessions apart from zmx
/// (design/007), so no v2 session matches. A name that is not one plain word
/// ends nothing (fail closed).
///
/// Migration code: remove it with the v1 readers (design/010 §9).
enum V1HostSessions {
    /// The v1 sessions of one host, and the zmx that v1 used there.
    struct Host: Equatable {
        /// The ssh destination: `user@host` or `host`.
        var destination: String
        /// The project's `zmxPath` of v1. nil: `zmx` from `PATH`.
        var zmxPath: String?
        var names: [String]
    }

    /// The v1 `zmxPath` of each project path in `projects.json`, row by
    /// row: a row that does not read is skipped. A file that is not there
    /// or does not read gives none, and the host's `zmx` from `PATH` is used.
    static func zmxPaths(projectsURL: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: projectsURL),
              let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
        else { return [:] }
        var paths: [String: String] = [:]
        for row in rows {
            guard let path = row["path"] as? String,
                  let zmx = (row["zmxPath"] as? String)?.trimmingCharacters(in: .whitespaces), !zmx.isEmpty
            else { continue }
            paths[ProjectPath.normalizedForStorage(path)] = zmx
        }
        return paths
    }

    /// The v1 sessions of remote panes in `loaded`, grouped by host and
    /// zmx, in the order of the file. Every section counts: the tabs of the
    /// projects, the pinned tabs, the quick terminal and the widgets.
    static func hosts(in loaded: V1TabsStore.Loaded, zmxPaths: [String: String]) -> [Host] {
        var tabs = loaded.workspaces.flatMap(\.tabs)
        tabs += loaded.pinned.compactMap(\.live)
        if let quick = loaded.quickTerminal { tabs.append(quick) }
        tabs += loaded.desktopWidgets.compactMap(\.tab)

        var hosts: [Host] = []
        for pane in tabs.flatMap({ panes(of: $0.splitRoot) }) {
            guard let name = pane.sessionName, isV1Name(name),
                  case let .remote(user, host, _)? = ProjectPath.remote(from: pane.projectPath)
            else { continue }
            let destination = HostCommands.destination(user: user, host: host)
            let zmxPath = zmxPaths[ProjectPath.normalizedForStorage(pane.projectPath)]
            if let index = hosts.firstIndex(where: { $0.destination == destination && $0.zmxPath == zmxPath }) {
                if !hosts[index].names.contains(name) { hosts[index].names.append(name) }
            } else {
                hosts.append(Host(destination: destination, zmxPath: zmxPath, names: [name]))
            }
        }
        return hosts
    }

    /// A name that v1 made (`macterm-<slug>-<hex>`) and that goes to the
    /// host as one plain word that no command reads as an option.
    static func isV1Name(_ name: String) -> Bool {
        name.hasPrefix("macterm-") && HostCommands.isArgument(name)
    }

    private static func panes(of node: SplitNodeSnapshot) -> [PaneSnapshot] {
        switch node {
        case let .pane(pane): [pane]
        case let .split(branch): panes(of: branch.first) + panes(of: branch.second)
        }
    }

    /// `$1` is the zmx (hex, `HostCommands.Scripts.hex`) or `-` for `zmx`
    /// from `PATH`; the rest are the names. Each `kill` runs on its own, in
    /// the background with no stdio, so a `kill` that hangs (a daemon of
    /// another zmx version) holds neither the next name nor the ssh command.
    /// A `kill` that fails (a session that ended, no zmx) is not an error:
    /// the script always ends with 0. It never sources a profile
    /// (`HostCommands.remoteEnvPreamble`).
    static let endScript = HostCommands.remoteEnvPreamble
        + "z=zmx; if [ \"$1\" != - ]; then " + HostCommands.hexFolder + " " + HostCommands.expandTilde + " z=$d; fi; "
        + "shift; for n in \"$@\"; do \"$z\" kill \"$n\" </dev/null >/dev/null 2>&1 & done; exit 0"

    /// The ssh command that ends `host`'s sessions, nil when a part is not
    /// safe to send (`HostCommands.command`).
    static func endCommand(_ host: Host) -> String? {
        let zmx = host.zmxPath.map(HostCommands.Scripts.hex) ?? "-"
        return HostCommands.command(endScript, [zmx] + host.names)
    }

    /// Runs a command on a host: `SSHConnections.run`, which may ask for the
    /// login. Tests hand in their own.
    typealias Run = @Sendable (_ destination: String, _ command: String) async throws -> Int32

    static let liveRun: Run = { destination, command in
        try await SSHConnections.shared.run(destination, command, timeout: .seconds(60)).status
    }

    /// Ends the sessions of each host, one host after the other, so that at
    /// most one login asks at a time. Returns the hosts that did not run the
    /// command (no answer, a cancelled login, an exit other than 0). They
    /// keep their sessions; the log says why.
    @discardableResult
    static func end(_ hosts: [Host], run: Run = liveRun) async -> [String] {
        var failed: [String] = []
        for host in hosts {
            guard let command = endCommand(host) else {
                logger.error("v1 host sessions: unsafe command for \(host.destination, privacy: .public); nothing ended")
                failed.append(host.destination)
                continue
            }
            do {
                let status = try await run(host.destination, command)
                if status != 0 { failed.append(host.destination) }
                logger.info("""
                v1 host sessions: \(host.names.count, privacy: .public) on \(host.destination, privacy: .public), \
                exit \(status, privacy: .public)
                """)
            } catch {
                logger.error("""
                v1 host sessions: \(host.destination, privacy: .public) failed: \
                \(EnglishErrorText.describe(error), privacy: .public)
                """)
                failed.append(host.destination)
            }
        }
        return failed
    }
}
