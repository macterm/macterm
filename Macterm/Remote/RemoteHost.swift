import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "RemoteHost")

/// One remote host, by its ssh destination (0264, design/005). It is the one
/// owner of the host's state. It keeps:
///
/// - the login, the check and the install;
/// - the link to the host's server, and its roaming link;
/// - the plain shells of a host with no server;
/// - the sessions of the host's panes;
/// - one backoff for the automatic tries.
///
/// - **One state** (`State`). The panes read it: `Pane.isRemoteLinkLost`,
///   `Pane.isRemoteLinkQuiet` and `Pane.isRemoteReconnecting` come from the
///   session table, not from a copy that something must keep in step. A
///   pane that shows a file reads the state of the connection itself.
/// - **A pane asks with `await`** (`attachment(for:pane:directory:prompts:)`). A login
///   or an install can wait minutes for the user: the call waits with it,
///   and every pane of the host waits for the same login. Task cancellation
///   ends a wait.
/// - **A lost pane waits for the host** (`nextTry(for:)`): a trigger of the
///   app (`reconnect`), after the host's backoff, or a key (`retry`).
/// - **One backoff for each host** (`RemoteReconnectPolicy`): the failure is
///   the host's, so N lost panes of one host make one streak.
/// - **The link pings its server** (`LinkHeartbeat`, every 3 s): a link
///   that does not answer closes, and its panes are lost in seconds.
@MainActor @Observable
final class RemoteHost {
    enum State {
        /// No connection, and no try runs.
        case idle
        case loggingIn
        /// The login is up: the host's server is checked, and connected.
        case checking
        /// The host has no server of this build: the user is asked to allow
        /// the install.
        case awaitingConsent
        case installing
        case ready(RemoteServers.Link)
        /// No server: each pane is a plain ssh shell over the login.
        case plain(SSHConnections.Route)
        /// The last try failed. The next automatic try waits for the
        /// backoff (`nextTryAt`).
        case unreachable(reason: String)

        var isTrying: Bool {
            switch self {
            case .loggingIn,
                 .checking,
                 .awaitingConsent,
                 .installing: true
            case .idle,
                 .ready,
                 .plain,
                 .unreachable: false
            }
        }
    }

    /// A step of a connect, which the state shows.
    enum Step {
        case loggingIn
        case checking
        case awaitingConsent
        case installing

        var state: State {
            switch self {
            case .loggingIn: .loggingIn
            case .checking: .checking
            case .awaitingConsent: .awaitingConsent
            case .installing: .installing
            }
        }
    }

    /// What a pane runs.
    enum Attachment {
        /// A channel to the session on the host's link. `create`: the
        /// session does not run: make it in this folder first.
        case channel(RemoteServers.Link, create: String?)
        /// No server on the host: a plain ssh shell (`ssh` arguments).
        case plain(arguments: [String])
        /// The session is gone from the host: the pane closes.
        case ended
    }

    /// What a connect gives.
    enum Opened {
        case link(RemoteServers.Link)
        case plain(SSHConnections.Route)
    }

    enum Failure: Error, Equatable, CustomStringConvertible {
        /// The host cannot be reached now. The pane is lost.
        case unreachable(String)
        /// The bundle has no host scripts, or the folder is too long for one
        /// argument.
        case noPlainShell

        var description: String {
            switch self {
            case let .unreachable(reason): reason
            case .noPlainShell: "no plain shell for this folder"
            }
        }
    }

    /// What the host knows of one session of its panes.
    struct SessionState: Equatable {
        /// The connection stopped, or the last try failed. Never persisted.
        var lost = false
        /// A try runs now for a lost pane, or a slow first connect runs.
        var reconnecting = false
        /// When the app told a client to make it. A second client of the
        /// same pane (in a second window) can ask before the host lists the
        /// new session, and a channel can drop before the session starts: in
        /// this time a missing session is made, not reported as gone.
        var created: Date?
        /// The folder of a session that the app told a client to make, until
        /// the session attaches.
        var creating: String?
        /// The roaming link that the session's channel runs on
        /// (`roamingGeneration`), nil for the ssh link. While that link is
        /// quiet, the pane looks lost (`isOnQuietLink`).
        var roamingLink: Int?
    }

    let destination: String
    private(set) var state: State = .idle {
        didSet {
            switch state {
            case .plain: if !isPlain { isPlain = true }
            case .ready: if isPlain { isPlain = false }
            default: break
            }
            connectionDidChange(from: oldValue)
        }
    }

    /// The host had a connection and lost it, or its last connect failed.
    /// It stays until the next connect works. False before the first
    /// connect. A pane that shows a file of the host reads it: that pane
    /// has no session and no driver (`Pane.isRemoteLinkLost`).
    private(set) var connectionEnded = false
    /// The first connect runs for more than `RemotePaneDriver.slowConnectAfter`.
    private var isConnectSlow = false
    @ObservationIgnored private var slowConnect: Task<Void, Never>?
    /// The requests that ask the host over its quiet link (`checkQuietLink`).
    private var quietAsks = 0
    /// One of them is the user's, so the login may follow it.
    @ObservationIgnored private var userAsks = false

    /// The host's panes are plain ssh shells: the user declined the server,
    /// or the host has no build. It stays while the connection is down,
    /// until a link to the server is ready.
    private(set) var isPlain = false
    /// The roaming link hears nothing from the host now
    /// (`LinkTransport.isQuiet`). The link stays and its panes keep their
    /// channels, but the host cannot be reached.
    private(set) var isQuiet = false
    private(set) var sessions: [String: SessionState] = [:]

    /// A launch starts the panes one after another. A pane that starts and
    /// installs again in this time after a notice, with no question, shows
    /// none. A key in a lost pane and each Connect always get their notice.
    static let installNoticePause: Duration = .seconds(10)
    @ObservationIgnored private var installNoticeAt: ContinuousClock.Instant?

    /// The install that the user asked for, while it runs (`installServer`).
    @ObservationIgnored private(set) var userInstall: Task<Void, Error>?
    /// How many of them started.
    @ObservationIgnored private(set) var userInstalls = 0

    /// The connect that runs has started to install the server.
    @ObservationIgnored private var installStarted = false
    /// Why the last connect failed, when it had started the install.
    @ObservationIgnored private(set) var installFailure: Error?
    /// The caller of `connectAsking` shows the reason of a failed install
    /// itself, so the connect that runs shows no notice.
    @ObservationIgnored private var callerShowsFailure = false
    /// The connect that runs asked the user for the install.
    @ObservationIgnored private var askedConsent = false
    @ObservationIgnored private unowned let owner: RemoteHosts
    /// The connect that runs. The token tells it from a later one.
    /// `prompts`: the login may ask the user.
    @ObservationIgnored private var opening: (token: UUID, prompts: Bool)?
    /// A connect ended: nil, or the reason of its failure.
    @ObservationIgnored private let opened = AsyncSignal<String?>()
    @ObservationIgnored private var tries: [String: AsyncSignal<Bool>] = [:]
    @ObservationIgnored private(set) var backoff = RemoteReconnectPolicy()
    /// Lists that failed on the current link, in a row.
    @ObservationIgnored private var listFailures = 0
    /// The roaming link (design/009), and the ssh link that it replaced as
    /// the host's link. Panes that attached over the ssh link stay on it
    /// until it ends.
    @ObservationIgnored private var transport: LinkTransport?
    @ObservationIgnored private var standby: RemoteServers.Link?
    /// The roaming link that did not answer, while a login runs past it
    /// (`openPast`). It is the host's link again when that login fails.
    @ObservationIgnored private var passedLink: RemoteServers.Link?
    /// The logins past the roaming link that failed. A request that started
    /// before a Cancel must not ask again after it.
    @ObservationIgnored private var failedPasses = 0
    /// The link whose end `watchEnd` waits for.
    @ObservationIgnored private weak var watchedLink: RemoteServers.Link?
    /// Tells a late event of an older roaming link from the current one.
    @ObservationIgnored private var roamingGeneration = 0

    init(destination: String, owner: RemoteHosts) {
        self.destination = destination
        self.owner = owner
    }

    private var configuration: RemoteHosts.Configuration { owner.configuration }

    /// The host's link to its server, when it is up.
    var link: RemoteServers.Link? {
        if case let .ready(link) = state { link } else { nil }
    }

    /// The time of the next automatic try. nil: a try may start now.
    var nextTryAt: Date? {
        backoff.nextAttempt
    }

    func isLost(_ session: String) -> Bool {
        sessions[session]?.lost ?? false
    }

    /// A try runs for the session, or, for a session on the quiet link, a
    /// request asks the host over that link or a login runs past it.
    func isReconnecting(_ session: String) -> Bool {
        (sessions[session]?.reconnecting ?? false) || (isOnQuietLink(session) && isReconnectingFiles)
    }

    /// The session's channel runs on the roaming link, and the link hears
    /// nothing from the host now (`isQuiet`). The channel stays, so the
    /// pane is live again with no try when a packet comes (0329).
    func isOnQuietLink(_ session: String) -> Bool {
        isQuiet && sessions[session]?.roamingLink == roamingGeneration
    }

    // MARK: - A pane that shows a file

    /// `Reconnecting` of a pane that shows a file, for the reasons of a
    /// terminal pane: a try runs for a lost connection, a first connect is
    /// slow, or a try asks over the quiet link or logs in past it.
    var isReconnectingFiles: Bool {
        if state.isTrying { return connectionEnded || isConnectSlow || isQuiet }
        return isQuiet && quietAsks > 0
    }

    private func connectionDidChange(from old: State) {
        switch state {
        case let .ready(link):
            connectionEnded = false
            if watchedLink !== link { watchEnd(of: link) }
        case .plain:
            connectionEnded = false
        case .unreachable:
            connectionEnded = true
            configuration.connectionEnded(destination)
        case .idle:
            // An install that failed did not end a connection.
            if !old.isTrying { connectionEnded = true }
            if connectionEnded { configuration.connectionEnded(destination) }
        case .loggingIn,
             .checking,
             .awaitingConsent,
             .installing:
            if !old.isTrying { watchSlowConnect() }
            return
        }
        slowConnect?.cancel()
        isConnectSlow = false
    }

    private func watchSlowConnect() {
        slowConnect = Task { [weak self] in
            try? await Task.sleep(for: RemotePaneDriver.slowConnectAfter)
            guard !Task.isCancelled else { return }
            self?.isConnectSlow = true
        }
    }

    /// A link that ends sooner than this counts as a failed try
    /// (`watchEnd`).
    private static let shortLinkLife: Duration = .seconds(10)

    /// A link that ends with no session on it tells nobody. The drivers of
    /// the terminal panes go first (`lost`, `decide`): `decide` counts the
    /// links that end. A link that ended soon takes the backoff, so that a
    /// host that ends each link is not tried again and again at once.
    private func watchEnd(of link: RemoteServers.Link) {
        watchedLink = link
        let start = ContinuousClock.now
        Task { [weak self] in
            for await _ in link.connection.events {}
            let life = ContinuousClock.now - start
            try? await Task.sleep(for: .seconds(1))
            guard let self, self.link === link else { return }
            if life < Self.shortLinkLife { backoff.tryFailed(now: Date()) }
            drop()
        }
    }

    /// How long the user waits for an answer over a quiet link before the
    /// login: the time of one keepalive (3 s) and its answer.
    private static let quietAnswerLimit: Duration = .seconds(4)

    /// A quiet link stays, and only its next packet makes it live. A try of
    /// a lost terminal pane, a key in a pane on the link, or an action of the
    /// user in a pane that shows a file (Connect, Reload, Back), asks the
    /// host over it: the panes that show files and the panes on the link say
    /// `Reconnecting` until the answer or the time limit. `prompts`: the user asked, so with no answer the login runs
    /// (`openPast`), also when the link is not quiet yet.
    func checkQuietLink(prompts: Bool) {
        guard let link, isQuiet || (prompts && link.isRoaming) else { return }
        guard quietAsks == 0 || (prompts && !userAsks) else { return }
        quietAsks += 1
        if prompts { userAsks = true }
        let passes = failedPasses
        let limit = answerLimit(prompts: prompts)
        Task { [weak self] in
            let answered = await link.list(timeout: limit) != nil
            guard let self else { return }
            if prompts {
                userAsks = false
                if !answered { _ = openPast(link, after: passes) }
            }
            quietAsks -= 1
        }
    }

    private func answerLimit(prompts: Bool) -> Duration {
        prompts && isQuiet ? Self.quietAnswerLimit : serverRequestTimeout
    }

    // MARK: - A pane

    /// What the pane runs now. It waits for a login, a check or an install
    /// that runs, and starts one when the host has no connection. `prompts`:
    /// the connect may ask the user (a login, the install). Only a pane's
    /// own start and a key in it may; an automatic try may not. Throws
    /// `Failure.unreachable` when the host cannot be reached: the pane is
    /// lost and waits for `nextTry(for:)`.
    func attachment(for session: String, pane: Pane, directory: String, prompts: Bool) async throws -> Attachment {
        while true {
            try Task.checkCancellation()
            switch state {
            case .idle,
                 .unreachable:
                open(prompts: prompts)
                try await waitForOpen(session, pane: pane)
            case .loggingIn,
                 .checking,
                 .awaitingConsent,
                 .installing:
                // A quiet try cannot answer a key: a key logs in itself.
                if prompts, opening?.prompts == false { open(prompts: true) }
                try await waitForOpen(session, pane: pane)
            case let .plain(route):
                settle(session, lost: false)
                guard let command = configuration.scripts?.plainCommand(directory: directory) else {
                    throw Failure.noPlainShell
                }
                return .plain(arguments: owner.connections.ttyArguments(route, destination, command))
            case let .ready(link):
                if let answer = try await decide(session, pane: pane, directory: directory, link: link, prompts: prompts) {
                    return answer
                }
            }
        }
    }

    /// Whether the plain shell with the host's pid `pid` waits at its
    /// prompt (0494, `HostCommands.shellIsIdle`). Only over a connection
    /// that is up: it never logs in. nil when the host gives no clear
    /// answer in `timeout`.
    func plainShellIsIdle(pid: Int32, timeout: Duration) async -> Bool? {
        guard let command = HostCommands.shellStateCommand(pid: pid),
              let outcome = try? await owner.connections.run(destination, command, login: false, timeout: timeout)
        else { return nil }
        return HostCommands.shellIsIdle(status: outcome.status, output: outcome.stdout)
    }

    /// Waits until the connect that runs ends. Throws when it failed.
    private func waitForOpen(_ session: String, pane: Pane) async throws {
        var failure = opening == nil ? nil : try await opened.wait()
        // Another connect started since: its end decides.
        if opening != nil { failure = nil }
        if case let .unreachable(reason) = state { failure = reason }
        if let failure {
            lose(session, pane: pane)
            throw Failure.unreachable(failure)
        }
    }

    private func decide(
        _ session: String, pane: Pane, directory: String, link: RemoteServers.Link, prompts: Bool
    ) async throws -> Attachment? {
        guard configuration.key != nil else { return .ended }
        let passes = failedPasses
        guard let listed = await link.list(timeout: answerLimit(prompts: prompts)) else {
            try Task.checkCancellation()
            // A roaming link whose transport still runs is waiting for the
            // network: the next trigger asks again. Only a dead transport
            // drops it (`roamingEnded`). A host that restarted never answers
            // on it, so a pane that may ask the user logs in past it.
            if link.isRoaming, link.connection.isOpen, self.link === link {
                if prompts, openPast(link, after: passes) {
                    try await waitForOpen(session, pane: pane)
                    return nil
                }
                backoff.tryFailed(now: Date())
                lose(session, pane: pane)
                throw Failure.unreachable("the roaming link did not answer")
            }
            // The link broke. Only a failure on the host's current link
            // counts, and drops it: another request may have made a new one
            // meanwhile. Two failures in a row are the host's answer.
            guard self.link === link else { return nil }
            drop()
            listFailures += 1
            guard listFailures < 2 else {
                listFailures = 0
                backoff.tryFailed(now: Date())
                lose(session, pane: pane)
                throw Failure.unreachable("the host's server did not list its sessions")
            }
            return nil
        }
        try Task.checkCancellation()
        listFailures = 0
        // A session whose shell exited: the list read its status, so the
        // host's server ends it, and a create replaces it.
        let found = listed.first { $0.name == session }
        var entry = sessions[session] ?? SessionState()
        // A reported folder with a control character, or a relative one, gives the project folder.
        let known = pane.hostSessionDirectory.map { HostCommands.isSafeHostFolder($0) ? $0 : directory }
        let justCreated = entry.created.map { Date().timeIntervalSince($0) < configuration.creationGrace } ?? false
        if found?.isRunning == true { entry.created = nil }
        let step = RemoteHosts.step(
            running: found?.isRunning == true,
            // A second client makes the session in the folder of the first create.
            sessionDirectory: justCreated ? known ?? entry.creating : known,
            justCreated: justCreated,
            projectDirectory: directory
        )
        entry.roamingLink = link.isRoaming ? roamingGeneration : nil
        switch step {
        case .attach:
            sessions[session] = entry
            settle(session, lost: false)
            if pane.hostSessionDirectory == nil { pane.hostSessionDirectory = directory }
            return .channel(link, create: nil)
        case let .create(folder):
            entry.created = Date()
            // The folder counts only when the session attaches
            // (`sessionAttached`): a create that fails must not make the
            // pane close later as gone.
            entry.creating = folder
            sessions[session] = entry
            settle(session, lost: false)
            return .channel(link, create: folder)
        case .gone:
            logger
                .info("remote pane: session=\(session, privacy: .public) is gone on \(self.destination, privacy: .public), the pane closes")
            forget(session)
            return .ended
        }
    }

    /// The session of this pane attached: it ran on the host, so from now
    /// on a missing session is gone and closes the pane.
    func sessionAttached(_ session: String, pane: Pane?) {
        let folder = sessions[session]?.creating
        sessions[session]?.creating = nil
        // No try runs now. A slow first connect can mark the pane after the
        // attachment (`firstConnectIsSlow`).
        if sessions[session]?.lost == false, sessions[session]?.reconnecting == true {
            sessions[session]?.reconnecting = false
        }
        guard let pane, pane.hostSessionDirectory == nil, let folder = folder ?? RemoteHosts.Target(pane)?.directory else { return }
        pane.hostSessionDirectory = folder
    }

    /// The pane's connection stopped: its channel ended with no exit, or its
    /// plain ssh exited 255. The pane is lost and waits for `nextTry(for:)`.
    func lost(_ session: String, pane: Pane?) {
        logger.info("remote pane: session=\(session, privacy: .public) host=\(self.destination, privacy: .public) lost")
        lose(session, pane: pane)
        // The next connect checks the connection again. A link that is still
        // open stays: a later connect made it, or the roaming link still
        // runs (`decide` drops it when it does not answer).
        switch state {
        case let .ready(link) where !link.connection.isOpen:
            drop()
        case .plain:
            drop()
        default:
            break
        }
    }

    /// Waits for the next try of a lost pane: a trigger of the app after the
    /// host's backoff (false), or a key in a view of the pane (true: the
    /// connect may ask the user).
    func nextTry(for session: String) async throws -> Bool {
        let signal = tries[session] ?? AsyncSignal<Bool>()
        tries[session] = signal
        return try await signal.wait()
    }

    /// The views of the session that wait for its next try now.
    func waiterCount(for session: String) -> Int {
        tries[session]?.count ?? 0
    }

    /// A key in a pane that waits, or Connect on the project screen
    /// (`LostHost.connect`): connect at once, and the login may ask.
    /// Every view of the pane tries.
    func retry(_ session: String) {
        installNoticeAt = nil
        if sessions[session]?.lost == true, sessions[session]?.reconnecting == false {
            sessions[session]?.reconnecting = true
        }
        tries[session]?.fire(true)
        if opening?.prompts == false { open(prompts: true) }
        // An automatic try can wait for the roaming link now.
        checkQuietLink(prompts: true)
    }

    /// The sweep of the app (a trigger: wake, a network change, activation,
    /// a project selection, a pane that became lost, a login, the host that
    /// answers again). After the host's backoff, its lost panes try again.
    /// Such a try never asks the user anything. `answered`: the host
    /// answers again, which clears the backoff.
    func reconnect(answered: Bool, now: Date) {
        let lost = sessions.filter { $0.value.lost && !$0.value.reconnecting }.map(\.key)
        // Only panes that show files wait: no driver connects for them.
        let connectsForFiles = connectionEnded && !sessions.values.contains(where: \.lost)
        guard !lost.isEmpty || connectsForFiles else { return }
        if answered { backoff.clear() }
        // A try runs now: its end decides.
        guard !state.isTrying, backoff.shouldAttempt(now: now) else { return }
        var woken = 0
        for session in lost {
            guard let signal = tries[session], !signal.isEmpty else { continue }
            sessions[session]?.reconnecting = true
            signal.fire(false)
            woken += 1
        }
        guard woken > 0 || connectsForFiles else { return }
        backoff.recordAttempt(now: now)
        if connectsForFiles { open(prompts: false) } else { checkQuietLink(prompts: false) }
        logger.info("remote host \(self.destination, privacy: .public): \(woken, privacy: .public) lost pane(s) try again")
    }

    /// The first connect of a pane whose session ran on the host (a pane
    /// that came back after a restart) runs long: the badge says
    /// `Reconnecting` until the session attaches or the connect fails. A new
    /// pane shows nothing, because its first connect can wait for a login
    /// question. A host whose link is ready connects no more: another view
    /// of the pane (a second window) can show it live.
    func firstConnectIsSlow(_ session: String, pane: Pane) {
        guard pane.hostSessionDirectory != nil, !isLost(session), !isReconnecting(session), link == nil else { return }
        logger.info("remote pane: session=\(session, privacy: .public) first connect is slow")
        sessions[session, default: SessionState()].reconnecting = true
    }

    /// The pane closed for good.
    func forget(_ session: String) {
        sessions[session] = nil
        tries[session] = nil
    }

    /// `lost`: no try runs now, and the badge says `Connection Lost`. Not
    /// lost: the session attaches. Either way a try ended.
    private func settle(_ session: String, lost: Bool) {
        var entry = sessions[session] ?? SessionState()
        if entry.lost != lost {
            logger.info("remote pane: session=\(session, privacy: .public) isRemoteLinkLost=\(lost, privacy: .public)")
            entry.lost = lost
        }
        entry.reconnecting = false
        if sessions[session] != entry { sessions[session] = entry }
    }

    private func lose(_ session: String, pane: Pane?) {
        settle(session, lost: true)
        // A lost pane reads no tty mode: its last one is stale.
        pane?.lineMode = nil
        configuration.hostLost(destination)
    }

    /// Sets the link state of a session. For tests of what reads it.
    func setLinkState(of session: String, lost: Bool, reconnecting: Bool) {
        sessions[session, default: SessionState()].lost = lost
        sessions[session, default: SessionState()].reconnecting = reconnecting
    }

    // MARK: - The connect

    /// Log in, then check and install the server. The end wakes the panes
    /// that wait. With `prompts` false, nothing asks the user: no login
    /// question, no install, no plain shell.
    private func open(prompts: Bool) {
        let token = UUID()
        opening = (token, prompts)
        installStarted = false
        askedConsent = false
        installFailure = nil
        callerShowsFailure = false
        state = .loggingIn
        let destination = destination
        let step: @MainActor (Step) -> Void = { [weak self] step in
            self?.show(step, of: token)
        }
        let connect = configuration.open ?? { [weak self] destination, prompts, step in
            guard let self else { throw CancellationError() }
            return try await connectLive(destination, prompts: prompts, step: step)
        }
        Task { [weak self] in
            let result: Result<Opened, Error>
            do {
                result = try await .success(connect(destination, prompts, step))
            } catch {
                logger.info("remote host \(destination, privacy: .public): \(String(describing: error), privacy: .public)")
                result = .failure(error)
            }
            guard let self else {
                if case let .success(.link(link)) = result { link.close() }
                return
            }
            finish(token, result)
        }
    }

    /// The user asked, and the roaming link did not answer: log in over ssh.
    /// The host can have restarted, and then the link is dead, but its
    /// transport waits for `LinkTransport.deadAfter`. Or only the network is
    /// away, so the link stays until the login works: after a Cancel or a
    /// failure it is the host's link again. `passes`: `failedPasses` when the
    /// request over the link started. False when nothing starts.
    private func openPast(_ link: RemoteServers.Link, after passes: Int) -> Bool {
        guard self.link === link, link.isRoaming, link.connection.isOpen, passes == failedPasses else { return false }
        logger.info("link: host=\(self.destination, privacy: .public) does not answer, ssh logs in")
        passedLink = link
        open(prompts: true)
        return true
    }

    /// End the roaming link that a login ran past.
    private func closePassedLink() {
        guard let link = passedLink else { return }
        passedLink = nil
        endRoaming()
        link.close()
    }

    /// A step of the connect `token`, when it is still the current one.
    private func show(_ step: Step, of token: UUID) {
        guard opening?.token == token else { return }
        if case .installing = step { installStarted = true }
        if case .awaitingConsent = step { askedConsent = true }
        state = step.state
    }

    private func connectLive(_ destination: String, prompts: Bool, step: @escaping @MainActor (Step) -> Void) async throws -> Opened {
        let route = try await owner.connections.connect(destination, prompts: prompts)
        // The user's decline for this name holds at each connect, also when
        // another name of the same host and user installed the server there
        // (issue 1414). A quiet try fails, as for a host with no server.
        if owner.declined.contains(destination) {
            guard prompts else { throw RemoteServers.Failure.declined }
            return .plain(route)
        }
        step(.checking)
        do {
            let link = try await owner.servers.connect(destination, login: prompts, install: prompts, step: step)
            return .link(link)
        } catch let failure as RemoteServers.Failure {
            // A quiet try leaves the choice of plain shells to the user.
            guard prompts else { throw failure }
            switch failure {
            case .declined:
                owner.decline(destination)
                return .plain(route)
            case .notInstalled,
                 .noWritableHome,
                 .unsupported,
                 .noBuild,
                 .notBundled:
                logger.info("remote host \(destination, privacy: .public): plain shells: \(failure.description, privacy: .public)")
                return .plain(route)
            default:
                // `.windowsHost` ends here on purpose: the plain-shell command is POSIX.
                throw failure
            }
        }
    }

    private func finish(_ token: UUID, _ result: Result<Opened, Error>) {
        guard opening?.token == token else {
            // A later connect replaced this one (a key, an install from
            // Settings). Its waiting panes wait for that one.
            if case let .success(.link(link)) = result { link.close() }
            return
        }
        opening = nil
        var failure: String?
        if case .success = result { closePassedLink() }
        switch result {
        case let .success(.link(link)):
            listFailures = 0
            backoff.clear()
            state = .ready(link)
            // One login serves every pane of the host. The sweep owns when a
            // lost pane connects again, so this never loops.
            configuration.hostDidConnect(destination)
            configuration.linkReady(destination, link)
            adoptRoaming(over: link)
        case let .success(.plain(route)):
            backoff.clear()
            state = .plain(route)
            configuration.hostDidConnect(destination)
        case let .failure(error):
            let reason = String(describing: error)
            failure = reason
            // Every pane that waits shares this connect and its notice.
            if installStarted {
                installFailure = error
                if !callerShowsFailure { reportConnectInstallFailure(error) }
            }
            backoff.tryFailed(now: Date())
            if let link = passedLink, link.connection.isOpen {
                passedLink = nil
                failedPasses += 1
                state = .ready(link)
                // The host answered on it during the login.
                if !isQuiet { configuration.hostAnswered(destination) }
            } else {
                closePassedLink()
                state = .unreachable(reason: reason)
            }
        }
        opened.fire(failure)
    }

    /// Waits for a connect that may ask the user (a new project's folder
    /// check). The state after it says what came of it. `showsFailure`: the
    /// caller shows `installFailure` itself. When its task is cancelled, the
    /// notice shows.
    func connectAsking(showsFailure: Bool = false) async {
        installNoticeAt = nil
        switch state {
        case .idle,
             .unreachable:
            open(prompts: true)
        case .loggingIn,
             .checking,
             .awaitingConsent,
             .installing:
            if opening?.prompts == false { open(prompts: true) }
        case .ready,
             .plain:
            return
        }
        // Another step (an install from Settings) can replace this connect:
        // wait for the one that is current.
        if showsFailure { callerShowsFailure = true }
        while opening != nil {
            do {
                _ = try await opened.wait()
            } catch {
                if showsFailure { callerShowsFailure = false }
                return
            }
        }
    }

    /// Install the server on a host where the user declined it, after the
    /// user's click. New panes then get sessions; a plain shell stays plain.
    /// A second decline keeps the host plain. A name where the user declined
    /// asks again before anything reaches the host's server, also when
    /// another name of the host installed it. The decline stays until the
    /// link is open, so no background read uses the server while the
    /// question is up (issue 1414).
    ///
    /// When the login works and the install fails, a host that was plain
    /// stays plain: its panes still say that they need the server.
    ///
    /// Two requests at the same time are one question.
    func installServer() async throws {
        if let userInstall { return try await userInstall.value }
        userInstalls += 1
        let task = Task { try await self.runInstall() }
        userInstall = task
        defer { userInstall = nil }
        try await task.value
    }

    private func runInstall() async throws {
        while opening != nil {
            _ = try await opened.wait()
        }
        let wasDeclined = isDeclined
        let wasPlain = isPlain || wasDeclined
        // The user's install drops the connection, which did not end.
        let ended = connectionEnded
        drop()
        connectionEnded = ended
        let token = UUID()
        opening = (token, true)
        state = .loggingIn
        var failure: Error?
        do {
            let route = try await owner.connections.connect(destination)
            if opening?.token == token { state = .checking }
            do {
                let link = try await owner.servers.connect(destination, ask: wasDeclined, step: { [weak self] step in
                    self?.show(step, of: token)
                })
                owner.undecline(destination)
                if opening?.token == token {
                    backoff.clear()
                    state = .ready(link)
                    configuration.linkReady(destination, link)
                    adoptRoaming(over: link)
                } else {
                    link.close()
                }
            } catch RemoteServers.Failure.declined {
                owner.decline(destination)
                if opening?.token == token { state = .plain(route) }
                failure = RemoteServers.Failure.declined
            } catch let refused as RemoteServers.Failure where wasPlain && refused.keepsLogin {
                if opening?.token == token { state = .plain(route) }
                failure = refused
            }
        } catch {
            if opening?.token == token { state = .idle }
            failure = error
        }
        if opening?.token == token {
            opening = nil
            opened.fire(nil)
        }
        if let failure {
            logger.info(
                "remote host \(self.destination, privacy: .public): no install: \(EnglishErrorText.describe(failure), privacy: .public)"
            )
            throw failure
        }
    }

    /// The user declined the server for this name.
    var isDeclined: Bool { owner.declined.contains(destination) }

    private func reportConnectInstallFailure(_ error: Error) {
        let now = ContinuousClock.now
        if !askedConsent, let installNoticeAt, now - installNoticeAt < Self.installNoticePause { return }
        installNoticeAt = now
        reportInstallFailure(error)
    }

    func reportInstallFailure(_ error: Error) {
        owner.onInstallFailed?(destination, error)
    }

    /// Forget the host's link: the next pane checks the connection again.
    func drop() {
        switch state {
        case let .ready(link):
            link.close()
            state = .idle
            if link.isRoaming { endRoaming() }
        case .plain:
            state = .idle
        default:
            break
        }
    }

    // MARK: - The roaming link

    /// Opens a roaming link over the host's ssh link, in the background. If
    /// it works, it becomes the host's link: new attaches use it, and it
    /// survives sleep and a new network. The ssh link stays for the panes that
    /// attached over it. A host that cannot do it keeps the ssh link.
    /// A failed open tries again (`RoamingLink.tries`), while the ssh link
    /// is still the host's link.
    private func adoptRoaming(over ssh: RemoteServers.Link) {
        let connections = owner.connections
        let enabled = configuration.roamingEnabled()
        roamingGeneration += 1
        let generation = roamingGeneration
        let destination = destination
        setQuiet(false)
        let events = RoamingLink.Events(
            dead: { [weak self] in
                Task { @MainActor in self?.roamingEnded(generation: generation) }
            },
            quiet: { [weak self] in
                Task { @MainActor in self?.roamingQuiet(generation: generation) }
            },
            answered: { [weak self] in
                Task { @MainActor in self?.roamingAnswered(generation: generation) }
            }
        )
        Task { [weak self] in
            for attempt in 0 ..< RoamingLink.tries {
                if attempt > 0 {
                    try? await Task.sleep(for: RoamingLink.retryAfter)
                }
                // The host may have changed since the connect.
                guard let wrongKey = self?.roamingTry(over: ssh, generation: generation, attempt: attempt) else { return }
                let outcome = await RoamingLink.open(
                    destination: destination,
                    over: ssh,
                    connections: connections,
                    enabled: enabled,
                    wrongKey: wrongKey,
                    events: events
                )
                switch outcome {
                case .unsupported:
                    return
                case .failed:
                    continue
                case let .opened(opened):
                    self?.adopt(opened, over: ssh, generation: generation)
                    return
                }
            }
        }
    }

    /// Whether this try of the roaming link uses the test's wrong key
    /// (`Configuration.roamingWrongKey`), or nil when the ssh link is no
    /// longer the host's link.
    private func roamingTry(over ssh: RemoteServers.Link, generation: Int, attempt: Int) -> Bool? {
        guard link === ssh, roamingGeneration == generation else { return nil }
        return configuration.roamingWrongKey(attempt)
    }

    private func adopt(_ opened: RoamingLink.Opened, over ssh: RemoteServers.Link, generation: Int) {
        // The host may have changed while the link opened.
        guard link === ssh, roamingGeneration == generation else {
            opened.link.close()
            opened.transport.stop()
            return
        }
        standby?.close()
        standby = ssh
        transport?.stop()
        transport = opened.transport
        state = .ready(opened.link)
        setQuiet(opened.transport.isQuiet)
    }

    /// The roaming link of this generation stopped or started to hear the
    /// host. The state comes from the transport, not from the event, so
    /// events in a different order give the same result.
    private func roamingQuiet(generation: Int) {
        guard roamingGeneration == generation, let transport else { return }
        let quiet = transport.isQuiet
        logger.info("link: host=\(self.destination, privacy: .public) quiet=\(quiet, privacy: .public)")
        setQuiet(quiet)
    }

    /// The roaming link of this generation heard its host after a gap. A
    /// pane that went lost in the gap (on the ssh standby, or a try that
    /// failed on this link) has no other sign that the host is back.
    /// Without this, the backoff (up to 60 s) decides.
    private func roamingAnswered(generation: Int) {
        guard roamingGeneration == generation, transport != nil else { return }
        logger.info("link: host=\(self.destination, privacy: .public) answers again")
        configuration.hostAnswered(destination)
    }

    private func setQuiet(_ quiet: Bool) {
        if isQuiet != quiet { isQuiet = quiet }
    }

    /// The link ended by itself: no packet for a long time. The panes on it
    /// are lost, and the next connect uses ssh.
    private func roamingEnded(generation: Int) {
        guard roamingGeneration == generation else { return }
        if passedLink != nil {
            connectionEnded = true
            return closePassedLink()
        }
        guard let link, link.isRoaming else { return }
        logger.info("link: host=\(self.destination, privacy: .public) ended")
        drop()
    }

    private func endRoaming() {
        roamingGeneration += 1
        setQuiet(false)
        transport?.stop()
        transport = nil
        standby?.close()
        standby = nil
    }

    /// The network changed or the Mac woke: the roaming link uses a new
    /// socket, so that its packets leave on the new path.
    func networkDidChange() {
        transport?.pathChanged()
    }
}

/// Wakes every task that waits, with one value. A waiting task that is
/// cancelled throws `CancellationError` at once.
@MainActor
final class AsyncSignal<Value: Sendable> {
    private var waiters: [UUID: CheckedContinuation<Value, Error>] = [:]

    var isEmpty: Bool {
        waiters.isEmpty
    }

    var count: Int {
        waiters.count
    }

    func wait() async throws -> Value {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters[id] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
            }
        }
    }

    func fire(_ value: Value) {
        let all = waiters
        waiters = [:]
        for continuation in all.values {
            continuation.resume(returning: value)
        }
    }
}
