import AppKit
import os

private let logger = Logger(subsystem: appBundleID, category: "TextFiles")

/// Opening a text file in the user's terminal editor (`$VISUAL`, else
/// `$EDITOR`; Settings → General → Opening Text Files picks a split or a tab) — a
/// ⌘-click on a path in a pane, or a file opened WITH Macterm from Finder,
/// the Dock or `open -a` (`FinderServiceProvider`). With
/// `Preferences.previewMarkdownFiles` on, a Markdown file of either kind,
/// or one that Files or CLI `open` opens, shows in a Markdown pane
/// (`openPreviewedMarkdown`).
///
/// Macterm is the file's editor only where the user made it so: `Info.plist`
/// declares text files at `Alternate` rank, so it is never anyone's default
/// until Finder's Get Info → Open with → Change All names it. Any other clicked file
/// therefore goes to its default app, whatever that is; only when that app is
/// Macterm does the click skip the round trip through Launch Services, which
/// is what keeps the line number — no other app can be told one.
extension AppState {
    /// A ⌘-click on a link in `pane`. Returns false for anything that isn't an
    /// existing local file — a URL, a path that names nothing, any link in a
    /// remote pane other than a Markdown file (the file is on the host) —
    /// which the caller hands to the system opener exactly as before.
    ///
    /// With `Preferences.previewMarkdownFiles` on, a Markdown file shows in a
    /// Markdown pane beside `pane`, at its top: the pane has no lines, so a line in the
    /// link is dropped. A desktop widget has no place for a split, so its
    /// click opens the file as any other text file.
    func openClickedLink(_ text: String, in pane: Pane, projects: [Project]) -> Bool {
        guard let parsed = FileLink.parse(text) else { return false }
        if pane.isRemote { return openClickedHostFile(parsed.path, in: pane) }
        let anchor = editorAnchor(for: pane)
        let link = parsed.resolved(against: (anchor?.pane ?? pane).liveLocalWorkingDirectory())
        guard TextFileOpening.isRegularFile(link.path) else { return false }
        if anchor != nil, let projectID = model.locate(pane: pane.id)?.projectID,
           openPreviewedMarkdown(link.path, inProject: projectID, beside: pane.id) != nil
        { return true }
        let url = URL(fileURLWithPath: link.path)
        guard opensTextFileHere(url) else {
            // Another app opens it, and none can be told a line.
            logger.info("link: opening \(link.path, privacy: .public) with its default app")
            openWithDefaultApp(url)
            return true
        }
        let placed = openTextFile(
            link.path,
            line: link.line,
            beside: pane,
            projects: projects,
            anchor: anchor
        )
        if !placed {
            // A desktop widget's pane has no split or tab to put an editor
            // in: open it the way Finder would have.
            appDelegate?.finderServices.openTextFiles([link.path], line: link.line)
        }
        return true
    }

    /// A ⌘-click on a Markdown path in a remote pane: the host's file, in a
    /// Markdown pane beside the clicked one (design/019 §3). Any other file
    /// has no viewer. A desktop widget has no place for a split.
    private func openClickedHostFile(_ path: String, in pane: Pane) -> Bool {
        guard Self.isMarkdown(URL(fileURLWithPath: path)), let target = RemoteHosts.Target(pane), editorAnchor(for: pane) != nil
        else { return false }
        if path.hasPrefix("/") {
            openHostFile(RemoteFile.path(path, in: "/"), beside: pane.id)
            return true
        }
        let reported = pane.sessionDirectory ?? SurfaceRegistry.shared.view(of: pane)?.currentPwd
        let pid = pane.hostShellPID
        let id = pane.id
        Task { [weak self] in
            let file = await Self.hostPath(
                path,
                reported: reported,
                process: {
                    guard let pid else { return nil }
                    return await RemoteHosts.shared.processFolder(pid: pid, destination: target.destination)
                },
                expand: { await RemoteHosts.shared.expand($0, destination: target.destination) }
            )
            guard let file else {
                logger.info("link: no folder on the host for \(path, privacy: .public)")
                return NSSound.beep()
            }
            self?.openHostFile(file, beside: id)
        }
        return true
    }

    /// The absolute path on the host of a path that is not absolute. It
    /// starts at the home folder (`~`), at the folder of the shell's
    /// process, or at the folder that the shell reported, in this order. A
    /// report can be old: a shell without the integration sends none after a
    /// `cd`. nil when the host gives no folder: another folder can have a
    /// file with the same name.
    static func hostPath(
        _ path: String,
        reported: String?,
        process: () async -> String?,
        expand: (String) async -> String?
    ) async -> String? {
        var full = path
        if !path.hasPrefix("~") {
            guard let folder = await process() ?? reported, folder.hasPrefix("/") else { return nil }
            full = folder + "/" + path
        } else {
            guard let expanded = await expand(path) else { return nil }
            full = expanded
        }
        return RemoteFile.path(full, in: "/")
    }

    private func openHostFile(_ path: String, beside paneID: UUID) {
        guard let projectID = model.locate(pane: paneID)?.projectID else { return }
        openMarkdown(path, projectID: projectID, beside: paneID, onHost: true)
    }

    /// Open `path` in a new pane of `projectID` — a split of its focused pane
    /// or a tab of its own, per the setting. The Finder path, after
    /// `FinderServiceProvider` has chosen and selected the project.
    @discardableResult
    func openTextFile(_ path: String, line: Int?, inProject projectID: UUID, projects: [Project]) -> UUID? {
        let placement = textFilePlacement()
        let env = TextFileEditor.environment(path: path, line: line)
        logger.info("open: \(path, privacy: .public) in project \(projectID, privacy: .public)")
        if placement == .split,
           let pane = focusedPane(for: projectID),
           let projectDirectory = configuredProjectDirectory(projectID: projectID, projects: projects)
        {
            return splitPane(
                pane.id,
                direction: SplitDirection.auto(for: displayedSize(of: pane)),
                projectID: projectID,
                projectDirectory: projectDirectory,
                command: .script(TextFileEditor.typedCommand),
                env: env
            )
        }
        guard let tabID = createTab(
            projectID: projectID,
            projects: projects,
            command: .script(TextFileEditor.typedCommand),
            env: env
        )
        else { return nil }
        return model.tab(tabID)?.focusedPaneID
    }

    /// A file that Finder, the Dock or `open -a` opens with Macterm, in
    /// `projectID`: a Markdown pane when `Preferences.previewMarkdownFiles` is
    /// on and the file is Markdown (`openPreviewedMarkdown`), else the editor
    /// (`openTextFile`). Returns the new pane.
    @discardableResult
    func openFileOpenedWithMacterm(_ path: String, inProject projectID: UUID, projects: [Project]) -> UUID? {
        openPreviewedMarkdown(path, inProject: projectID)
            ?? openTextFile(path, line: nil, inProject: projectID, projects: projects)
    }

    /// The one test of `Preferences.previewMarkdownFiles`, for a file opened
    /// with Macterm, a Files pick, a ⌘-click (`beside` is the clicked pane) and
    /// CLI `open` (which also gives `newTab`, `placement` and `focus`): with
    /// the setting on, a Markdown file shows in a Markdown pane of `projectID`
    /// (`openMarkdown`). Returns nil when the setting is off, the file is not
    /// Markdown or the server refused the pane; the caller then opens it as
    /// any other text file, so the file still opens.
    func openPreviewedMarkdown(
        _ path: String,
        inProject projectID: UUID,
        beside paneID: UUID? = nil,
        newTab: Bool = false,
        placement: (direction: SplitDirection, position: SplitPosition)? = nil,
        focus: Bool = true
    ) -> UUID? {
        guard previewsMarkdownFiles(), Self.isMarkdown(URL(fileURLWithPath: path)) else { return nil }
        logger.info("open: \(path, privacy: .public) in a Markdown pane")
        guard let pane = openMarkdown(
            path,
            projectID: projectID,
            beside: paneID,
            newTab: newTab,
            placement: placement,
            focus: focus
        )
        else {
            logger.info("open: no Markdown pane for \(path, privacy: .public), it opens as a text file")
            return nil
        }
        return pane
    }

    /// Open in Editor of a pane that shows a Markdown file (design/019 §2):
    /// the terminal editor, where a ⌘-click on another text file puts it.
    /// A file on a host opens in the editor of the host. What's New does not
    /// open: it is a file in the bundle, and a save would change the signed app.
    func openInEditor(_ path: String, from pane: Pane, projects: [Project]) {
        guard !pane.showsWhatsNew else { return }
        if pane.isRemote {
            if !openInHostEditor(path, from: pane, projects: projects) { NSSound.beep() }
            return
        }
        let placed = openTextFile(path, line: nil, beside: pane, projects: projects, anchor: editorAnchor(for: pane))
        if !placed { NSSound.beep() }
    }

    /// The editor of the host, in a remote pane where a local one would be.
    /// Only a project on the same host gets a tab: a tab of another project
    /// would start on another machine.
    private func openInHostEditor(_ path: String, from pane: Pane, projects: [Project]) -> Bool {
        guard let line = TextFileEditor.typedCommand(hostPath: path), let anchor = editorAnchor(for: pane) else { return false }
        let command = PaneStartCommand.script(line)
        switch anchor {
        case let .projectTab(projectID, pane):
            var isOnHost = false
            if case let .remote(user, host, _)? = model.project(projectID).flatMap({ ProjectPath.remote(from: $0.path) }) {
                isOnHost = HostCommands.destination(user: user, host: host) == pane.remoteDestination
            }
            if textFilePlacement() == .tab, isOnHost, !showsPinnedRecords(projectID) {
                return createTab(projectID: projectID, projects: projects, command: command) != nil
            }
            // With no folder, the split takes the host and the folder of the
            // pane.
            return splitPane(
                pane.id,
                direction: SplitDirection.auto(for: displayedSize(of: pane)),
                projectID: projectID,
                command: command
            ) != nil
        case let .quickTerminal(pane):
            return QuickTerminalService.shared.splitState.autoSplit(paneID: pane.id, command: command) != nil
        }
    }

    /// Where an editor opened from `pane` lands: the pane in a project of a
    /// window, or a quick terminal pane. nil for a pane in neither: a
    /// desktop widget's.
    private enum EditorAnchor {
        case projectTab(projectID: UUID, pane: Pane)
        case quickTerminal(Pane)

        var pane: Pane {
            switch self {
            case let .projectTab(_, pane),
                 let .quickTerminal(pane): pane
            }
        }
    }

    private func editorAnchor(for pane: Pane) -> EditorAnchor? {
        guard let (projectID, tab) = model.locate(pane: pane.id), let project = model.project(projectID),
              let found = tab.splitRoot.findPane(id: pane.id)
        else { return nil }
        if project.isSelectable { return .projectTab(projectID: projectID, pane: found) }
        return project.alias == QuickTerminalService.alias ? .quickTerminal(found) : nil
    }

    /// Returns false when `anchor` is nil — nowhere to put the editor.
    private func openTextFile(
        _ path: String,
        line: Int?,
        beside clicked: Pane,
        projects: [Project],
        anchor: EditorAnchor?
    ) -> Bool {
        let placement = textFilePlacement()
        let env = TextFileEditor.environment(path: path, line: line)
        let command = PaneStartCommand.script(TextFileEditor.typedCommand)
        // The size of the pane's view picks the axis of the split.
        let direction = SplitDirection.auto(for: displayedSize(of: clicked))
        switch anchor {
        case let .projectTab(projectID, pane):
            logger.info("link: \(path, privacy: .public) beside pane \(pane.id, privacy: .public)")
            // A pinned tab's editor always splits: a tab born pinned is
            // pinned for good, and quitting the editor would leave it behind
            // as a dimmed, unloaded row.
            if placement == .tab, !showsPinnedRecords(projectID) {
                return createTab(projectID: projectID, projects: projects, command: command, env: env) != nil
            }
            let projectDirectory = configuredProjectDirectory(projectID: projectID, projects: projects)
                ?? pane.projectPath
            return splitPane(
                pane.id,
                direction: direction,
                projectID: projectID,
                projectDirectory: projectDirectory,
                command: command,
                env: env
            ) != nil
        case let .quickTerminal(pane):
            // One tab, so always a split.
            logger.info("link: \(path, privacy: .public) beside quick terminal pane")
            return QuickTerminalService.shared.splitState.autoSplit(paneID: pane.id, command: command, env: env) != nil
        case nil:
            return false
        }
    }
}

/// The file-system and Launch Services reads behind `openClickedLink`.
enum TextFileOpening {
    static func isRegularFile(_ path: String) -> Bool {
        guard path.hasPrefix("/") else { return false }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    /// Whether Launch Services would hand `url` to this app — compared by
    /// bundle identifier, so a debug build defers to the installed Macterm
    /// the user chose rather than claiming its files.
    static func isDefaultApp(for url: URL) -> Bool {
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: url),
              let ours = Bundle.main.bundleIdentifier
        else { return false }
        return Bundle(url: app)?.bundleIdentifier == ours
    }
}
