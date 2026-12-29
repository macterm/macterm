import Foundation

/// The actions that make projects, tabs and panes (`project.new`, `tab.new`,
/// `pane.new`, `grid`), and the two that change what a window shows
/// (`window.select`, `pane.reveal`). Each one answers only ids: the CLI reads
/// the rows from the model (design/011, 0640).
extension AppActions {
    /// `project create`: always a new project, also for a folder that a
    /// project already has. A remote spec (`[user@]host:dir`, #104) is kept
    /// as it is, and is made only when its folder is on the host
    /// (`RemoteHosts.checkFolder`, 0358). The host check is last, so a bad
    /// name never connects.
    func createProject(_ args: MactermProtocol.ProjectNew.Args) async throws -> Project {
        let rawPath = args.path
        guard !rawPath.isEmpty else {
            throw Failure(code: "invalid_args", message: "project.create requires a path")
        }
        guard let parsed = ProjectPath.parse(rawPath) else {
            throw Failure(code: "invalid_args", message: "\"\(rawPath)\" is not an absolute or ~-prefixed path")
        }
        let canonical: String
        switch parsed {
        case .local:
            canonical = ProjectPath.canonicalLocal(rawPath)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: canonical, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw Failure(code: "not_found", message: "no directory at \(canonical)")
            }
        case .remote:
            canonical = rawPath
        }
        // An empty `--name` is an error, not "no name": an unset shell
        // variable gives it, and leaving the option out already says "no
        // name".
        let name = args.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let name {
            guard !name.isEmpty else {
                throw Failure(code: "invalid_args", message: "project name cannot be empty")
            }
            try Self.checkName(name)
        }
        let parent = try args.parent.map { try resolveParent($0) }
        #if DEBUG
        // `--skip-folder-check`: the e2e suite's project on a host that never answers.
        let checksFolder = !args.skipFolderCheck
        #else
        let checksFolder = true
        #endif
        if checksFolder, case let .remote(user, host, directory) = parsed {
            let destination = HostCommands.destination(user: user, host: host)
            switch await checkRemoteFolder(directory, destination) {
            case .exists:
                break
            case .missing:
                throw Failure(code: "not_found", message: "no path at \(canonical)")
            case .notDirectory:
                throw Failure(code: "not_found", message: "\(canonical) is not a directory")
            case .unreachable:
                throw Failure(code: "unavailable", message: "cannot connect to \(destination)")
            }
        }
        // The parent can go while the host check waits.
        if let parent, projectStore.row(parent.id) == nil {
            throw Failure(code: "not_found", message: "project \"\(parent.name)\" was removed")
        }
        guard let project = projectStore.create(
            name: name ?? (canonical as NSString).lastPathComponent,
            path: canonical,
            parent: parent?.id
        )
        else {
            throw Failure(code: "unavailable", message: "the server refused the project")
        }
        if args.select {
            appState.selectProject(project)
        }
        return project
    }

    /// What `project create` says to a name that `Project.nameRefusal`
    /// refuses: the app's own refusal (`Project.separatorMessage`,
    /// `PinnedTabs.reservedNameMessage`, `ScratchTabs.reservedNameMessage`),
    /// in English and the CLI's quotes.
    private static func checkName(_ name: String) throws {
        let message: String
        if Project.hasSeparator(name) {
            message = "a project name cannot contain \">\""
        } else if PinnedTabs.reservesName(name) {
            message = "\"\(PinnedTabs.name)\" is a reserved name for the pinned tabs"
        } else if ScratchTabs.reservesName(name) {
            message = "\"\(ScratchTabs.name)\" is a reserved name for the tabs without a project"
        } else {
            return
        }
        throw Failure(code: "invalid_args", message: message, hint: "select another name")
    }

    /// `tab new`. With `focus` false, nothing is selected (`AppState.createTab`).
    func createTab(_ args: MactermProtocol.TabNew.Args) throws -> UUID {
        let project = try resolveProject(args.project)
        guard let tabID = appState.createTab(
            projectID: project.id,
            projects: projectStore.projects,
            command: args.run.map(PaneStartCommand.typed),
            focus: args.focus
        )
        else {
            throw Failure(code: "unavailable", message: "tab creation failed")
        }
        return tabID
    }

    /// `pane split`. With `focus` false, nothing is selected (`AppState.splitPane`).
    func splitPane(_ args: MactermProtocol.PaneNew.Args) throws -> UUID {
        let selectors = PaneSelectors(project: args.project, tab: args.tab, pane: args.pane, session: args.session)
        let (project, projectTabs) = try resolveProjectTabs(selectors)
        let target = try resolvePane(selectors, in: projectTabs)
        let placement = try splitPlacement(args.direction, relativeTo: target.pane)
        guard let newID = appState.splitPane(
            target.pane.id,
            direction: placement.direction,
            position: placement.position,
            projectID: project.id,
            projectDirectory: project.path,
            command: args.run.map(PaneStartCommand.typed),
            focus: args.focus
        )
        else {
            throw Failure(code: "unavailable", message: "split failed")
        }
        return newID
    }

    /// `preview open` (design/019 §3): the file in a pane of a local
    /// project, at the place that `AppState.openMarkdown` gives every action.
    /// A project with no tab gets a new tab. With `focus` false, nothing is
    /// selected.
    func openPreview(_ args: MactermProtocol.PreviewOpen.Args) throws -> UUID {
        let path = try Self.previewFile(args.file)
        let selectors = PaneSelectors(project: args.project, tab: args.tab, pane: args.pane, session: args.session)
        let (project, projectTabs) = try resolveProjectTabs(selectors)
        let remote = Failure(
            code: "invalid_args",
            message: "\(project.name) is a remote project, and preview open shows files of this Mac",
            hint: "use --project to name a local project"
        )
        guard !project.isRemote else { throw remote }
        // A session that names no pane here is the CLI's own pane in
        // another project: an empty project still gets its first tab.
        let names = [args.tab, args.pane].compactMap(\.self).filter { !$0.isEmpty }
        let opened: UUID?
        if projectTabs.tabs.isEmpty, names.isEmpty {
            try Self.checkDirection(args.direction)
            opened = appState.openMarkdown(path, projectID: project.id, newTab: true, focus: args.focus)
        } else {
            let target = try resolvePane(selectors, in: projectTabs)
            // The new pane takes the host of the pane beside it, and the file
            // is on this Mac. Pinned and Scratch Tabs hold remote panes too.
            guard !target.pane.isRemote else {
                throw Failure(
                    code: "invalid_args",
                    message: "that pane is on a remote host, and preview open shows files of this Mac",
                    hint: "use --pane to name a local pane"
                )
            }
            opened = try appState.openMarkdown(
                path,
                projectID: project.id,
                beside: target.pane.id,
                placement: splitPlacement(args.direction, relativeTo: target.pane),
                focus: args.focus
            )
        }
        guard let opened else {
            throw Failure(code: "unavailable", message: "preview open failed")
        }
        return opened
    }

    /// The words of `--direction`, for a place that has no pane to split.
    private static func checkDirection(_ direction: String?) throws {
        guard let direction, !["right", "left", "down", "up", "auto"].contains(direction) else { return }
        throw Failure(code: "invalid_args", message: "direction must be right, left, down, up, or auto")
    }

    /// The file of `preview open`: an absolute path to a regular Markdown
    /// file that exists. The CLI sends an absolute path. The app checks the file, so
    /// that `api call` gets the same checks.
    nonisolated static func previewFile(_ file: String) throws -> String {
        guard file.hasPrefix("/") else {
            throw Failure(code: "invalid_args", message: "the file must be an absolute path", hint: "use a path that starts with /")
        }
        // No directory hint: a URL that reads the disk adds a slash to a folder.
        let path = URL(filePath: file, directoryHint: .notDirectory).standardizedFileURL.path(percentEncoded: false)
        // `stat` follows a link. The view reads only a regular file: a FIFO
        // or a device with a Markdown name is refused here, not in the pane.
        var info = stat()
        guard stat(path, &info) == 0 else {
            let code = errno
            guard code == ENOENT || code == ENOTDIR else {
                throw Failure(code: "unavailable", message: "cannot read \(path): \(String(cString: strerror(code)))")
            }
            throw Failure(code: "not_found", message: "no file at \(path)")
        }
        // A folder or a FIFO can have a Markdown name: each gets its own
        // text, because the hint about the name would be wrong for it.
        switch info.st_mode & S_IFMT {
        case S_IFREG: break
        case S_IFDIR: throw Failure(code: "invalid_args", message: "\(path) is a folder", hint: "name a file in the folder")
        default: throw Failure(code: "invalid_args", message: "\(path) is not a regular file")
        }
        guard AppState.isMarkdown(URL(filePath: path, directoryHint: .notDirectory)) else {
            throw Failure(
                code: "invalid_args",
                message: "\(path) is not a Markdown file",
                hint: "open a file that ends in .md or .markdown"
            )
        }
        return path
    }

    /// The axis and the side of the new pane, from `--direction`.
    private func splitPlacement(
        _ direction: String?,
        relativeTo pane: Pane
    ) throws -> (direction: SplitDirection, position: SplitPosition) {
        switch direction ?? "auto" {
        case "right": return (.horizontal, .second)
        case "left": return (.horizontal, .first)
        case "down": return (.vertical, .second)
        case "up": return (.vertical, .first)
        case "auto":
            // The longer axis of the pane as the key window draws it, as
            // `AppState.autoSplitPane` does. A pane that no window drew
            // measures zero and splits horizontally. The new pane comes after
            // the target.
            return (SplitDirection.auto(for: appState.displayedSize(of: pane)), .second)
        default:
            throw Failure(code: "invalid_args", message: "direction must be right, left, down, up, or auto")
        }
    }

    /// `grid RxC`: the new panes, in the order of the tab.
    func makeGrid(_ args: MactermProtocol.Grid.Args) throws -> [UUID] {
        // Each side first, so that the product cannot overflow.
        let cellCap: UInt32 = 16
        guard args.rows <= cellCap, args.columns <= cellCap else {
            throw Failure(code: "invalid_args", message: "grid caps at \(cellCap) cells")
        }
        guard args.rows >= 1, args.columns >= 1, args.rows * args.columns > 1 else {
            throw Failure(code: "invalid_args", message: "grid requires rows×cols with at least 2 cells")
        }
        guard args.rows * args.columns <= cellCap else {
            throw Failure(code: "invalid_args", message: "grid caps at \(cellCap) cells")
        }
        let selectors = PaneSelectors(project: args.project, tab: args.tab, pane: args.pane, session: args.session)
        let (project, projectTabs) = try resolveProjectTabs(selectors)
        let target = try resolvePane(selectors, in: projectTabs)
        let created = appState.makeGrid(
            target.pane.id,
            rows: Int(args.rows),
            columns: Int(args.columns),
            projectID: project.id,
            projectDirectory: project.path,
            command: args.run.map(PaneStartCommand.typed)
        )
        guard !created.isEmpty else {
            throw Failure(code: "unavailable", message: "grid produced no panes")
        }
        return created
    }

    /// `project select` and `tab select`, with the ids that the CLI found in
    /// the model. `--window` acts on that window, else on the key window.
    func select(_ args: MactermProtocol.WindowSelect.Args) throws {
        let project = try resolveProject(appState.model.uuid(args.project).uuidString)
        if let tabID = args.tab {
            let tab = try resolveTab(appState.model.uuid(tabID).uuidString, in: ProjectTabs(id: project.id, model: appState.model))
            if let window = try resolveWindow(args.window) {
                appState.selectTab(tab.id, projectID: project.id, in: window)
            } else {
                appState.selectTab(tab.id, projectID: project.id)
            }
            return
        }
        guard project.isSelectable else {
            throw Failure(code: "invalid_args", message: "no window shows \(project.name)")
        }
        // A hidden project has no project screen (issue 1362).
        guard appState.windowCanShow(project) else {
            throw Failure(
                code: "invalid_args",
                message: "\(project.name) has no tab, so no window shows it",
                hint: "make a tab with `macterm tab new --project \(project.alias ?? project.id.uuidString)`"
            )
        }
        if project.sidebar == .top {
            // The pinned project has its own selection path: one selection
            // for every window.
            appState.selectPinnedProject()
        } else if !project.isTreeProject {
            try appState.selectProject(project, in: resolveWindow(args.window))
        } else {
            try appState.showProjectScreen(project, in: resolveWindow(args.window))
        }
    }

    /// `pane focus`: select the pane, its tab and its window, as a click
    /// does. With a direction, the pane is the origin, and the focus goes to
    /// its neighbor that way (`nearestPane`, as the focus keybinds). No
    /// neighbor is not an error: the pane keeps the focus, and the caller
    /// sees that the answer is its own pane (a vim-tmux-navigator keymap at
    /// the edge). Gives the wire id of the pane that got the focus.
    func reveal(_ args: MactermProtocol.PaneReveal.Args) throws -> String {
        guard let origin = appState.model.pane(appState.model.uuid(args.id)) else {
            throw Failure(code: "not_found", message: "No pane of the app has this id.")
        }
        let projectID = origin.projectID
        guard let tab = appState.model.tabs(of: projectID).first(where: { $0.splitRoot.findPane(id: origin.id) != nil }) else {
            throw Failure(code: "not_found", message: "No pane of the app has this id.")
        }
        var pane = origin
        if let direction = args.direction {
            let focus: PaneFocusDirection = switch direction {
            case .left: .left
            case .down: .down
            case .up: .up
            case .right: .right
            }
            if let neighbor = tab.splitRoot.nearestPane(from: pane.id, direction: focus),
               let resolved = tab.splitRoot.findPane(id: neighbor)
            {
                pane = resolved
            }
        }
        appState.navigateToPane(pane.id, projectID: projectID)
        return appState.model.wire(pane.id)
    }
}
