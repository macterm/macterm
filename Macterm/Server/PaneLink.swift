import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "PaneLink")

/// What a pane's session says about the pane, once for the pane however many
/// surfaces show it (`PaneLink.onEvent`).
enum PaneLinkEvent {
    case state(MactermProtocol.State)
    case foreground(SessionForeground)
    case title(String)
    case ttyMode(TerminalLineMode)
    case mark(MactermProtocol.Mark)
    /// The shell's folder (OSC 7).
    case cwd(String)
    case status(MactermProtocol.Status)
    case attention(MactermProtocol.Attention)
    /// Every OSC 7501 program status record of the pane.
    case programStatus([MactermProtocol.ProgramRecord])
    /// The OSC 9;4 progress report of the pane. Nil or `remove`: none.
    case progress(MactermProtocol.Progress?)
    /// A desktop notification that a program asked for (OSC 9, OSC 777).
    case notification(title: String, body: String)
    /// The program rang the bell.
    case bell
    /// The session ended: its shell exited, it is gone, or the host has none.
    case ended
    /// The surface that runs the pane's plain ssh shell, or nil when no
    /// surface runs one. It is not a session's message: the driver says it.
    case plainShellRunsIn(SurfaceChannelHost?)
}

/// One pane's link to its session (F2 of the 2026-11-15 architecture review,
/// option A). The pane owns it; it does what is the session's, once for the
/// pane: it makes or finds the session, runs the remote driver, takes the
/// exit, and gives the pane the session's own messages. Each surface of the
/// pane has only a view channel through it (`attach`): bytes in, and input,
/// size and claims out, with its own lead.
///
/// The transport is the seam where a pane reaches its session: `local` (the
/// local server, through `connect`), `remote` (the host's server or a plain
/// ssh shell, through `RemotePaneDriver`) or `v1` (a v1 daemon that runs on
/// after the update, through `V1Client`).
@MainActor
final class PaneLink {
    enum Transport {
        /// The local server (`LocalSessions`), or a test's endpoint.
        case local(any ServerEndpoint)
        /// A host. The driver asks `hosts` what to do.
        case remote(RemoteHosts)
        /// A v1 session that this launch keeps (`KeptV1Sessions`). Each
        /// surface has its own attach client, as in v1. When `list` says that
        /// the session is gone, the link becomes `local` on the endpoint.
        case v1(V1Client, any ServerEndpoint)
    }

    /// One surface's view of the session.
    private final class View {
        let host: SurfaceChannelHost
        /// The surface's route: a local channel, or the driver's view.
        let route: any PaneInputRoute
        var ready = false
        /// The local channel, started when the view is ready and the
        /// session is made.
        let session: PaneSession?
        let remote: RemotePaneDriver.View?
        /// The route of a v1 pane. `session` is then its v2 channel, for a
        /// v1 session that is gone.
        let v1: V1ViewRoute?
        /// How many attach clients in a row ended early.
        var v1EarlyExits = 0
        var v1Started = ContinuousClock.now

        init(host: SurfaceChannelHost, session: PaneSession) {
            self.host = host
            route = session
            self.session = session
            remote = nil
            v1 = nil
        }

        init(host: SurfaceChannelHost, v1: V1ViewRoute, session: PaneSession) {
            self.host = host
            route = v1
            self.session = session
            remote = nil
            self.v1 = v1
        }

        init(host: SurfaceChannelHost, remote: RemotePaneDriver.View) {
            self.host = host
            route = remote
            session = nil
            self.remote = remote
            v1 = nil
        }
    }

    /// A create that fails is tried again this many times, this far apart,
    /// as a channel is. Then the pane ends.
    private static let createTries = 12
    private static let createWait: Duration = .milliseconds(500)

    /// How many times a `list` that fails runs before the pane gets a v2
    /// session.
    private static let v1Tries = 3
    /// An attach client that ran this long did not end early.
    private static let v1SettledAfter: Duration = .seconds(5)
    /// The time between two reads of a v1 shell's foreground, as a session's
    /// own (`foreground.zig`).
    private static let v1WatchInterval: Duration = .milliseconds(500)

    private enum Creation {
        case none
        /// The number tells a create that was cancelled from the current one.
        case running(Int, Task<Void, Never>)
        case made
    }

    let name: String
    private var transport: Transport
    /// The pane's handler of the session's messages and its end.
    var onEvent: ((PaneLinkEvent) -> Void)?
    private var views: [View] = []
    private var creation = Creation.none
    private var creations = 0
    /// The launch of the first surface: what a new session runs.
    private var launch: PaneSession.Launch?
    private var driver: RemotePaneDriver?
    /// Reads the foreground of a v1 session's shell while a surface shows it.
    private var v1Watch: Task<Void, Never>?
    /// The session ended. Each view knows; the pane heard it once.
    private(set) var hasEnded = false

    init(name: String, transport: Transport) {
        self.name = name
        self.transport = transport
    }

    /// The link of a pane: remote for a remote pane, v1 for a local pane
    /// whose v1 session this launch keeps, else local. nil for a pane with no
    /// session: no shell starts for it.
    static func make(
        for pane: Pane,
        keptV1: Set<String> = KeptV1Sessions.shared.names,
        v1Client: V1Client? = .bundled
    ) -> PaneLink? {
        guard let name = pane.sessionName else { return nil }
        let transport: Transport = if pane.isRemote {
            .remote(.shared)
        } else if keptV1.contains(name), let v1Client {
            .v1(v1Client, LocalSessions.shared)
        } else {
            .local(LocalSessions.shared)
        }
        return PaneLink(name: name, transport: transport)
    }

    /// The pane shows a v1 session.
    var runsV1Session: Bool {
        if case .v1 = transport { true } else { false }
    }

    // MARK: - Views

    /// A surface's view channel. `launch` is what the surface resolved for a
    /// local pane; the first one makes the session. Input before the view is
    /// ready waits for the first attach.
    func attach(_ host: SurfaceChannelHost, launch: PaneSession.Launch?) -> any PaneInputRoute {
        host.link = self
        if self.launch == nil { self.launch = launch }
        let view: View
        switch transport {
        case let .local(endpoint):
            // No launch: the link makes the session once (`create`).
            let session = PaneSession(
                name: name, launch: nil, wantsForeground: true, wantsTty: true, host: host, endpoint: endpoint
            )
            view = View(host: host, session: session)
        case let .v1(_, endpoint):
            let session = PaneSession(
                name: name, launch: nil, wantsForeground: true, wantsTty: true, host: host, endpoint: endpoint
            )
            view = View(host: host, v1: V1ViewRoute(session: session), session: session)
        case let .remote(hosts):
            let driver = driver ?? makeDriver(hosts)
            self.driver = driver
            view = View(host: host, remote: driver.addView(host))
        }
        views.append(view)
        return view.route
    }

    /// Sends the input of each view that waits for the shell
    /// (`PaneSession.flushHeldInput`).
    func flushHeldInput() async {
        for view in views {
            await view.session?.flushHeldInput()
            await view.remote?.flushHeldInput()
        }
    }

    /// A close can wait for typed text only so long after the link was made
    /// (`Pane.canHoldTypedText`). Later, the shell reads each key at once.
    let madeAt = ContinuousClock.now

    /// Whether a view has a session that takes its input. A plain shell, and a
    /// remote pane that still connects, have none.
    var hasSession: Bool {
        views.contains { $0.session != nil || $0.remote?.hasSession == true }
    }

    /// Returns when no view holds input for the shell
    /// (`PaneSession.heldInputSent`).
    func heldInputSent() async -> ContinuousClock.Instant? {
        var sent: [ContinuousClock.Instant?] = []
        for view in views {
            await sent.append(view.session?.heldInputSent())
            await sent.append(view.remote?.heldInputSent())
        }
        return sent.compactMap(\.self).max()
    }

    /// The remote driver runs a plain ssh shell now.
    var runsPlainShell: Bool {
        driver?.runsPlainShell ?? false
    }

    /// The host's answer for the plain shell (`RemotePaneDriver.plainShellIsIdle`).
    func plainShellIsIdle(timeout: Duration) async -> Bool? {
        await driver?.plainShellIsIdle(timeout: timeout)
    }

    private func makeDriver(_ hosts: RemoteHosts) -> RemotePaneDriver {
        let driver = RemotePaneDriver(name: name, hosts: hosts)
        driver.onPlainOwner = { [weak self] host in
            // A view becomes ready while SwiftUI builds it: the pane's
            // observable state changes on the next turn.
            let host = host as? SurfaceChannelHost
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.onEvent?(.plainShellRunsIn(host)) } }
        }
        return driver
    }

    /// The surface of `host` exists: its view can show the session.
    func viewReady(_ host: SurfaceChannelHost) {
        guard let view = view(of: host), !view.ready, !hasEnded else { return }
        view.ready = true
        switch transport {
        case .local:
            switch creation {
            case .made: view.session?.start()
            case .running: break
            case .none: create()
            }
        case .v1:
            switch creation {
            case .made: startV1Client(of: view)
            case .running: break
            case .none: findV1Session()
            }
        case .remote:
            driver?.start()
            view.remote?.start()
        }
    }

    /// The surface of `host` goes. The session keeps running.
    func detach(_ host: SurfaceChannelHost) {
        guard let index = views.firstIndex(where: { $0.host === host }) else { return }
        let view = views.remove(at: index)
        view.session?.stop()
        view.remote?.stop()
        view.v1?.stop()
        if views.isEmpty {
            stopV1Watch()
            // No surface shows the pane: the next one starts again.
            driver?.stop()
            driver = nil
            if case let .running(_, task) = creation {
                task.cancel()
                creation = .none
            }
            // The v1 session can end while no surface shows the pane.
            if runsV1Session { creation = .none }
        }
    }

    /// Whether the plain shell of a remote pane shows in `host`. nil when
    /// the pane runs no plain shell.
    func showsPlainShell(in host: SurfaceChannelHost) -> Bool? {
        driver?.showsPlainShell(in: host)
    }

    /// Whether the session sends the facts of the output of `host` (marks,
    /// bell, title). Then libghostty's callbacks for them do nothing
    /// there. A plain ssh shell and a v1 session send none. Each surface of a
    /// v1 pane gets the same output, so only the callbacks of the surface
    /// that the link reads act, and the pane hears each fact once.
    func sendsFacts(to host: SurfaceChannelHost) -> Bool {
        if runsV1Session { return !readsMessages(from: host) }
        return showsPlainShell(in: host) == nil
    }

    /// Whether the session sends the folder of `host`. Each surface keeps the
    /// folder for itself, so each surface of a v1 pane takes libghostty's.
    func sendsFolder(to host: SurfaceChannelHost) -> Bool {
        !runsV1Session && sendsFacts(to: host)
    }

    private func view(of host: SurfaceChannelHost) -> View? {
        views.first { $0.host === host }
    }

    // MARK: - The local session

    /// Makes the session or finds it, once for the pane, then starts the
    /// channel of each ready view. A server that does not come back ends
    /// the pane, as a channel that cannot reconnect does.
    private func create() {
        guard case let .local(endpoint) = transport, let launch else { return }
        let name = name
        let grid = views.first(where: \.ready)?.host.paneGrid() ?? PaneGrid(cols: 80, rows: 24)
        creations += 1
        let number = creations
        creation = .running(number, Task { [weak self] in
            var tries = 0
            // The first answer counts: a create whose reply was lost made the
            // session.
            var isNew: Bool?
            while !Task.isCancelled {
                do {
                    let connection = try await endpoint.connection()
                    if isNew == nil { isNew = await PaneSession.isNew(name, on: connection) }
                    try await PaneSession.create(on: connection, name: name, launch: launch, grid: grid)
                    self?.made(number, newShell: isNew == true && !launch.runsProgramFirst)
                    return
                } catch is CancellationError {
                    return
                } catch {
                    logger.info("pane \(name, privacy: .public): create failed: \(String(describing: error), privacy: .public)")
                }
                tries += 1
                if tries > Self.createTries {
                    self?.sessionEnded()
                    return
                }
                try? await Task.sleep(for: Self.createWait)
            }
        })
    }

    private func made(_ number: Int, newShell: Bool) {
        guard !hasEnded, case .running(number, _) = creation else { return }
        creation = .made
        NotificationCenter.default.post(name: .zmxSessionsChanged, object: nil)
        for view in views where view.ready {
            view.session?.start(newShell: newShell)
        }
    }

    // MARK: - The v1 session

    /// Asks `list` for the session before any attach, then attaches each
    /// ready view. When the session is gone, or `list` does not work, the
    /// pane gets a v2 session.
    private func findV1Session() {
        guard case let .v1(client, _) = transport else { return }
        let name = name
        creations += 1
        let number = creations
        creation = .running(number, Task { [weak self] in
            var presence = await client.presence(of: name)
            for _ in 1 ..< Self.v1Tries where presence == .unknown {
                try? await Task.sleep(for: Self.createWait)
                guard !Task.isCancelled else { return }
                presence = await client.presence(of: name)
            }
            self?.foundV1Session(presence, number)
        })
    }

    private func foundV1Session(_ presence: V1Client.Presence, _ number: Int) {
        guard !hasEnded, case .running(number, _) = creation, case let .v1(_, endpoint) = transport else { return }
        guard case let .live(shellPID) = presence else {
            if presence == .unknown {
                logger.error("pane \(self.name, privacy: .public): v1 list failed, so a v1 session can run on with no pane")
            } else {
                logger.info("pane \(self.name, privacy: .public): no v1 session")
            }
            KeptV1Sessions.shared.remove(name)
            transport = .local(endpoint)
            creation = .none
            create()
            return
        }
        logger.info("pane \(self.name, privacy: .public): attaching to the v1 session")
        creation = .made
        let tty = ProcessInspector.controllingTTYPath(pid: shellPID) ?? ""
        onEvent?(.state(MactermProtocol.State(pid: 0, shellPid: Int64(shellPID), pty: ProtocolBin(Data(tty.utf8)), cols: 0, rows: 0)))
        watchV1Foreground(shellPID: shellPID)
        for view in views where view.ready {
            startV1Client(of: view)
        }
    }

    private func startV1Client(of view: View) {
        guard case let .v1(client, _) = transport, let route = view.v1 else { return }
        let host = view.host
        host.paneFeed(PaneSession.resetScreen)
        view.v1Started = .now
        let shell = PlainShell(
            arguments: client.attachArguments(name), environment: client.environment, grid: host.paneGrid(), host: host
        ) { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.v1ClientExited(of: host) } }
        }
        route.setClient(shell)
        if shell == nil { v1ClientExited(of: host) }
    }

    /// The attach client ended: the session ended, or only the client did
    /// (its detach key). `list` tells which. The pane ends only when the
    /// session is gone: otherwise its program would run on with no pane.
    private func v1ClientExited(of host: SurfaceChannelHost) {
        guard !hasEnded, case let .v1(client, _) = transport, let view = view(of: host) else { return }
        view.v1?.setClient(nil)
        if view.v1Started.duration(to: .now) > Self.v1SettledAfter { view.v1EarlyExits = 0 }
        let wait = Self.createWait * min(view.v1EarlyExits, 10)
        view.v1EarlyExits += 1
        let name = name
        Task { [weak self] in
            let presence = await client.presence(of: name)
            if presence != .gone { try? await Task.sleep(for: wait) }
            guard let self, !hasEnded, let view = self.view(of: host) else { return }
            if presence == .gone {
                sessionEnded()
            } else {
                startV1Client(of: view)
            }
        }
    }

    private func watchV1Foreground(shellPID: pid_t) {
        v1Watch?.cancel()
        v1Watch = Task { [weak self] in
            var filter = V1ForegroundFilter()
            while !Task.isCancelled {
                guard let self else { return }
                if let report = filter.accept(ProcessInspector.foreground(ofShell: shellPID)) {
                    onEvent?(.foreground(report))
                }
                try? await Task.sleep(for: Self.v1WatchInterval)
            }
        }
    }

    private func stopV1Watch() {
        v1Watch?.cancel()
        v1Watch = nil
    }

    // MARK: - The session's messages

    /// A message of the session, from the channel of `host`. The link reads
    /// one channel (`readsMessages(from:)`), so the pane hears each message
    /// once.
    func receive(_ event: PaneLinkEvent, from host: SurfaceChannelHost) {
        guard !hasEnded, readsMessages(from: host) else { return }
        if case .ended = event {
            sessionEnded()
        } else {
            onEvent?(event)
        }
    }

    /// The session ended for certain: its shell exited, or it is not there
    /// after the create. Any view's channel can tell it.
    func receiveExit() {
        sessionEnded()
    }

    /// Whether the link reads the session's messages from the channel of
    /// `host`: the first view that is ready. Every channel of the session
    /// gets the same messages, so the link reads one copy and the pane hears
    /// each message once. The rule changes only when a view comes or goes,
    /// never with the lead.
    func readsMessages(from host: SurfaceChannelHost) -> Bool {
        views.first(where: \.ready)?.host === host
    }

    /// The shell's folder goes to every surface, which keeps it for itself,
    /// and to the pane once.
    func receiveCwd(_ path: String) {
        for view in views {
            view.host.setCwd(path)
        }
        onEvent?(.cwd(path))
    }

    /// The session ended. Every view stops, and the pane hears it once.
    private func sessionEnded() {
        guard !hasEnded else { return }
        hasEnded = true
        logger.info("pane \(self.name, privacy: .public): session ended")
        for view in views {
            view.host.markEnded()
            view.session?.stop()
            view.v1?.stop()
        }
        stopV1Watch()
        if runsV1Session { KeptV1Sessions.shared.remove(name) }
        driver?.stop()
        driver = nil
        onEvent?(.ended)
    }
}
