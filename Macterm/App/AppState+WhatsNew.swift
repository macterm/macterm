import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "WhatsNew")

/// What's New in Macterm (design 019 §6, §7): the file opens as a pinned
/// tab (Ethan, issue 1010), at the update to v2 and from Help → What's New
/// in Macterm. Under the document, a bar offers to end the old sessions
/// on the user's hosts.
extension AppState {
    // MARK: - Open

    /// The launch rule (`WhatsNew.launchAction`), from `MainWindow`'s launch
    /// task after the restore. A launch whose import failed, or whose model
    /// did not read, decides nothing: the next launch is the update.
    ///
    /// When the open fails, the launch records `WhatsNew.notShownVersion`,
    /// so the next launch opens the file. With no window yet, the first
    /// window that becomes key opens it.
    func openWhatsNewAtLaunchIfNeeded() {
        guard !v1ImportFailed, !snapshotLoadFailed else { return }
        switch WhatsNew.launchAction(seen: whatsNewStore.seenVersion, freshInstall: isFreshInstall) {
        case .nothing:
            return
        case .record:
            whatsNewStore.recordSeen(WhatsNew.version)
        case .open:
            logger.info("open at launch: version \(WhatsNew.version, privacy: .public)")
            guard !showWhatsNew() else { return }
            logger.error("open at launch failed: the next launch tries again")
            whatsNewStore.recordSeen(WhatsNew.notShownVersion)
            opensWhatsNewAtKeyWindow = keyWindow == nil && windows.isEmpty
        }
    }

    /// The launch seeded the first run, and its import found no v1 file.
    var isFreshInstall: Bool { seededFreshInstall && !importedV1Files }

    /// The open that the launch could not do, when a window becomes key.
    func openPendingWhatsNew() {
        guard opensWhatsNewAtKeyWindow else { return }
        opensWhatsNewAtKeyWindow = false
        showWhatsNew()
    }

    /// Shows What's New in the key window. A tab that shows it already is
    /// selected, and so is a pinned row that declares it. Else a new pinned
    /// tab shows it, selected, and the window goes back to what it showed
    /// when that tab closes (`WindowState.tabOfItsOwn`). The version is
    /// recorded when the pane is in the model. Returns false when the server
    /// refused the tab.
    @discardableResult
    func showWhatsNew() -> Bool {
        guard let window = keyWindow ?? windows.first else { return false }
        if let (projectID, tab) = model.allTabs.first(where: { $0.tab.splitRoot.allPanes().contains(where: \.showsWhatsNew) }),
           let project = model.project(projectID)
        {
            showTab(tab.id, of: project, in: window)
            whatsNewStore.recordSeen(WhatsNew.version)
            return true
        }
        if let record = pinnedRecords.first(where: { WhatsNew.isWhatsNew($0.declaration) }) {
            selectPinnedTab(record.id)
            whatsNewStore.recordSeen(WhatsNew.version)
            return true
        }
        guard let pinned = ensurePinnedProject() else { return false }
        let earlierProjectID = window.activeProjectID
        let earlierTabID = earlierProjectID.flatMap { selectedTab(for: $0, in: window)?.id }
        let earlierShowedProjectScreen = window.showsProjectScreen
        let pane = Pane(projectPath: "", projectID: pinned, markdown: Pane.whatsNewFile)
        guard let tab = writer.tabCreate(in: pinned, root: .pane(pane)) else { return false }
        window.tabOfItsOwn = WindowState.TabOfItsOwn(
            tabID: tab.id,
            earlierProjectID: earlierProjectID,
            earlierTabID: earlierTabID,
            earlierShowedProjectScreen: earlierShowedProjectScreen
        )
        whatsNewStore.recordSeen(WhatsNew.version)
        // The save gives the tab its pinned record (`syncPinnedRecordsWithModel`).
        persistState()
        selectPinnedTab(tab.id)
        return true
    }

    /// A close of a pinned tab that shows only What's New removes its
    /// record: the tab does not stay as a row that a launch starts again.
    /// The live tab decides; the declaration decides only for a row with no
    /// live tab.
    func closesPinnedTabForGood(_ tabID: UUID) -> Bool {
        guard let record = pinnedRecord(tabID) else { return false }
        guard let tab = model.tab(tabID) else { return WhatsNew.isWhatsNew(record.declaration) }
        return Self.showsOnlyWhatsNew(tab)
    }

    /// A tab of one pane that shows What's New.
    static func showsOnlyWhatsNew(_ tab: TerminalTab) -> Bool {
        let panes = tab.splitRoot.allPanes()
        return panes.count == 1 && panes[0].showsWhatsNew
    }

    /// A What's New pinned tab that another path closed (the CLI, another
    /// client) loses its record too. Run at each save, before the records
    /// follow the model.
    func forgetClosedWhatsNewRecords() {
        let live = Set(pinnedTabs.filter(Self.showsOnlyWhatsNew).map(\.id))
        for id in liveWhatsNewPinnedTabIDs.subtracting(live) where model.tab(id) == nil {
            removePinnedRecord(forTab: id)
        }
        liveWhatsNewPinnedTabIDs = live
    }

    // MARK: - The return to the earlier tab

    /// The windows that show `tabID` and opened it on its own, with what
    /// each showed before. A record of a tab that closes while its window
    /// shows something else goes, with no return.
    func windowsReturning(from tabID: UUID, projectID: UUID) -> [(WindowState, WindowState.TabOfItsOwn)] {
        var result: [(WindowState, WindowState.TabOfItsOwn)] = []
        for window in windows {
            guard let own = window.tabOfItsOwn, own.tabID == tabID else { continue }
            window.tabOfItsOwn = nil
            if window.activeProjectID == projectID, selectedTab(for: projectID, in: window)?.id == tabID {
                result.append((window, own))
            }
        }
        return result
    }

    /// Shows in `window` what it showed before a tab of its own: that tab,
    /// else the project screen of that project. Nothing when the project is
    /// gone, or is a hidden project with no tab: the window keeps what the
    /// close showed.
    func showEarlierSelection(_ earlier: WindowState.TabOfItsOwn, in window: WindowState) {
        // A hidden project with no tab has no screen: the window keeps what
        // the close showed (issue 1362).
        guard let projectID = earlier.earlierProjectID, let project = model.project(projectID),
              windowCanShow(project)
        else { return }
        if earlier.earlierShowedProjectScreen, project.isTreeProject {
            showProjectScreen(project, in: window)
        } else if let tabID = earlier.earlierTabID, model.tabs(of: projectID).contains(where: { $0.id == tabID }) {
            showTab(tabID, of: project, in: window)
        } else if window === keyWindow {
            showLastTab(of: project)
        }
    }

    // MARK: - End Old Sessions

    /// The v1 sessions of remote panes, read from the v1 files one time.
    var v1HostSessions: [V1HostSessions.Host] {
        if let v1HostSessionHosts { return v1HostSessionHosts }
        let hosts = readV1HostSessions()
        v1HostSessionHosts = hosts
        return hosts
    }

    private func readV1HostSessions() -> [V1HostSessions.Host] {
        let (rows, failed) = ProjectStore.readV1(fileURL: v1ProjectsURL)
        let tabs = v1TabsStore.load()
        guard !failed, !v1TabsStore.loadFailed else { return [] }
        let valid = Set(rows.map(\.id)).union([ModelConversion.V1.scratchID])
        var loaded = V1TabsSerializer.withoutRepeatedSessions(tabs, validIDs: valid)
        loaded.workspaces.removeAll { !valid.contains($0.projectID) }
        return V1HostSessions.hosts(in: loaded, zmxPaths: V1HostSessions.zmxPaths(projectsURL: v1ProjectsURL))
    }

    /// The bar of What's New shows: old sessions on hosts exist, and the
    /// user did not end them.
    var showsEndOldSessionsBar: Bool {
        !whatsNewStore.endedHostSessions && !v1HostSessions.isEmpty
    }

    /// End Old Sessions: the bar goes away at once, and the sessions end in
    /// the background, one host after the other. A host that did not end
    /// its sessions gets a toast. Closing the pane ends nothing.
    @discardableResult
    func endOldHostSessions() -> Task<Void, Never>? {
        guard showsEndOldSessionsBar else { return nil }
        let hosts = v1HostSessions
        whatsNewStore.recordEndedHostSessions()
        let run = endV1HostSessionsRun
        return Task { [weak self] in
            let failed = await V1HostSessions.end(hosts, run: run)
            guard let self, !failed.isEmpty else { return }
            presentToast(
                String(localized: "Macterm could not end the old sessions on \(failed.joined(separator: ", "))"),
                subtitle: String(localized: "They continue to run on the host.")
            )
        }
    }
}
