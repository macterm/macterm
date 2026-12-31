import Foundation

/// Answers the app actions that the server relays to the app (design/011,
/// Decision): windows, desktop widgets, palettes, the tutorial and layout
/// files. The Debug actions are the cases of `MactermProtocol.DebugAction`
/// (`debugAnswer`).
/// The CLI sends each one to the server, and the server sends it to the
/// connection that sent `app.serve` (`ModelConnection`).
///
/// `pane.surface` has no v1 verb: the server asks it before it types into a
/// session or inspects one. `close.judge` has no v1 verb either: it runs
/// `AppState.judgeClose`. `window.select` does v1's `project select` and
/// `tab select`, and `pane.reveal` v1's `pane focus`: the model's
/// `tab.select` and `pane.focus` have those names.
@MainActor
final class AppActions {
    let appState: AppState
    let projectStore: ProjectStore
    /// The `macos-option-as-alt` that libghostty uses now.
    private let optionAsAlt: () -> MactermProtocol.OptionAsAlt
    /// Whether a folder is on a host, for `project.new` of a remote spec:
    /// (folder, ssh destination). Tests answer it with no host.
    let checkRemoteFolder: @MainActor (String, String) async -> RemoteHosts.FolderCheck

    init(
        appState: AppState,
        projectStore: ProjectStore,
        optionAsAlt: @escaping () -> MactermProtocol.OptionAsAlt = { GhosttyApp.shared.optionAsAlt },
        checkRemoteFolder: @escaping @MainActor (String, String) async -> RemoteHosts.FolderCheck = {
            await RemoteHosts.shared.checkFolder($0, destination: $1)
        }
    ) {
        self.appState = appState
        self.projectStore = projectStore
        self.optionAsAlt = optionAsAlt
        self.checkRemoteFolder = checkRemoteFolder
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
            return reply(request, Proto.WindowList.self, .init(windows: windowList()))
        case Proto.WindowNew.name:
            windowNew()
            return reply(request, Proto.WindowNew.self, .init())
        case Proto.WindowFocus.name:
            try windowFocus(decode(request, Proto.WindowFocus.self).window)
            return reply(request, Proto.WindowFocus.self, .init())
        case Proto.WindowClose.name:
            try windowClose(decode(request, Proto.WindowClose.self).window)
            return reply(request, Proto.WindowClose.self, .init())
        case Proto.WidgetList.name:
            return reply(request, Proto.WidgetList.self, .init(widgets: widgetList()))
        case Proto.WidgetNew.name:
            return try reply(request, Proto.WidgetNew.self, .init(widget: widgetNew(decode(request, Proto.WidgetNew.self))))
        case Proto.WidgetSet.name:
            return try reply(request, Proto.WidgetSet.self, .init(widget: widgetSet(decode(request, Proto.WidgetSet.self))))
        case Proto.WidgetEdit.name:
            return try reply(request, Proto.WidgetEdit.self, .init(widget: widgetEdit(decode(request, Proto.WidgetEdit.self).widget)))
        case Proto.WidgetDone.name:
            widgetDone()
            return reply(request, Proto.WidgetDone.self, .init())
        case Proto.WidgetRemove.name:
            try widgetRemove(decode(request, Proto.WidgetRemove.self))
            return reply(request, Proto.WidgetRemove.self, .init())
        case Proto.PaletteList.name:
            return reply(request, Proto.PaletteList.self, .init(palettes: paletteList()))
        case Proto.TutorRender.name:
            return try reply(request, Proto.TutorRender.self, tutorRender(decode(request, Proto.TutorRender.self)))
        case Proto.LayoutApply.name:
            try await layoutApply(decode(request, Proto.LayoutApply.self))
            return reply(request, Proto.LayoutApply.self, .init())
        case Proto.LayoutSave.name:
            return try await reply(request, Proto.LayoutSave.self, layoutSave(decode(request, Proto.LayoutSave.self)))
        case Proto.PaneSurface.name:
            let args = try decode(request, Proto.PaneSurface.self)
            // The server asks this before the CLI types into a pane or
            // inspects it, also for a pane on a host.
            if let used = appState.localPane(session: args.id) ?? appState.remotePane(session: args.id) {
                appState.scratchTabCloser.noteUse(of: used)
                // What the pane holds for its new shell goes first, so that
                // the CLI's input goes behind it. An inspect types nothing.
                if args.input == true { await used.sessionLink?.flushHeldInput() }
            }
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
            let project = try await createProject(decode(request, Proto.ProjectNew.self))
            return reply(request, Proto.ProjectNew.self, .init(id: project.id.uuidString))
        case Proto.TabNew.name:
            let tab = try createTab(decode(request, Proto.TabNew.self))
            return reply(request, Proto.TabNew.self, .init(id: tab.uuidString))
        case Proto.PaneNew.name:
            let pane = try splitPane(decode(request, Proto.PaneNew.self))
            return reply(request, Proto.PaneNew.self, .init(id: pane.uuidString))
        case Proto.FileOpen.name:
            let pane = try openFile(decode(request, Proto.FileOpen.self))
            return reply(request, Proto.FileOpen.self, .init(id: pane.uuidString))
        case Proto.Grid.name:
            let panes = try makeGrid(decode(request, Proto.Grid.self))
            return reply(request, Proto.Grid.self, .init(ids: panes.map(\.uuidString)))
        case Proto.WindowSelect.name:
            try select(decode(request, Proto.WindowSelect.self))
            return reply(request, Proto.WindowSelect.self, .init())
        case Proto.SshAskpass.name:
            return try await reply(request, Proto.SshAskpass.self, .init(answer: askpass(decode(request, Proto.SshAskpass.self))))
        case Proto.PaneReveal.name:
            return try reply(request, Proto.PaneReveal.self, .init(id: reveal(decode(request, Proto.PaneReveal.self))))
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

    #if !DEBUG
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
            readOnly: SurfaceRegistry.shared.preferredSurface(of: pane).terminal?.isReadOnly ?? false,
            cellWidthPx: size.map { UInt32($0.cell_width_px) },
            cellHeightPx: size.map { UInt32($0.cell_height_px) },
            widthPx: size.map { UInt32($0.width_px) },
            heightPx: size.map { UInt32($0.height_px) },
            contentScale: view?.window.map { Double($0.backingScaleFactor) },
            optionAsAlt: optionAsAlt()
        )
    }

    /// What v1's pane row read from the app, and
    /// the sidebar title that v1's `--tab` matched, for each tab and pane of
    /// the project.
    private func projectView(_ id: UUID) -> MactermProtocol.ProjectView.Result {
        let tabs = appState.model.tabs(of: id)
        // One walk of the clients for the whole project, not one for each
        // pane (`AppState.clients(of:)`).
        let clients = appState.sessionAttachments()
        return .init(
            tabs: tabs.map { .init(id: $0.id.uuidString, title: $0.sidebarTitle) },
            panes: tabs.flatMap { $0.splitRoot.allPanes() }.map { pane in
                .init(
                    id: pane.id.uuidString,
                    title: pane.displayTitle,
                    process: pane.foregroundProcessName,
                    state: Self.runState(pane.executionState),
                    failed: pane.unseenRunFailed,
                    mirror: (pane.sessionName.flatMap { clients[$0]?.count } ?? 0) > 1,
                    leader: appState.isLeader(pane),
                    outdated: appState.runsOutdatedSession(pane)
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

    func decode<M: ProtocolMethod>(_ request: MactermProtocol.Request, _ method: M.Type) throws -> M.Args {
        do {
            return try request.args(of: method)
        } catch {
            throw Failure(code: "invalid_args", message: "The arguments do not decode.")
        }
    }

    func reply<M: ProtocolMethod>(_ request: MactermProtocol.Request, _ method: M.Type, _ result: M.Result) -> MactermProtocol
        .Response
    {
        MactermProtocol.Response(re: request.id, method: method, result: result)
    }
}
