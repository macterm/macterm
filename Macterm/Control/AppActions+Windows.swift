import Foundation

/// The actions on what only the app has: windows (#345), desktop widgets,
/// the palette files, the tutorial and the layout files.
extension AppActions {
    // MARK: - Windows

    func windowList() -> [MactermProtocol.WindowInfo] {
        zip(1..., appState.windows).map { index, window in
            MactermProtocol.WindowInfo(
                index: UInt32(index),
                id: window.id.uuidString,
                projectId: window.activeProjectID?.uuidString,
                // What the titlebar and the Window menu show for the window.
                project: window.activeProjectID.flatMap { appState.model.project($0)?.name },
                focused: appState.keyWindowID == window.id,
                sidebarWidth: window.sidebarWidth,
                tabId: window.activeProjectID.flatMap { appState.selectedTab(for: $0, in: window)?.id.uuidString },
                mirrored: window.activeProjectID == nil ? nil : appState.showsTabOfEarlierWindow(window)
            )
        }
    }

    func windowNew() {
        appState.requestNewWindow()
        // Under `macos-hidden` there is no Dock tile and no ⌘-Tab entry, so a
        // new window that is not active cannot get keys. Only this request
        // activates: the restore of windows does not, because a launch at
        // login must not take the focus.
        MacosHidden.activateForWindowRequest()
    }

    /// Make a window key, as a click on it does, so that the leadership and
    /// the mirrors follow it.
    func windowFocus(_ selector: String?) throws {
        guard let window = try resolveWindow(selector) else {
            throw Failure(code: "invalid_args", message: "window.focus requires a window selector")
        }
        appState.focusWindow(window)
    }

    /// With no `--window`, the window that `window list` calls focused. It
    /// comes from `AppState`'s registry, not `NSApp.keyWindow`, which is nil
    /// while the app is not active: the state of a call from another
    /// terminal.
    func windowClose(_ selector: String?) throws {
        try appState.closeWindow(resolveWindow(selector))
    }

    // MARK: - Desktop widgets

    func widgetList() -> [MactermProtocol.WidgetInfo] {
        zip(1..., appState.desktopWidgets).map(widgetInfo)
    }

    private func widgetInfo(index: Int, widget: DesktopWidget) -> MactermProtocol.WidgetInfo {
        MactermProtocol.WidgetInfo(
            index: UInt32(index),
            id: widget.id.uuidString,
            name: widget.name,
            session: widget.pane?.sessionName ?? "",
            size: widget.span.description,
            columns: UInt32(widget.span.columns),
            rows: UInt32(widget.span.rows),
            editing: appState.editingDesktopWidgetID == widget.id,
            x: widget.topLeft.x,
            y: widget.topLeft.y,
            command: widget.command
        )
    }

    private func widgetSpan(_ raw: String?) throws -> DesktopWidgetSpan? {
        guard let raw else { return nil }
        guard let span = DesktopWidgetSpan(parsing: raw) else {
            throw Failure(
                code: "invalid_args",
                message: "unknown widget size \"\(raw)\" (expected a grid span COLUMNSxROWS, for example 3x2)"
            )
        }
        return span
    }

    /// Locked and centered, as one made from the menu. With no `--size`,
    /// the default size of Settings → Widgets.
    func widgetNew(_ args: MactermProtocol.WidgetNew.Args) throws -> MactermProtocol.WidgetInfo {
        let span = try widgetSpan(args.size)
        let command = args.run.flatMap { $0.isEmpty ? nil : $0 }
        let name = args.name.flatMap { $0.isEmpty ? nil : $0 }
        let widget = appState.createDesktopWidget(span: span, name: name, command: command)
        return widgetInfo(index: appState.desktopWidgets.count, widget: widget)
    }

    func widgetSet(_ args: MactermProtocol.WidgetSet.Args) throws -> MactermProtocol.WidgetInfo {
        let (index, widget) = try resolveWidget(args.widget)
        if let span = try widgetSpan(args.size) {
            appState.setDesktopWidgetSpan(span, id: widget.id)
        }
        return widgetInfo(index: index, widget: widget)
    }

    /// Unlock a widget, as its Edit menu item does. Refused while another
    /// widget is in edit, which the user locks first.
    func widgetEdit(_ selector: String) throws -> MactermProtocol.WidgetInfo {
        let (index, widget) = try resolveWidget(selector)
        guard appState.beginEditingDesktopWidget(id: widget.id) else {
            throw Failure(code: "busy", message: "another widget is being edited", hint: "lock it first: `macterm widget done`")
        }
        return widgetInfo(index: index, widget: widget)
    }

    /// Lock the widget that is in edit. With none, nothing changes.
    func widgetDone() {
        appState.endEditingDesktopWidget()
    }

    /// Refused with `busy` while a process runs in the widget, with no
    /// dialog: no person is there to click it.
    func widgetRemove(_ args: MactermProtocol.WidgetRemove.Args) throws {
        let (_, widget) = try resolveWidget(args.widget)
        if !args.force, appState.desktopWidgetNeedsConfirmRemove(id: widget.id) {
            throw Failure(code: "busy", message: "a process is still running in this widget", hint: "pass --force to remove it anyway")
        }
        appState.removeDesktopWidget(id: widget.id)
    }

    // MARK: - Palettes and the tutorial

    /// `palette list`: every file of the palettes folder, read again when a
    /// file changed since the last read, with the error of each file that
    /// does not parse and the problems of a file that reads
    /// (`CustomPaletteStore.Entry.iconProblems`). An agent runs it after it writes a
    /// palette.
    func paletteList() -> [MactermProtocol.PaletteInfo] {
        appState.customPalettes.reloadIfChanged()
        return appState.customPalettes.entries.map { entry in
            let chord = PaletteHotkeys.shared.selectedShortcutString(paletteID: entry.id)
            return MactermProtocol.PaletteInfo(
                id: entry.id,
                file: entry.fileURL.path(percentEncoded: false),
                name: entry.palette?.name,
                description: entry.palette?.description,
                keybind: HotkeyRegistry.parseShortcut(chord) == nil ? nil : chord,
                error: entry.failure.map(EnglishErrorText.describe),
                problems: entry.iconProblems.isEmpty ? nil : entry.iconProblems
            )
        }
    }

    /// `macterm tutor`. The app renders it, because the text has the user's
    /// live keybinds (`Tutorial`).
    func tutorRender(_ args: MactermProtocol.TutorRender.Args) throws -> MactermProtocol.TutorRender.Result {
        let raw = args.topic ?? Tutorial.Topic.project.rawValue
        guard let topic = Tutorial.Topic(rawValue: raw) else {
            throw Failure(
                code: "invalid_args",
                message: "unknown tutorial topic \"\(raw)\"",
                hint: "known topics: " + Tutorial.Topic.allCases.map(\.rawValue).joined(separator: ", ")
            )
        }
        return .init(topic: topic.rawValue, text: Tutorial.render(topic: topic, styled: args.styled))
    }

    // MARK: - Layout files

    /// `layout apply`. A change that closes panes waits for a click in the
    /// GUI. Here `force` confirms it, and without `force` the dialog goes
    /// away and the action answers `busy`: no person is there to click it.
    func layoutApply(_ args: MactermProtocol.LayoutApply.Args) async throws {
        let project = try resolveProject(args.project)
        try requireFolder(project, verb: "layout apply")
        guard !appState.isApplyingLayout(project.id) else {
            throw Failure(
                code: "busy",
                message: "another apply of this layout still reads the panes",
                hint: "run the command again"
            )
        }
        if let error = await appState.applyLayout(project: project) {
            throw Failure(code: "not_found", message: EnglishErrorText.describe(error))
        }
        if appState.isLayoutApplyPending {
            if args.force {
                // It shows its own toast.
                appState.confirmPendingDialog()
            } else {
                appState.dismissPendingDialog()
                var message = "applying would close panes and end their processes"
                if let why = appState.layoutApplyUnread { message += ". " + String(english: why.sentence) }
                throw Failure(
                    code: "busy",
                    message: message,
                    hint: "re-run with --force to apply anyway"
                )
            }
        } else {
            // The panes on screen changed: say so, as the palette command and
            // `layout save` do.
            appState.presentToast(String(localized: "Layout applied"))
        }
    }

    @discardableResult
    func layoutSave(_ args: MactermProtocol.LayoutSave.Args) async throws -> MactermProtocol.LayoutSave.Result {
        let project = try resolveProject(args.project)
        try requireFolder(project, verb: "layout save")
        var left: [LeftOutCommand] = []
        let error = await appState.saveLayout(project: project, siblingProjects: projectStore.projects) { left = $0 }
        if let error {
            throw Failure(code: "unavailable", message: EnglishErrorText.describe(error))
        }
        return .init(unwritten: left.isEmpty ? nil : left.map { String(english: $0.resource) })
    }

    /// A project with no folder (pinned, scratch) has no layout file. A save
    /// would write a file for the home folder, which an apply on any project
    /// in the home folder then reads, and an apply with `force` would replace
    /// the pinned tabs.
    private func requireFolder(_ project: Project, verb: String) throws {
        guard !project.hasFolder else { return }
        throw Failure(
            code: "invalid_args",
            message: "\(verb) does not apply to \(pathName(project)). It has no folder and no layout file",
            hint: "pass --project with a project that has a folder"
        )
    }
}
