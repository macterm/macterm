import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "AppState+SessionRestart")

/// Restart Session (design/002, option A): a session keeps the build that
/// started it, so after an update some tabs run an older build. The tab
/// shows a badge, and this command gives each such session a new shell of
/// the new build, in the same folder. It ends the old shell, so it runs
/// only when the user asks, and it asks first when a program runs.
extension AppState {
    /// Whether the pane's session runs an older build: a v2 session of an
    /// older server (`outdatedSessions`), or a v1 session that this launch
    /// keeps (`KeptV1Sessions`).
    func runsOutdatedSession(_ pane: Pane) -> Bool {
        guard !pane.isRemote, let session = pane.sessionName else { return false }
        return outdatedSessions.contains(session) || keptV1Sessions.names.contains(session)
    }

    /// The panes of `tab` whose session runs an older build.
    func outdatedPanes(in tab: TerminalTab) -> [Pane] {
        tab.splitRoot.allPanes().filter(runsOutdatedSession)
    }

    /// Whether a session of `tab` runs an older build.
    func tabRunsOlderSession(_ tab: TerminalTab) -> Bool {
        !outdatedPanes(in: tab).isEmpty
    }

    /// Whether the pane shows the badge: its session runs an older build.
    /// One rule over the panes of every project of the model, so a pane of
    /// the quick terminal or of a desktop widget shows it as a pane of a
    /// project tab does (Ethan, feedback 2026-11-23).
    func showsOutdatedSessionBadge(_ pane: Pane) -> Bool {
        runsOutdatedSession(pane) && model.locate(pane: pane.id) != nil
    }

    /// The folder of the new pane of a restart. For a v1 pane, it is the
    /// folder of the v1 shell: a kept pane has a program in front, whose
    /// folder can be another one or unreadable (research 0983 section 4).
    func restartFolder(of pane: Pane) -> String {
        if runsKeptV1Session(pane), let shell = pane.sessionShell,
           let folder = V1Sessions.shellWorkingDirectory(shellPID: shell.pid)
        {
            return folder
        }
        return pane.liveLocalWorkingDirectory() ?? pane.projectPath
    }

    /// The help of the Outdated pill of the pane.
    func outdatedSessionHelp(_ pane: Pane) -> String {
        if runsKeptV1Session(pane) {
            return String(localized: """
            This session is from an older version of Macterm. Programs in it can fail to open \
            protected folders, such as Documents. Click to restart it in a new shell.
            """)
        }
        return String(localized: """
        This session is from an older version of Macterm. \
        Click to restart it.
        """)
    }

    /// Whether the pane shows a v1 session that this launch keeps. A program
    /// in it that asks for a protected folder after the update can be
    /// refused, and a restart gives it a shell that can ask (research 0983
    /// section 3).
    func runsKeptV1Session(_ pane: Pane) -> Bool {
        guard !pane.isRemote, let session = pane.sessionName else { return false }
        return keptV1Sessions.names.contains(session)
    }

    /// The badge's click: restart this pane's session.
    func requestRestartSession(of pane: Pane) {
        guard let (projectID, tab) = model.locate(pane: pane.id) else { return }
        requestRestartSessions(tabID: tab.id, projectID: projectID, paneID: pane.id)
    }

    /// The older panes that a restart covers: all of the tab, or one pane.
    private func panesToRestart(in tab: TerminalTab, paneID: UUID?) -> [Pane] {
        let olds = outdatedPanes(in: tab)
        guard let paneID else { return olds }
        return olds.filter { $0.id == paneID }
    }

    /// Restart the older sessions of a tab. A busy pane (a program in front)
    /// asks first: the restart ends that program.
    func requestRestartSessions(tabID: UUID, projectID: UUID, paneID: UUID? = nil) {
        guard let tab = model.tabs(of: projectID).first(where: { $0.id == tabID }) else { return }
        let panes = panesToRestart(in: tab, paneID: paneID)
        guard !panes.isEmpty else { return }
        guard panes.contains(where: paneNeedsConfirmClose) else {
            restartSessions(tabID: tabID, projectID: projectID, paneID: paneID)
            return
        }
        present(PendingDialog(
            kind: .restartSessions(tabID: tabID, projectID: projectID, paneID: paneID),
            title: String(localized: "Restart running processes?"),
            message: String(localized: "A process is still running in this session. Restarting the session ends it."),
            confirmTitle: String(localized: "Restart"),
            host: .mainWindow
        ) { [weak self] in self?.restartSessions(tabID: tabID, projectID: projectID, paneID: paneID) })
    }

    /// Replace each older pane of the tab with a new pane in the folder
    /// where the old shell is (`pane.replace`). The tab keeps its shape,
    /// focus and zoom. The old pane leaves the model, and the server ends
    /// its session with its shell. The server does not know a v1 session, so
    /// the app ends it (`SessionClient.endV1Sessions`) after the replace.
    func restartSessions(tabID: UUID, projectID: UUID, paneID: UUID? = nil) {
        guard let tab = model.tabs(of: projectID).first(where: { $0.id == tabID }) else { return }
        let olds = panesToRestart(in: tab, paneID: paneID)
        guard !olds.isEmpty else { return }
        logger.info("restarting \(olds.count, privacy: .public) older session(s)")
        var fresh: [Pane] = []
        var endedV1: [String] = []
        for old in olds {
            let pane = Pane(
                projectPath: restartFolder(of: old),
                projectID: old.projectID,
                sessionSlug: old.sessionSlug
            )
            let v1 = runsKeptV1Session(old)
            guard writer.paneReplace(old.id, with: pane) else { continue }
            if let session = old.sessionName {
                outdatedSessions.remove(session)
                if v1 {
                    keptV1Sessions.remove(session)
                    endedV1.append(session)
                }
            }
            fresh.append(pane)
        }
        if !endedV1.isEmpty {
            // A session that does not end stays with no pane until the sweep
            // of the leftover v1 sessions (issue 0993).
            Task { [sessionClient] in
                if await !sessionClient.endV1Sessions(endedV1) {
                    logger.error("restart: could not end v1 session(s) \(endedV1.joined(separator: ","), privacy: .public)")
                }
            }
        }
        for pane in fresh {
            warmIfUnrendered(pane, in: tab)
        }
        persistState()
    }
}
