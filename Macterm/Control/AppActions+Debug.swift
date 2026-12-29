#if DEBUG
import AppKit
import Foundation

/// The Debug actions: the e2e suite and the user agent drive the app with
/// them, with no keyboard, mouse or screen. A Release build has none of
/// this file, and `AppActions.debugAnswer` answers `unknown_method`.
extension AppActions {
    /// The switch has a case for each method with `debug_only`, and no other,
    /// so the compiler ties the two lists.
    func debugAnswer(
        _ action: MactermProtocol.DebugAction,
        _ request: MactermProtocol.Request
    ) async throws -> MactermProtocol.Response {
        typealias Proto = MactermProtocol
        switch action {
        case .panePinch:
            let args = try decode(request, Proto.PanePinch.self)
            return try reply(request, Proto.PanePinch.self, .init(zoom: pinch(args)))
        case .panePassword:
            let args = try decode(request, Proto.PanePassword.self)
            return try reply(request, Proto.PanePassword.self, .init(password: password(args)))
        case .paneCopyMode:
            let args = try decode(request, Proto.PaneCopyMode.self)
            return try reply(request, Proto.PaneCopyMode.self, .init(copyMode: copyMode(args)))
        case .paneType:
            let args = try decode(request, Proto.PaneType.self)
            guard try debugView(args.id, remote: true).sendText(args.text) else {
                throw Failure(code: "refused", message: "The pane has no surface.")
            }
            return reply(request, Proto.PaneType.self, .init())
        case .paneReadOnly:
            let args = try decode(request, Proto.PaneReadOnly.self)
            try toggleReadOnly(args.id)
            return reply(request, Proto.PaneReadOnly.self, .init())
        case .paneRestart:
            let args = try decode(request, Proto.PaneRestart.self)
            return try reply(request, Proto.PaneRestart.self, .init(id: restartSession(args.id)))
        case .projectMemory:
            let args = try decode(request, Proto.ProjectMemory.self)
            return try reply(request, Proto.ProjectMemory.self, .init(memory: projectMemory(args)))
        case .paneCapture:
            let args = try decode(request, Proto.PaneCapture.self)
            let view = try debugView(args.id)
            let cell = try Self.cell(width: args.cellWidth, height: args.cellHeight)
            let frame = try await probe { try await PaneProbe.capture(view, to: args.path, fontSize: args.fontSize, cell: cell) }
            return reply(
                request,
                Proto.PaneCapture.self,
                .init(width: UInt32(frame.width), height: UInt32(frame.height), scale: frame.scale)
            )
        case .paneHit:
            let args = try decode(request, Proto.PaneHit.self)
            let hit = try await probe { try PaneProbe.hit(debugView(args.id), at: CGPoint(x: args.x, y: args.y)) }
            return reply(request, Proto.PaneHit.self, .init(text: hit.text, x: hit.x, y: hit.y))
        case .paneScroll:
            let args = try decode(request, Proto.PaneScroll.self)
            return try reply(request, Proto.PaneScroll.self, .init(scroll: scroll(args)))
        case .paneExplain:
            let args = try decode(request, Proto.PaneExplain.self)
            return try reply(request, Proto.PaneExplain.self, explain(args))
        case .paneQuickLook:
            let args = try decode(request, Proto.PaneQuickLook.self)
            return try reply(request, Proto.PaneQuickLook.self, quickLook(args))
        case .paneResize:
            let args = try decode(request, Proto.PaneResize.self)
            try resize(args)
            return reply(request, Proto.PaneResize.self, .init())
        case .hostConnect:
            let args = try decode(request, Proto.HostConnect.self)
            return try await reply(request, Proto.HostConnect.self, .init(host: hostConnect(args.host)))
        case .hostServer:
            let args = try decode(request, Proto.HostServer.self)
            return try await reply(request, Proto.HostServer.self, .init(server: hostServer(args.host)))
        case .hostDisconnect:
            let args = try decode(request, Proto.HostDisconnect.self)
            await SSHConnections.shared.disconnect(args.host)
            return reply(request, Proto.HostDisconnect.self, .init())
        }
    }

    /// The local pane of `session`.
    private func debugPane(_ session: String) throws -> Pane {
        guard let pane = appState.localPane(session: session) else {
            throw Failure(code: "not_found", message: "No pane of the app shows this session.")
        }
        return pane
    }

    /// The view of the pane that shows a session. `remote` also finds a
    /// remote pane, whose session is on its host: `pane type` types into it
    /// as the keyboard does.
    private func debugView(_ session: String, remote: Bool = false) throws -> GhosttyTerminalNSView {
        guard let pane = appState.localPane(session: session) ?? (remote ? appState.remotePane(session: session) : nil) else {
            throw Failure(code: "not_found", message: "No pane of the app shows this session.")
        }
        guard let view = SurfaceRegistry.shared.view(of: pane) else {
            throw Failure(code: "refused", message: "The pane has no view.")
        }
        return view
    }

    /// The view of the pane of `session`, with a surface.
    private func liveView(_ session: String) throws -> GhosttyTerminalNSView {
        guard let view = try SurfaceRegistry.shared.view(of: debugPane(session)), view.surface != nil else {
            throw Failure(code: "refused", message: "that pane has no surface")
        }
        return view
    }

    // MARK: - Restart

    /// What a click on the Outdated pill of the pane does
    /// (`requestRestartSession`), then Restart in its dialog, when the pane
    /// has a program in front. Gives the session of the new pane, which takes
    /// the place of the old one in its tab.
    private func restartSession(_ session: String) throws -> String {
        let pane = try debugPane(session)
        guard appState.runsOutdatedSession(pane), let (projectID, tab) = appState.model.locate(pane: pane.id) else {
            throw Failure(code: "refused", message: "The session of the pane does not run an older build.")
        }
        let before = Set(tab.splitRoot.allPanes().map(\.id))
        appState.requestRestartSession(of: pane)
        if case .restartSessions = appState.pendingDialog?.kind {
            appState.confirmPendingDialog()
        }
        let fresh = appState.model.tabs(of: projectID).first { $0.id == tab.id }?.splitRoot.allPanes()
            .first { !before.contains($0.id) }
        guard let name = fresh?.sessionName else {
            throw Failure(code: "refused", message: "The restart did not replace the pane.")
        }
        return name
    }

    // MARK: - Password, copy mode, read-only, resize

    /// The password monitor's view of a pane, and the buttons of the bubble,
    /// so that the e2e suite drives save and autofill with no keyboard. It
    /// gives the phase, the prompt, the command and the bubble, never a
    /// password. A pane with no surface is `idle`.
    private func password(_ args: MactermProtocol.PanePassword.Args) throws -> MactermProtocol.PasswordState {
        let view = try SurfaceRegistry.shared.view(of: debugPane(args.id))
        let monitor = PasswordPromptMonitor.shared
        if let answer = args.answer {
            guard let reply = PasswordPromptMonitor.Reply(rawValue: answer) else {
                throw Failure(code: "invalid_args", message: "answer must be accept, dismiss or autofill")
            }
            guard let view, monitor.answer(reply, in: view) else {
                throw Failure(code: "invalid_args", message: "no password bubble is up in that pane")
            }
        }
        return monitor.state(for: view)
    }

    /// Copy mode with no keyboard: `enter` and `exit`, and `key` gives one
    /// chord to the gate of the view (design/011 §8), as a key press does.
    /// The answer has the selection, not the clipboard.
    private func copyMode(_ args: MactermProtocol.PaneCopyMode.Args) throws -> MactermProtocol.CopyModeState {
        let pane = try debugPane(args.id)
        if args.action == "key" {
            try copyModeKey(args.chord, session: args.id)
        }
        guard let view = SurfaceRegistry.shared.view(of: pane) else {
            throw Failure(code: "refused", message: "that pane has no surface")
        }
        switch args.action {
        case nil: break
        case "enter":
            let keymap: CopyModeKeymap? = try args.keymap.map { name in
                guard let keymap = CopyModeKeymap(rawValue: name) else {
                    throw Failure(code: "invalid_args", message: "keymap must be helix or vim")
                }
                return keymap
            }
            view.copyMode.enter(keymap: keymap)
        case "exit": view.copyMode.exit()
        case "key": break
        default: throw Failure(code: "invalid_args", message: "copy-mode takes enter or exit")
        }
        return .init(active: view.copyMode.isActive, selectMode: view.copyMode.state.selectMode, selection: view.selectedText())
    }

    /// One chord through the copy-mode gate of the view. The mode must be
    /// on: with it off, the key would go to the program.
    private func copyModeKey(_ chord: String?, session: String) throws {
        guard let chord, let shortcut = HotkeyRegistry.parseShortcut(chord) else {
            throw Failure(code: "invalid_args", message: "The chord is not a key combination: \(chord ?? "")")
        }
        let view = try debugView(session)
        guard view.copyMode.isActive else {
            throw Failure(code: "refused", message: "The pane is not in copy mode.")
        }
        guard view.sendKey(keyCode: shortcut.keyCode, mods: shortcut.modifiers) else {
            throw Failure(code: "refused", message: "The pane has no surface.")
        }
    }

    /// Read-only on or off with the `toggle_readonly` binding action, as the
    /// Read-Only Mode command does. libghostty reports the change later:
    /// `pane.surface` reads it.
    private func toggleReadOnly(_ session: String) throws {
        try liveView(session).sendBindingAction("toggle_readonly")
    }

    /// One `set_size` on the surface of the pane, past the SwiftUI layout,
    /// so that a resize and its reflow can be made again alone (#167).
    private func resize(_ args: MactermProtocol.PaneResize.Args) throws {
        guard args.cols >= 1, args.rows >= 1 else {
            throw Failure(code: "invalid_args", message: "pane.resize requires cols and rows ≥ 1")
        }
        guard let view = try SurfaceRegistry.shared.view(of: debugPane(args.id)),
              view.debugResizeSurface(cols: Int(args.cols), rows: Int(args.rows))
        else {
            throw Failure(
                code: "refused",
                message: "the pane's terminal is not live yet (or its cell size is unknown)",
                hint: "select its tab one time to start its terminal, then try again"
            )
        }
    }

    // MARK: - Project Insights

    /// A project's memory with no screen: the e2e suite turns the recording
    /// on and reads what the panel would show. The commands are the redacted
    /// records, as the panel shows them.
    private func projectMemory(_ args: MactermProtocol.ProjectMemory.Args) throws -> MactermProtocol.MemoryState {
        guard ProjectMemory.isSupported else {
            throw Failure(code: "invalid_args", message: "project memory needs macOS 26 or later")
        }
        let project = try resolveProject(appState.model.uuid(args.project).uuidString)
        let memory = ProjectMemory.shared
        switch args.set {
        case nil: break
        case "on":
            // The CI runners have no Apple Intelligence: the action records
            // without it. The summary still asks the real model.
            memory.modelReader = { .available }
            memory.refreshModelAvailability()
            Preferences.shared.projectMemory = true
        case "off":
            memory.modelReader = { OnDeviceModel.availability }
            memory.refreshModelAvailability()
            Preferences.shared.projectMemory = false
        case "forget": memory.forget(project.id)
        default: throw Failure(code: "invalid_args", message: "memory must be on, off or forget")
        }
        switch args.panel {
        case nil: break
        case "show": appState.projectMemoryPanelVisible = true
        case "hide": appState.projectMemoryPanelVisible = false
        default: throw Failure(code: "invalid_args", message: "panel must be show or hide")
        }
        switch args.summary {
        case nil: break
        case "write":
            guard ProjectMemorySummarizer.isEnabled else {
                throw Failure(code: "invalid_args", message: "Apple Intelligence is not available")
            }
            let projectID = project.id
            Task { await memory.writeSummary(projectID, force: true) }
        default: throw Failure(code: "invalid_args", message: "summary must be write")
        }
        let entries = memory.store.entries(for: project.id)
        let summary = ProjectMemorySummary(entries: entries)
        let actions = memory.suggestedActions(projectID: project.id, entries: entries)
        let state = ProjectMemorySummarizer.shared.state(for: project.id)
        return MactermProtocol.MemoryState(
            recording: ProjectMemory.isEnabled,
            entries: entries.map {
                .init(command: $0.command, directory: $0.directory, exitCode: $0.exitCode.map(Int64.init), failureTail: $0.failureTail)
            },
            unresolvedFailure: summary.unresolvedFailure?.command,
            actions: actions.map { .init(kind: "suggested", title: $0.title, command: $0.command) },
            summary: ProjectMemorySummarizer.isEnabled ? .init(phase: state.phase.rawValue, text: state.text) : nil
        )
    }

    // MARK: - Hosts

    /// `host connect`: open the host's one ssh connection, as a remote
    /// project does (0057). The user agent drives the login sheet with it.
    private func hostConnect(_ host: String) async throws -> MactermProtocol.HostState {
        do {
            let route = try await SSHConnections.shared.connect(host)
            return .init(
                host: host,
                controlPath: route.controlPath,
                usersOwn: route.isUsersOwn,
                logins: UInt32(clamping: SSHConnections.shared.logins[host, default: 0])
            )
        } catch let failure as SSHConnections.Failure {
            throw Failure(code: "unavailable", message: failure.description)
        }
    }

    /// `host server`: connect to the host's server, after the install that
    /// it needs, read its `hello` and close the connection.
    private func hostServer(_ host: String) async throws -> MactermProtocol.HostServerState {
        do {
            let link = try await RemoteServers.shared.connect(host)
            defer { link.close() }
            let hello = link.connection.serverHello
            return .init(
                host: host,
                build: hello.build,
                level: hello.level,
                installed: link.installed,
                commands: UInt32(clamping: link.commands)
            )
        } catch let failure as RemoteServers.Failure {
            throw Failure(code: "unavailable", message: failure.description)
        } catch let failure as SSHConnections.Failure {
            throw Failure(code: "unavailable", message: failure.description)
        }
    }

    // MARK: - Picture zoom, probes, scroll, Explain Output, Look Up

    /// `pane pinch` (design/012 §4): the zoom of a pinch with no trackpad.
    /// It ends the pinch at once, so libghostty has the zoom when it answers
    /// and a read after it sees the zoom. The layer then moves to the drawn
    /// zoom in `PaneZoomController.settleDuration`, and the sharp frame can
    /// come later.
    private func pinch(_ args: MactermProtocol.PanePinch.Args) throws -> MactermProtocol.PictureZoom {
        if let pane = args.pane { return try pinchDocument(args, pane: pane) }
        let controller = try debugView(args.id).pictureZoom
        if args.reset {
            controller.reset()
        } else {
            guard let factor = args.factor, factor > 0, factor.isFinite else {
                throw Failure(code: "invalid_args", message: "The factor must be above 0.")
            }
            controller.pinch(by: CGFloat(factor) - 1, at: CGPoint(x: args.x, y: args.y), phase: .moves)
            controller.settle()
        }
        guard controller.isSent else {
            throw Failure(code: "refused", message: "The pane has no surface.")
        }
        let zoom = controller.zoom
        return .init(scale: Double(zoom.scale), offsetX: Double(zoom.offset.x), offsetY: Double(zoom.offset.y))
    }

    /// `pane pinch` for a pane that shows a Markdown file (issue 1090): the
    /// magnification of its document, which AppKit applies at once. The
    /// offset is where the top left of the document draws
    /// (`MarkdownView.zoomOffset`).
    private func pinchDocument(_ args: MactermProtocol.PanePinch.Args, pane id: String) throws -> MactermProtocol.PictureZoom {
        guard let uuid = UUID(uuidString: id), let pane = appState.model.pane(uuid), pane.sessionName == nil else {
            throw Failure(code: "not_found", message: "No pane of the app shows a Markdown file with this id.")
        }
        guard let view = SurfaceRegistry.shared.contentView(of: pane) as? MarkdownView else {
            throw Failure(code: "refused", message: "The pane has no view.")
        }
        guard view.canZoom else {
            throw Failure(code: "refused", message: "The pane shows no text yet.")
        }
        if args.reset {
            view.resetZoom()
        } else {
            guard let factor = args.factor, factor > 0, factor.isFinite else {
                throw Failure(code: "invalid_args", message: "The factor must be above 0.")
            }
            view.pinch(by: CGFloat(factor) - 1, at: CGPoint(x: args.x, y: args.y))
        }
        let offset = view.zoomOffset
        return .init(scale: Double(view.zoom), offsetX: Double(offset.x), offsetY: Double(offset.y))
    }

    /// The cell size of `pane capture`: both sides, or none.
    static func cell(width: UInt32?, height: UInt32?) throws -> (width: Int, height: Int)? {
        switch (width, height) {
        case let (width?, height?) where width > 0 && height > 0: (Int(width), Int(height))
        case (nil, nil): nil
        default: throw Failure(code: "invalid_args", message: "A cell size needs a width and a height above 0.")
        }
    }

    /// `pane scroll`: one precise scroll event through the view's own wheel
    /// path, with no trackpad. The rows are the last that libghostty
    /// reported, so they can follow a moment after the event.
    private func scroll(_ args: MactermProtocol.PaneScroll.Args) throws -> MactermProtocol.PaneScrollState {
        let view = try debugView(args.id)
        if let pixels = args.pixels {
            guard pixels.isFinite else {
                throw Failure(code: "invalid_args", message: "The pixels must be a finite number.")
            }
            guard view.surface != nil, view.scrollPrecisely(by: CGFloat(pixels)) else {
                throw Failure(code: "refused", message: "The pane did not take the scroll.")
            }
        }
        let rows = view.scrollbarSnapshot
        return .init(
            total: rows?.total,
            offset: rows?.offset,
            visible: rows?.len,
            subRow: Double(view.subRowScrollPoints),
            cellHeight: Double(view.cellHeightPoints)
        )
    }

    /// `pane explain`: `start` explains the selection or the last command,
    /// as the command does; `close` closes the popover. The reply comes in
    /// after the action: read again. The answer has the rectangle that the
    /// popover points at and the selection's first row, so that a check
    /// compares numbers.
    private func explain(_ args: MactermProtocol.PaneExplain.Args) throws -> MactermProtocol.PaneExplain.Result {
        let view = try debugView(args.id)
        guard view.surface != nil else {
            throw Failure(code: "refused", message: "that pane has no surface")
        }
        switch args.action {
        case nil: break
        case .start:
            guard OnDeviceModel.availability == .available else {
                throw Failure(code: "invalid_args", message: "Apple Intelligence is not available on this Mac")
            }
            view.explainOutput()
        case .close: view.explainPopover.close()
        }
        let model = view.explainPopover.model
        return .init(
            shown: view.explainPopover.isShown,
            phase: model.phase.rawValue,
            source: model.source.rawValue,
            selection: view.selectedText(),
            text: model.text,
            anchor: view.explainPopover.anchor.map(view.topLeftRect),
            selectionRow: view.selectionFirstRow().map(view.topLeftRect)
        )
    }

    /// `pane quicklook`: Look Up for the word at the start of the selection.
    private func quickLook(_ args: MactermProtocol.PaneQuickLook.Args) throws -> MactermProtocol.PaneQuickLook.Result {
        let view = try debugView(args.id)
        guard let look = view.quickLookSelection() else {
            throw Failure(code: "refused", message: "The pane has no selection on screen with a word at its start.")
        }
        return .init(
            word: look.word,
            anchor: view.topLeftRect(NSRect(origin: look.anchor, size: .zero)),
            selectionRow: view.topLeftRect(look.row)
        )
    }

    /// Run a probe of `pane capture` or `pane hit` (design/012 §4), with
    /// its failure as the action's error.
    private func probe<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let failure as PaneProbe.Failure {
            throw Failure(code: failure.code, message: failure.message)
        }
    }
}
#endif
