import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "BellBadge")

/// The Dock badge for unacknowledged bells — `bell-features = attention`'s
/// second half (the first, the dock bounce, is `GhosttyCallbacks.ringBell`).
///
/// The badge is never written from the ring itself. It is DERIVED from the
/// panes' session flags (`Pane.attention.bell`) by `syncDockBadge`, which runs
/// when the flags change, when the config reloads (the feature may have come
/// or gone), and at every structural save (a closed tab leaves the count).
/// That is what lets a config reload that drops `attention` clear a badge
/// that is already up, with no code path that knows about "clearing" at all.
///
/// What counts as seen is Macterm's rule for the done badge, not ghostty's
/// (ghostty clears at the next key or focus gain). A bell in the focused
/// pane of the active tab of the active app is seen when it rings
/// (`markSeenIfActive`). Other bells clear as the done badge does: the pane
/// gets the focus or input, or it is the focused pane at a tab selection or
/// when the app comes to the front.
extension AppState {
    /// A pane's flags changed. Mark the pane seen if the user looks at it
    /// (the focused pane of the shown tab), then derive the badge. The clear
    /// comes back here with no flags set, so the badge never shows a bell
    /// that the user saw.
    func paneAttentionDidChange(paneID: UUID) {
        if let projectID = activeProjectID {
            markSeenIfActive(paneID: paneID, projectID: projectID)
        }
        markSeenIfInKeyPanel(paneID: paneID)
        syncDockBadge()
    }

    /// No window draws the quick terminal or a desktop widget (their
    /// projects are hidden, `sidebar: none`), so `markSeenIfActive` does not
    /// find their panes. The focused pane of the quick terminal, or the pane
    /// of the widget that the user edits, is seen while its panel is key.
    /// The app does not have to be active. The pane of a locked widget is
    /// seen at each change of its flags: a locked widget shows no done or
    /// failed mark (issue 0517). A `.done` state is the `unseen` flag, so
    /// the clear ends it too.
    func markSeenIfInKeyPanel(paneID: UUID) {
        if let quick = adoptedQuickTerminal,
           quick.focusedPaneID == paneID,
           let pane = quick.splitRoot?.findPane(id: paneID)
        {
            if paneIsInKeyWindow(pane) { pane.markSeen() }
            return
        }
        guard let widget = desktopWidgets.first(where: { $0.pane?.id == paneID }),
              let pane = widget.pane,
              editingDesktopWidgetID != widget.id || paneIsInKeyWindow(pane)
        else { return }
        pane.markSeen()
    }

    /// The app came to the front or a window became key: the user now looks
    /// at the focused pane of the tab that the key window shows. Ghostty
    /// clears the bell of the key window's focused surface at
    /// `windowDidBecomeKey` in the same way. The other panes of the tab keep
    /// their marks.
    func markActiveTabSeenOnActivation() {
        guard let projectID = activeProjectID,
              let pane = model.activeTab(of: projectID)?.focusedPane
        else { return }
        markSeenIfActive(paneID: pane.id, projectID: projectID)
    }

    /// Re-derive the badge from every tab of every project of the model (the
    /// pinned tabs included — they ring like any other) and write it only
    /// when it changed. A tab shown in two windows counts once.
    func syncDockBadge() {
        let features = bellFeatures()
        let count = BellBadge.tabCount(model.allTabs.map(\.tab))
        let label = BellBadge.label(bellTabCount: count, features: features)
        guard label != dockBadgeLabel else { return }
        let text = label ?? "none"
        logger.debug("dock badge: \(text, privacy: .public) (\(count, privacy: .public) ringing tabs)")
        dockBadgeLabel = label
        dockBadgeWriter(label)
    }
}
