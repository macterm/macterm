import AppKit
import os
import UniformTypeIdentifiers

private let logger = Logger(subsystem: appBundleID, category: "Markdown")

/// Opening a Markdown file in a pane (design/019 §3). Every action that
/// shows a file calls `openMarkdown`, so the actions cannot put the pane in
/// different places.
extension AppState {
    /// The file types that a Markdown pane shows. Nothing else.
    nonisolated static let markdownExtensions: Set<String> = ["md", "markdown"]

    nonisolated static func isMarkdown(_ url: URL) -> Bool {
        markdownExtensions.contains(url.pathExtension.lowercased())
    }

    /// Shows the Markdown file at `path` in a pane of `projectID`, with the
    /// rule of Return in Files:
    /// - A pane of the tab that shows the file already gets the focus. A
    ///   file in another tab gets a new pane here: Macterm does not move the
    ///   user to another tab.
    /// - Else a split beside `paneID` (a click) or the focused pane, along
    ///   its longer side.
    /// - Else, when the project has no tab, or with `newTab`, a new tab.
    ///
    /// The file is on this Mac. With `onHost`, it is on the host of the pane
    /// `paneID` (a ⌘-click in a remote pane).
    ///
    /// `placement` replaces the longer side (CLI `preview open
    /// --direction`). With `focus` false, nothing is selected, and a pane
    /// that shows the file already keeps the focus where it is.
    ///
    /// Returns the pane that shows the file, or nil when the server refused
    /// or the file is not Markdown.
    @discardableResult
    func openMarkdown(
        _ path: String,
        projectID: UUID,
        beside paneID: UUID? = nil,
        onHost: Bool = false,
        newTab: Bool = false,
        placement: (direction: SplitDirection, position: SplitPosition)? = nil,
        focus: Bool = true
    ) -> UUID? {
        guard Self.isMarkdown(URL(fileURLWithPath: path)), let project = model.project(projectID) else { return nil }
        let tab = newTab ? nil : paneID.flatMap { model.locate(pane: $0)?.tab } ?? model.activeTab(of: projectID)
        if let tab {
            let host = onHost ? paneID.flatMap { tab.splitRoot.findPane(id: $0) }?.remoteDestination : nil
            if let open = tab.splitRoot.allPanes().first(where: { $0.markdownFile == path && $0.remoteDestination == host }) {
                logger.info("open: \(path, privacy: .public) shows in pane \(open.id, privacy: .public)")
                if focus {
                    focusPane(open.id, projectID: projectID)
                    let quick = QuickTerminalService.shared
                    if quick.splitState.splitRoot?.findPane(id: open.id) != nil {
                        quick.refocusPane(open.id)
                    } else {
                        restoreFocusToActivePane()
                    }
                }
                return open.id
            }
            if let target = paneID.flatMap({ tab.splitRoot.findPane(id: $0) }) ?? tab.focusedPane {
                // The new pane takes the host of the pane beside it. A file
                // of this Mac beside a remote pane takes its own folder.
                let isLocalBesideRemote = target.isRemote && !onHost
                let pane = Pane(
                    projectPath: isLocalBesideRemote ? (path as NSString).deletingLastPathComponent : target.projectPath,
                    projectID: projectID,
                    sessionSlug: target.sessionSlug,
                    markdown: path
                )
                let id = writer.paneSplit(
                    tab: tab.id,
                    target: target.id,
                    new: pane,
                    direction: placement?.direction ?? SplitDirection.auto(for: displayedSize(of: target)),
                    position: placement?.position ?? .second,
                    focus: focus
                )
                logger.info("open: \(path, privacy: .public) beside pane \(target.id, privacy: .public)")
                // As `splitPane` does: a tab that no window shows gets the
                // document's view off-screen, so its previews have a picture.
                if !focus, id != nil { warmIfUnrendered(pane, in: tab) }
                persistState()
                return id
            }
        }
        let pane = Pane(projectPath: project.hasFolder ? project.path : "", projectID: projectID, markdown: path)
        guard let tab = writer.tabCreate(in: projectID, root: .pane(pane), focus: focus) else { return nil }
        logger.info("open: \(path, privacy: .public) in a new tab")
        if !focus { warmIfUnrendered(pane, in: tab) }
        persistState()
        return pane.id
    }

    /// Open Markdown Pane…: the system's open panel, in the folder of the
    /// focused pane, then `openMarkdown` in the active project. With no
    /// project, or a remote one (the file is on this Mac), the file opens in
    /// a scratch tab.
    func previewMarkdownFile() {
        let current = activeProjectID.flatMap { model.project($0) }
        let local = current.flatMap { $0.isSelectable && !$0.isRemote ? $0 : nil }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = Self.markdownExtensions.compactMap { UTType(filenameExtension: $0) }
        let folder = local.flatMap { focusedPane(for: $0.id)?.liveLocalWorkingDirectory() }
            ?? local.flatMap { $0.hasFolder ? $0.path : nil }
        if let folder { panel.directoryURL = URL(fileURLWithPath: folder, isDirectory: true) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let path = url.path(percentEncoded: false)
        if let local {
            openMarkdown(path, projectID: local.id)
        } else if let scratch = ensureScratchProject() {
            activeProjectID = scratch
            openMarkdown(path, projectID: scratch, newTab: true)
        }
    }
}
