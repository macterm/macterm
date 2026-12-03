import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "AppActions")

/// Answers the app actions that the server relays to the app (design/011,
/// Decision): windows, desktop widgets, palettes, the tutorial and layout
/// files. The Debug actions are the cases of `MactermProtocol.DebugAction`
/// (`debugAnswer`).
/// The CLI sends each one to the server, and the server sends it to the
/// connection that sent `app.serve` (`ModelConnection`).
///
/// Each action runs the code of the v1 verb of the same name in
/// `ControlHandler`, so the two ways in cannot disagree while `control.sock`
/// is still there. `pane.surface` has no v1 verb: the server asks it before
/// it types into a session or inspects one. `close.judge` has no v1 verb
/// either: it runs `AppState.judgeClose`. `window.select` runs v1's
/// `project.select` or `tab.select`, and `pane.reveal` runs v1's
/// `pane.focus`: the model's `tab.select` and `pane.focus` have those names.
@MainActor
final class AppActions {
    private let handler: ControlHandler
    private let appState: AppState
    private let projectStore: ProjectStore
    /// The `macos-option-as-alt` that libghostty uses now.
    private let optionAsAlt: () -> MactermProtocol.OptionAsAlt

    init(
        handler: ControlHandler,
        appState: AppState,
        projectStore: ProjectStore,
        optionAsAlt: @escaping () -> MactermProtocol.OptionAsAlt = { GhosttyApp.shared.optionAsAlt }
    ) {
        self.handler = handler
        self.appState = appState
        self.projectStore = projectStore
        self.optionAsAlt = optionAsAlt
    }

    /// The response to one relayed request, with the request's id.
    func respond(to request: MactermProtocol.Request) async -> MactermProtocol.Response {
        do {
            return try await answer(request)
        } catch let failure as Failure {
            return MactermProtocol.Response(
                re: request.id,
                err: MactermProtocol.ErrorInfo(code: failure.code, message: failure.message, hint: failure.hint)
            )
        } catch {
            return MactermProtocol.Response(
                re: request.id,
                err: MactermProtocol.ErrorInfo(code: "unavailable", message: EnglishErrorText.describe(error))
            )
        }
    }

    private func answer(_ request: MactermProtocol.Request) async throws -> MactermProtocol.Response {
        typealias Proto = MactermProtocol
        if let action = Proto.DebugAction(rawValue: request.m) {
            return try await debugAnswer(action, request)
        }
        switch request.m {
        case Proto.WindowList.name:
            let data = try await perform("window.list", ControlArgs())
            return try reply(request, Proto.WindowList.self, .init(windows: Self.required(data.windows).map(Self.window)))
        case Proto.WindowNew.name:
            _ = try await perform("window.new", ControlArgs())
            return reply(request, Proto.WindowNew.self, .init())
        case Proto.WindowFocus.name:
            let args = try decode(request, Proto.WindowFocus.self)
            _ = try await perform("window.focus", Self.windowArgs(args.window))
            return reply(request, Proto.WindowFocus.self, .init())
        case Proto.WindowClose.name:
            let args = try decode(request, Proto.WindowClose.self)
            _ = try await perform("window.close", Self.windowArgs(args.window))
            return reply(request, Proto.WindowClose.self, .init())
        case Proto.WidgetList.name:
            let data = try await perform("widget.list", ControlArgs())
            return try reply(request, Proto.WidgetList.self, .init(widgets: Self.required(data.widgets).map(Self.widget)))
        case Proto.WidgetNew.name:
            let args = try decode(request, Proto.WidgetNew.self)
            var control = ControlArgs(name: args.name, run: args.run)
            control.size = args.size
            return try await reply(request, Proto.WidgetNew.self, .init(widget: oneWidget("widget.new", control)))
        case Proto.WidgetSet.name:
            let args = try decode(request, Proto.WidgetSet.self)
            var control = ControlArgs()
            control.widget = args.widget
            control.size = args.size
            return try await reply(request, Proto.WidgetSet.self, .init(widget: oneWidget("widget.set", control)))
        case Proto.WidgetEdit.name:
            let args = try decode(request, Proto.WidgetEdit.self)
            var control = ControlArgs()
            control.widget = args.widget
            return try await reply(request, Proto.WidgetEdit.self, .init(widget: oneWidget("widget.edit", control)))
        case Proto.WidgetDone.name:
            _ = try await perform("widget.done", ControlArgs())
            return reply(request, Proto.WidgetDone.self, .init())
        case Proto.WidgetRemove.name:
            let args = try decode(request, Proto.WidgetRemove.self)
            var control = ControlArgs(force: args.force)
            control.widget = args.widget
            _ = try await perform("widget.remove", control)
            return reply(request, Proto.WidgetRemove.self, .init())
        case Proto.PaletteList.name:
            let data = try await perform("palette.list", ControlArgs())
            return try reply(request, Proto.PaletteList.self, .init(palettes: Self.required(data.palettes).map(Self.palette)))
        case Proto.TutorRender.name:
            let args = try decode(request, Proto.TutorRender.self)
            let tutorial = try await Self.required(perform("tutor.render", ControlArgs(topic: args.topic, styled: args.styled)).tutorial)
            return reply(request, Proto.TutorRender.self, .init(topic: tutorial.topic, text: tutorial.text))
        case Proto.LayoutApply.name:
            let args = try decode(request, Proto.LayoutApply.self)
            _ = try await perform("layout.apply", ControlArgs(project: args.project, force: args.force))
            return reply(request, Proto.LayoutApply.self, .init())
        case Proto.LayoutSave.name:
            let args = try decode(request, Proto.LayoutSave.self)
            _ = try await perform("layout.save", ControlArgs(project: args.project))
            return reply(request, Proto.LayoutSave.self, .init())
        case Proto.PaneSurface.name:
            let args = try decode(request, Proto.PaneSurface.self)
            guard let pane = appState.localPane(session: args.id) else {
                throw Failure(code: "not_found", message: "No pane of the app shows this session.")
            }
            return reply(request, Proto.PaneSurface.self, .init(surface: surfaceState(of: pane)))
        case Proto.ProjectView.name:
            let args = try decode(request, Proto.ProjectView.self)
            guard let id = UUID(uuidString: args.project), appState.model.project(id) != nil else {
                throw Failure(code: "not_found", message: "No project of the app has this id.")
            }
            return reply(request, Proto.ProjectView.self, projectView(id))
        case Proto.CloseJudge.name:
            let args = try decode(request, Proto.CloseJudge.self)
            return try await reply(request, Proto.CloseJudge.self, .init(ask: appState.judgeClose(closing(args))))
        case Proto.ProjectNew.name:
            let args = try decode(request, Proto.ProjectNew.self)
            var control = ControlArgs(path: args.path, name: args.name, select: args.select, force: args.skipFolderCheck ? true : nil)
            control.parent = args.parent
            let project = try await Self.required(perform("project.create", control).projects?.first)
            return reply(request, Proto.ProjectNew.self, .init(id: project.id))
        case Proto.TabNew.name:
            let args = try decode(request, Proto.TabNew.self)
            let control = ControlArgs(project: args.project, run: args.run, focus: args.focus)
            let tab = try await Self.required(perform("tab.new", control).tabs?.first)
            return reply(request, Proto.TabNew.self, .init(id: tab.id))
        case Proto.PaneNew.name:
            let args = try decode(request, Proto.PaneNew.self)
            let control = ControlArgs(
                project: args.project, tab: args.tab, pane: args.pane, session: args.session,
                run: args.run, focus: args.focus, direction: args.direction
            )
            let pane = try await Self.required(perform("pane.split", control).panes?.first)
            return reply(request, Proto.PaneNew.self, .init(id: pane.id))
        case Proto.Grid.name:
            let args = try decode(request, Proto.Grid.self)
            // v1 multiplies the two in `Int`: refuse a size that the grid cap
            // refuses anyway, before that.
            guard args.rows <= 16, args.columns <= 16 else {
                throw Failure(code: "invalid_args", message: "grid caps at 16 cells")
            }
            let control = ControlArgs(
                project: args.project, tab: args.tab, pane: args.pane, session: args.session,
                run: args.run, rows: Int(args.rows), cols: Int(args.columns)
            )
            let panes = try await Self.required(perform("grid", control).panes)
            return reply(request, Proto.Grid.self, .init(ids: panes.map(\.id)))
        case Proto.WindowSelect.name:
            let args = try decode(request, Proto.WindowSelect.self)
            var control = Self.windowArgs(args.window)
            control.project = appState.model.uuid(args.project).uuidString
            control.tab = args.tab.map { appState.model.uuid($0).uuidString }
            _ = try await perform(args.tab == nil ? "project.select" : "tab.select", control)
            return reply(request, Proto.WindowSelect.self, .init())
        case Proto.PaneReveal.name:
            let args = try decode(request, Proto.PaneReveal.self)
            return try await reply(request, Proto.PaneReveal.self, .init(id: reveal(args)))
        default:
            throw Self.unknownMethod(request)
        }
    }

    /// The panes that the close of `args` ends, as the GUI's close of the
    /// same target counts them: a project with every project inside it
    /// (`AppState.projectsRemoved`), every pane of a tab, or one pane.
    private func closing(_ args: MactermProtocol.CloseJudge.Args) throws -> [Pane] {
        switch (args.project, args.tab, args.pane) {
        case let (project?, nil, nil):
            let id = appState.model.uuid(project)
            guard projectStore.row(id) != nil else {
                throw Failure(code: "not_found", message: "No project of the app has this id.")
            }
            return appState.projectsRemoved(with: [id], store: projectStore).flatMap(appState.panes(inProject:))
        case let (nil, tab?, nil):
            guard let tab = appState.model.tab(appState.model.uuid(tab)) else {
                throw Failure(code: "not_found", message: "No tab of the app has this id.")
            }
            return tab.splitRoot.allPanes()
        case let (nil, nil, pane?):
            guard let pane = appState.model.pane(appState.model.uuid(pane)) else {
                throw Failure(code: "not_found", message: "No pane of the app has this id.")
            }
            return [pane]
        default:
            throw Failure(code: "invalid_args", message: "Give one of project, tab and pane.")
        }
    }

    private static func unknownMethod(_ request: MactermProtocol.Request) -> Failure {
        Failure(code: "unknown_method", message: "The app has no action \(request.m).")
    }

    #if DEBUG
    /// The Debug actions. The switch has a case for each method with
    /// `debug_only`, and no other, so the compiler ties the two lists.
    private func debugAnswer(
        _ action: MactermProtocol.DebugAction,
        _ request: MactermProtocol.Request
    ) async throws -> MactermProtocol.Response {
        typealias Proto = MactermProtocol
        switch action {
        case .panePinch:
            let args = try decode(request, Proto.PanePinch.self)
            return try await reply(request, Proto.PanePinch.self, .init(zoom: pinch(args)))
        case .panePassword:
            let args = try decode(request, Proto.PanePassword.self)
            var control = try paneArgs(session: args.id)
            control.answer = args.answer
            let state = try await Self.required(perform("pane.password", control).password)
            return reply(request, Proto.PanePassword.self, .init(password: .init(
                phase: state.phase, prompt: state.prompt, command: state.command, saved: state.saved, bubble: state.bubble
            )))
        case .paneCopyMode:
            let args = try decode(request, Proto.PaneCopyMode.self)
            var control = try paneArgs(session: args.id)
            if args.action == "key" {
                try copyModeKey(args)
            } else {
                control.copyMode = args.action
                control.keymap = args.keymap
            }
            let state = try await Self.required(perform("pane.copy-mode", control).copyMode)
            return reply(request, Proto.PaneCopyMode.self, .init(copyMode: .init(
                active: state.active, selectMode: state.selectMode, selection: state.selection
            )))
        case .paneType:
            let args = try decode(request, Proto.PaneType.self)
            guard try debugView(args.id, remote: true).sendText(args.text) else {
                throw Failure(code: "refused", message: "The pane has no surface.")
            }
            return reply(request, Proto.PaneType.self, .init())
        case .paneReadOnly:
            let args = try decode(request, Proto.PaneReadOnly.self)
            _ = try await perform("pane.read-only", paneArgs(session: args.id))
            return reply(request, Proto.PaneReadOnly.self, .init())
        case .projectMemory:
            let args = try decode(request, Proto.ProjectMemory.self)
            var control = ControlArgs(project: appState.model.uuid(args.project).uuidString)
            control.memory = args.set
            control.panel = args.panel
            control.summarize = args.summary
            let state = try await Self.required(perform("project.memory", control).memory)
            return reply(request, Proto.ProjectMemory.self, .init(memory: Self.memory(state)))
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
            return try await reply(request, Proto.PaneExplain.self, explain(args))
        case .paneQuickLook:
            let args = try decode(request, Proto.PaneQuickLook.self)
            return try reply(request, Proto.PaneQuickLook.self, quickLook(args))
        case .paneResize:
            let args = try decode(request, Proto.PaneResize.self)
            var control = try paneArgs(session: args.id)
            control.cols = Int(args.cols)
            control.rows = Int(args.rows)
            _ = try await perform("pane.resize", control)
            return reply(request, Proto.PaneResize.self, .init())
        case .hostConnect:
            let args = try decode(request, Proto.HostConnect.self)
            let state = try await Self.required(perform("host.connect", Self.hostArgs(args.host)).host)
            return reply(request, Proto.HostConnect.self, .init(host: .init(
                host: state.host, controlPath: state.controlPath, usersOwn: state.usersOwn, logins: UInt32(clamping: state.logins)
            )))
        case .hostServer:
            let args = try decode(request, Proto.HostServer.self)
            let state = try await Self.required(perform("host.server", Self.hostArgs(args.host)).hostServer)
            return reply(request, Proto.HostServer.self, .init(server: .init(
                host: state.host, build: state.build, level: state.level, installed: state.installed,
                commands: UInt32(clamping: state.commands)
            )))
        case .hostDisconnect:
            let args = try decode(request, Proto.HostDisconnect.self)
            _ = try await perform("host.disconnect", Self.hostArgs(args.host))
            return reply(request, Proto.HostDisconnect.self, .init())
        }
    }

    private static func hostArgs(_ host: String) -> ControlArgs {
        var control = ControlArgs()
        control.host = host
        return control
    }

    /// The v1 arguments that name the local pane of `session` in its own
    /// project, for the debug verbs that act on a pane.
    private func paneArgs(session: String) throws -> ControlArgs {
        guard let pane = appState.localPane(session: session) else {
            throw Failure(code: "not_found", message: "No pane of the app shows this session.")
        }
        return ControlArgs(project: pane.projectID.uuidString, session: session)
    }

    private static func memory(_ state: ControlMemoryState) -> MactermProtocol.MemoryState {
        MactermProtocol.MemoryState(
            recording: state.recording,
            entries: state.entries.map {
                .init(command: $0.command, directory: $0.directory, exitCode: $0.exitCode.map(Int64.init), failureTail: $0.failureTail)
            },
            unresolvedFailure: state.unresolvedFailure,
            actions: state.actions.map { .init(kind: $0.kind, title: $0.title, command: $0.command) },
            summary: state.summary.map { .init(phase: $0.phase, text: $0.text) }
        )
    }

    /// `pane pinch` (design/012 §4): the zoom of a pinch with no trackpad.
    /// It settles at once, so libghostty has the zoom when it answers and a
    /// read after it sees the zoom. The sharp frame can come later. A Release
    /// build has no case for it and answers `unknown_method`.
    private func pinch(_ args: MactermProtocol.PanePinch.Args) throws -> MactermProtocol.PictureZoom {
        let controller = try debugView(args.id).pictureZoom
        if args.reset {
            controller.reset()
        } else {
            guard let factor = args.factor, factor > 0, factor.isFinite else {
                throw Failure(code: "invalid_args", message: "The factor must be above 0.")
            }
            controller.pinch(by: CGFloat(factor) - 1, at: CGPoint(x: args.x, y: args.y))
            controller.settle()
        }
        guard controller.isSent else {
            throw Failure(code: "refused", message: "The pane has no surface.")
        }
        let zoom = controller.zoom
        return .init(scale: Double(zoom.scale), offsetX: Double(zoom.offset.x), offsetY: Double(zoom.offset.y))
    }

    /// `pane copy-mode key` (design/011 §8): one chord through the copy-mode
    /// gate of the view, as a key press of the keyboard. The CLI's `pane key`
    /// goes to the session and no surface sees it, so the e2e suite drives
    /// copy mode with this. The mode must be on: with it off, the key would
    /// go to the program.
    private func copyModeKey(_ args: MactermProtocol.PaneCopyMode.Args) throws {
        guard let chord = args.chord, let shortcut = HotkeyRegistry.parseShortcut(chord) else {
            throw Failure(code: "invalid_args", message: "The chord is not a key combination: \(args.chord ?? "")")
        }
        let view = try debugView(args.id)
        guard view.copyMode.isActive else {
            throw Failure(code: "refused", message: "The pane is not in copy mode.")
        }
        guard view.sendKey(keyCode: shortcut.keyCode, mods: shortcut.modifiers) else {
            throw Failure(code: "refused", message: "The pane has no surface.")
        }
    }

    /// The cell size of `pane capture`: both sides, or none.
    static func cell(width: UInt32?, height: UInt32?) throws -> (width: Int, height: Int)? {
        switch (width, height) {
        case let (width?, height?) where width > 0 && height > 0: (Int(width), Int(height))
        case (nil, nil): nil
        default: throw Failure(code: "invalid_args", message: "A cell size needs a width and a height above 0.")
        }
    }

    /// The view of the pane that shows a session, for a debug action.
    /// `remote` also finds a remote pane, whose session is on its host:
    /// `pane type` types into it as the keyboard does.
    private func debugView(_ session: String, remote: Bool = false) throws -> GhosttyTerminalNSView {
        guard let pane = appState.localPane(session: session) ?? (remote ? appState.remotePane(session: session) : nil) else {
            throw Failure(code: "not_found", message: "No pane of the app shows this session.")
        }
        guard let view = SurfaceRegistry.shared.view(of: pane) else {
            throw Failure(code: "refused", message: "The pane has no view.")
        }
        return view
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

    /// `pane explain`: v1's verb, with the rectangle that the popover points
    /// at and the selection's first row, so that a check compares numbers.
    private func explain(_ args: MactermProtocol.PaneExplain.Args) async throws -> MactermProtocol.PaneExplain.Result {
        let view = try debugView(args.id)
        var controlArgs = ControlArgs()
        controlArgs.session = args.id
        controlArgs.explain = args.action?.rawValue
        let state = try await Self.required(perform("pane.explain", controlArgs).explain)
        return .init(
            shown: state.shown,
            phase: state.phase,
            source: state.source,
            selection: state.selection,
            text: state.text,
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
    #else
    /// A Release build does no Debug action.
    private func debugAnswer(
        _: MactermProtocol.DebugAction,
        _ request: MactermProtocol.Request
    ) async throws -> MactermProtocol.Response {
        throw Self.unknownMethod(request)
    }
    #endif

    /// What v1's `pane inspect` read from the pane's preferred surface, and
    /// what `pane run` and `pane key` refused on. A pane with no view has no
    /// sizes, and a view in no window has no scale.
    private func surfaceState(of pane: Pane) -> MactermProtocol.SurfaceState {
        let view = SurfaceRegistry.shared.view(of: pane)
        let size = view?.surfaceSize
        return MactermProtocol.SurfaceState(
            readOnly: SurfaceRegistry.shared.preferredSurface(of: pane).isReadOnly,
            cellWidthPx: size.map { UInt32($0.cell_width_px) },
            cellHeightPx: size.map { UInt32($0.cell_height_px) },
            widthPx: size.map { UInt32($0.width_px) },
            heightPx: size.map { UInt32($0.height_px) },
            contentScale: view?.window.map { Double($0.backingScaleFactor) },
            optionAsAlt: optionAsAlt()
        )
    }

    /// v1's `pane focus` on the pane's session, which finds the project that
    /// holds it. A pane of the model has one session, and v1's selectors
    /// have no project-free pane id. Gives the wire id of the pane that got the focus: with a
    /// direction, the neighbor, or the pane itself at an edge.
    private func reveal(_ args: MactermProtocol.PaneReveal.Args) async throws -> String {
        guard let pane = appState.model.pane(appState.model.uuid(args.id)) else {
            throw Failure(code: "not_found", message: "No pane of the app has this id.")
        }
        var control = ControlArgs()
        control.session = pane.sessionName
        control.direction = args.direction?.rawValue
        let data = try await perform("pane.focus", control)
        let focused = try Self.required(data.panes?.first)
        guard let id = UUID(uuidString: focused.id) else { return focused.id }
        return appState.model.wire(id)
    }

    /// What v1's pane row read from the app (`ControlHandler.paneInfo`), and
    /// the sidebar title that v1's `--tab` matched, for each tab and pane of
    /// the project.
    private func projectView(_ id: UUID) -> MactermProtocol.ProjectView.Result {
        let tabs = appState.model.tabs(of: id)
        // One walk of the clients for the whole project, not one for each
        // pane (`AppState.isMirrored`).
        let clients = appState.sessionAttachments()
        return .init(
            tabs: tabs.map { .init(id: $0.id.uuidString, title: $0.sidebarTitle) },
            panes: tabs.flatMap { $0.splitRoot.allPanes() }.map { pane in
                .init(
                    id: pane.id.uuidString,
                    title: pane.displayTitle,
                    process: pane.foregroundProcessName,
                    state: Self.runState(pane.executionState),
                    mirror: (clients[pane.sessionName]?.count ?? 0) > 1,
                    leader: appState.isLeader(pane)
                )
            }
        )
    }

    static func runState(_ state: TerminalExecutionState) -> MactermProtocol.PaneRunState {
        switch state {
        case .idle: .idle
        case .running: .running
        case .done: .done
        }
    }

    /// Why an action failed, as the protocol says it.
    struct Failure: Error {
        var code: String
        var message: String
        var hint: String?
    }

    private func decode<M: ProtocolMethod>(_ request: MactermProtocol.Request, _ method: M.Type) throws -> M.Args {
        do {
            return try request.args(of: method)
        } catch {
            throw Failure(code: "invalid_args", message: "The arguments do not decode.")
        }
    }

    /// Runs the v1 verb `command` and gives its data.
    private func perform(_ command: String, _ args: ControlArgs) async throws -> ControlData {
        let response = await handler.handle(ControlRequest(command: command, args: args))
        guard response.ok else {
            let error = response.error ?? ControlError(code: .internalError, message: "The action failed.")
            throw Failure(code: Self.code(error.code), message: error.message, hint: error.action)
        }
        return response.data ?? ControlData()
    }

    private func oneWidget(_ command: String, _ args: ControlArgs) async throws -> MactermProtocol.WidgetInfo {
        try await Self.widget(Self.required(perform(command, args).widgets?.first))
    }

    private func reply<M: ProtocolMethod>(_ request: MactermProtocol.Request, _ method: M.Type, _ result: M.Result) -> MactermProtocol
        .Response
    {
        MactermProtocol.Response(re: request.id, method: method, result: result)
    }

    private static func windowArgs(_ window: String?) -> ControlArgs {
        var control = ControlArgs()
        control.window = window
        return control
    }

    private static func required<T>(_ value: T?) throws -> T {
        guard let value else {
            logger.error("app action: the v1 verb gave no data")
            throw Failure(code: "unavailable", message: "The app gave no result.")
        }
        return value
    }

    /// The protocol's code for a v1 code. The protocol has no code for
    /// `no_surface`, `read_only`, `unsupported_version` and `cancelled`, so
    /// they become `refused`. The message and the hint stay.
    static func code(_ code: ControlErrorCode) -> String {
        switch code {
        case .starting: "starting"
        case .notFound: "not_found"
        case .busy: "busy"
        case .badRequest,
             .ambiguous: "invalid_args"
        case .denied: "forbidden"
        case .internalError: "unavailable"
        case .unknownCommand: "unknown_method"
        case .noSurface,
             .readOnly,
             .unsupportedVersion,
             .cancelled: "refused"
        }
    }

    private static func window(_ w: ControlWindowInfo) -> MactermProtocol.WindowInfo {
        .init(
            index: UInt32(w.index),
            id: w.id,
            projectId: w.projectID,
            project: w.project,
            focused: w.focused,
            sidebarWidth: w.sidebarWidth,
            tabId: w.tabID,
            mirrored: w.mirrored
        )
    }

    private static func widget(_ w: ControlWidgetInfo) -> MactermProtocol.WidgetInfo {
        .init(
            index: UInt32(w.index),
            id: w.id,
            name: w.name,
            session: w.session,
            size: w.size,
            columns: UInt32(w.columns),
            rows: UInt32(w.rows),
            editing: w.editing,
            x: w.x,
            y: w.y,
            command: w.command
        )
    }

    private static func palette(_ p: ControlPaletteInfo) -> MactermProtocol.PaletteInfo {
        .init(id: p.id, file: p.file, name: p.name, description: p.description, keybind: p.keybind, error: p.error)
    }
}
