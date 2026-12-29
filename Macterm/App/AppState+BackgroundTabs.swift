import AppKit
import CoreGraphics
import Foundation

/// The size of the tabs that no window shows (`BackgroundTabLayout`,
/// `PaneAreas`).
extension AppState {
    /// A window's pane area has `size` (`PaneAreaReporter`), whether it shows
    /// a tab, the project screen or no project. When the size settles, every
    /// tab that no window shows takes its size again.
    func paneAreaChanged(_ size: CGSize, project projectID: UUID?, in window: WindowState) {
        // A window holds its claims until its first area settles, and claims
        // then (`holdsClaims`).
        let heldClaims = !paneAreas.isSettled(window.id) || holdsClaims(window.id)
        paneAreas.report(size, project: projectID, window: window.id) { [weak self] in
            // Not in the geometry callback of SwiftUI: a layout changes
            // observed state (the previews).
            DispatchQueue.main.async {
                self?.layOutBackgroundTabs()
                self?.releaseHeldWarmsWhenSettled()
                if heldClaims { self?.windowStoppedHoldingClaims(window.id) }
            }
        }
    }

    /// Lay out each tab that no window shows, of each project that a window
    /// can show, at its size in the area of `PaneAreas`.
    func layOutBackgroundTabs() {
        layOutBackgroundTabs(model.projects.filter(\.isSelectable).flatMap { model.tabs(of: $0.id) })
    }

    /// Lay out the tabs of `tabIDs` that no window shows: tabs whose tree,
    /// zoom or project changed in a batch (`ModelMirror.onTabsChanged`).
    func layOutBackgroundTabs(ids tabIDs: Set<UUID>) {
        let tabs = model.projects.filter(\.isSelectable).flatMap { model.tabs(of: $0.id) }
        layOutBackgroundTabs(tabs.filter { tabIDs.contains($0.id) })
    }

    /// The old pictures of a pane that got a new size have the old size, so
    /// they go. A card then waits for new pictures, as for a tab with no
    /// picture.
    private func layOutBackgroundTabs(_ tabs: [TerminalTab]) {
        for tab in tabs {
            guard let projectID = model.projectID(ofTab: tab.id), !isShown(tab, in: projectID),
                  let area = paneArea(forProject: projectID)
            else { continue }
            let resized = layOutBackgroundTab(tab, area)
            if !resized.isEmpty { _ = tabCycler.forgetPreviews(of: resized) }
        }
    }

    /// A terminal window was minimized, restored or hidden. Its pane area
    /// counts only while the window is visible (`PaneAreas.counts`).
    func terminalWindowVisibilityChanged(_ nsWindow: NSWindow?) {
        guard let nsWindow, windowRegistry.state(for: nsWindow) != nil else { return }
        layOutBackgroundTabs()
    }

    /// The size of `pane` in its tab, for a tab that no window shows. Nil
    /// before a window settled its pane area.
    func backgroundPaneSize(of pane: Pane) -> CGSize? {
        guard let tab = model.tabs(of: pane.projectID).first(where: { $0.splitRoot.findPane(id: pane.id) != nil }),
              let area = paneArea(forProject: pane.projectID)
        else { return nil }
        return BackgroundTabLayout.paneSizes(of: tab, in: area)[pane.id]
    }

    /// Width over height of the pane area of `window` now, for the preview
    /// cards. Nil before the window reported its size.
    func paneAreaAspect(in window: WindowState) -> CGFloat? {
        paneAreas.current(in: window.id).map { $0.width / $0.height }
    }

    private func paneArea(forProject projectID: UUID) -> CGSize? {
        paneAreas.area(forProjectShownIn: windows.filter { $0.activeProjectID == projectID }.map(\.id))
    }
}
