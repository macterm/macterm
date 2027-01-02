import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "PaneSession")

/// The size of the pane's surface, in cells and pixels.
struct PaneGrid: Equatable {
    var cols: UInt16
    var rows: UInt16
    var widthPx: UInt32 = 0
    var heightPx: UInt32 = 0
}

/// What a `PaneSession` drives: the surface that shows the pane. The
/// callbacks come in order on the session's own serial queue, never on the
/// main actor or the cooperative pool: a feed can wait for the terminal's
/// lock.
protocol PaneSessionHost: AnyObject, Sendable {
    /// Bytes for the terminal (output, or a snapshot).
    func paneFeed(_ data: Data)
    /// The surface's size now.
    func paneGrid() -> PaneGrid
    /// A snapshot of the pane starts or ends.
    func paneSnapshot(started: Bool)
    /// The session's pid, its shell's pid and its pty: at each attach.
    func paneState(_ state: MactermProtocol.State)
    /// The pty's foreground, when the session was asked for it: at an
    /// attach, and before the output that follows a change.
    func paneForeground(_ foreground: MactermProtocol.Foreground)
    /// An OSC 0/2 title. The session coalesces titles, and sends none from
    /// a snapshot: the current title comes after the foreground at an attach.
    func paneTitle(_ title: Data)
    /// The shell's folder (OSC 7), as a URL.
    func paneCwd(_ url: Data)
    /// An OSC 133 mark that the session parsed.
    func paneMark(_ mark: MactermProtocol.Mark)
    /// The session's run status: at each change, and at `hello` while it is
    /// not idle.
    func paneStatus(_ status: MactermProtocol.Status)
    /// The pty's line modes, when the session was asked for them.
    func paneTtyMode(_ mode: MactermProtocol.TtyMode)
    /// A channel to the session opened. `caps` are the session's: what it
    /// sends (`notification`).
    func paneChannelOpened(caps: [String])
    /// A desktop notification (OSC 9, OSC 777), once for each message.
    func paneNotification(title: Data, body: Data)
    /// The bell (BEL). The session coalesces bells.
    func paneBell()
    /// The session's attention flags: at an attach when one is set, and at
    /// each change (design/004 §6). All clear when the channel ends.
    func paneAttention(_ flags: MactermProtocol.Attention)
    /// Every OSC 7501 program status record of the pane: at an attach when
    /// the session holds one, and at each change. None when the channel
    /// ends.
    func paneProgramStatus(_ records: [MactermProtocol.ProgramRecord])
    /// The OSC 9;4 report of work that goes on (`set`, `indeterminate`): at
    /// an attach, and at each change. Its end is `remove` when the program
    /// sent that, and nil for `error`, `pause` and the end of the channel:
    /// a script of Macterm's own sends `remove` as a signal
    /// (`Pane.ownScript`), so no other end may look like it.
    func paneProgress(_ progress: MactermProtocol.Progress?)
    /// The session says whether this client leads: its size is the pty's.
    /// Nil when the channel ended: the next attach tells again.
    func paneLead(_ leader: Bool?)
    /// The shell exited. The session ended.
    func paneExited(code: UInt8?, signal: UInt8?)
    /// The channel ended with no exit. The session asks its endpoint for a
    /// connection again.
    func paneLinkLost()
    /// Input that the channel could not take (the link is down). The host
    /// keeps it for the next attach: a key never goes away with no sign.
    func paneInputUndelivered(_ data: Data)
    /// The endpoint has no connection to give, or the channel failed too
    /// often. The session stops. The pane has nothing to show.
    func paneGone()
}

/// Where a surface sends what the user does: keys, pastes, replies, the size
/// and the lead. A `PaneSession`, or the driver of a remote pane, which
/// answers some keys itself while the pane waits.
protocol PaneInputRoute: AnyObject, Sendable {
    func sendInput(_ data: Data)
    func claim(grid: PaneGrid?)
    func sendSize(_ grid: PaneGrid?)
    /// The user saw the pane: the session clears its attention flags.
    func seen()
    /// Whether a window shows the surface. A remote pane's channel pauses
    /// while no window shows it.
    func setVisible(_ visible: Bool)
}

extension PaneInputRoute {
    func seen() {}
    func setVisible(_: Bool) {}
}

extension PaneSessionHost {
    func paneSnapshot(started _: Bool) {}
    func paneState(_: MactermProtocol.State) {}
    func paneTitle(_: Data) {}
    func paneCwd(_: Data) {}
    func paneMark(_: MactermProtocol.Mark) {}
    func paneStatus(_: MactermProtocol.Status) {}
    func paneChannelOpened(caps _: [String]) {}
    func paneNotification(title _: Data, body _: Data) {}
    func paneBell() {}
    func paneAttention(_: MactermProtocol.Attention) {}
    func paneProgramStatus(_: [MactermProtocol.ProgramRecord]) {}
    func paneProgress(_: MactermProtocol.Progress?) {}
    func paneLead(_: Bool?) {}
    func paneLinkLost() {}
    func paneInputUndelivered(_: Data) {}
}

/// One surface's view channel on a pane's session, local or on a host: it
/// makes the session when a `launch` is given, opens a channel, attaches,
/// and feeds the host from the channel. A pane's `PaneLink` makes the
/// session once (`create`) and gives its views no launch.
///
/// The channel's state is the actor's. The surface's input, claims and
/// sizes come in from any thread: they go into one ordered stream of
/// commands, which the actor takes in order, so a caller never waits. The
/// writes to the channel go out on one serial queue, so a stalled server
/// never blocks the reading. The host's callbacks go out on another serial
/// queue, in the order of the channel, so a feed never holds a thread of the
/// cooperative pool.
///
/// One rule for a lost link: a channel that ends with no exit reports
/// `paneLinkLost`, and the session asks its endpoint for a connection again,
/// attaches again, and asks to resume from the last output byte that the
/// surface got (design/003 §7). The session then sends only the bytes after
/// it (`resumed`), and the screen and the scrollback stay. When the session
/// cannot resume (another epoch, or its ring lost the bytes), its snapshot
/// draws the pane over a cleared screen. The endpoint decides if there is a next connection
/// (`ServerEndpoint`): the local server tries for a few seconds, and a
/// host's link has none after it ended. An endpoint with no connection to
/// give ends the session with `paneGone`.
actor PaneSession: PaneInputRoute {
    /// What a new session runs: the launch that libghostty resolved for the
    /// pane (`ghostty_launch_resolve`), or nothing for a remote pane, whose
    /// session runs the user's login shell on the host.
    struct Launch: Equatable {
        var cwd: String?
        var argv: [String]?
        var env: [String]
        /// A program runs before the shell (`PaneStartCommand.Mode.wrapped`).
        /// It reads its keys at once, so they do not wait for a shell.
        var runsProgramFirst = false
    }

    /// Where a client can resume a session's output: the `epoch` of the
    /// session's `hello` and the offset after the last output byte that the
    /// surface shows.
    struct ResumePoint: Equatable {
        var epoch: UInt64
        var offset: UInt64
    }

    /// What a session leaves when it stopped (`finish`).
    struct Finished: Equatable {
        /// Where the next session for the same pane can resume.
        var resume: ResumePoint?
        /// The input that never reached a channel.
        var pendingInput: Data
    }

    /// What the surface asks, in the order that it asked.
    private enum Command {
        case start(newShell: Bool)
        case stop
        case input(Data)
        case claim(PaneGrid?)
        case size(PaneGrid?)
        case seen
        case visible(Bool)
        case finish(CheckedContinuation<Finished, Never>)
        case flush(CheckedContinuation<Void, Never>)
        case heldInputSent(CheckedContinuation<ContinuousClock.Instant?, Never>)
    }

    /// Clears the screen, the scrollback and the cursor.
    static let resetScreen = Data("\u{1B}[0m\u{1B}[3J\u{1B}[2J\u{1B}[H".utf8)

    /// A channel that fails or ends at once counts as a failed try. After
    /// more than this many in a row the pane is gone, so a server that drops
    /// each channel does not make a tight loop.
    private static let channelTries = 12
    private static let channelWait: Duration = .milliseconds(500)
    /// The limit of new attaches on one channel for a grid that changes
    /// before its snapshot. After the limit, the snapshot is drawn.
    static let attachAgainLimit = 3
    /// The most output bytes that wait for the host's feed. Then the reading
    /// waits for the host, so that the backlog stays in the channel, where
    /// its limit counts it (`PaneChannel.Buffering`).
    static let feedAhead = 256 * 1024
    /// The longest time that `heldInput` waits for the shell after an
    /// attach.
    static let shellStartWait: Duration = .seconds(2)
    /// How long the pane is quiet before a line mode is a sign that
    /// something reads (`readSign`).
    static let modeSettle: Duration = .milliseconds(200)
    /// The same for output that ends after text. It is longer, because a
    /// startup file can print `Loading… ` and work for a moment. Nobody
    /// answers a question faster.
    static let textSettle: Duration = .milliseconds(500)
    /// The longest time that `flushHeldInput` waits for the first attach:
    /// less than the server's wait for the app's `pane.surface`.
    static let flushWait: Duration = .milliseconds(1500)

    nonisolated let name: String
    private let host: any PaneSessionHost
    private let endpoint: any ServerEndpoint
    private let launch: Launch?
    private let wantsForeground: Bool
    private let wantsTty: Bool
    private let startWait: Duration
    private let commands: AsyncStream<Command>.Continuation
    /// The writes to the channel, in order.
    private let output = DispatchQueue(label: "PaneSession.output")
    /// The host's callbacks, in order.
    private let deliveries = DispatchQueue(label: "PaneSession.host", qos: .userInteractive)

    private var channel: PaneChannel?
    /// Where the next attach asks to resume. Nil while the surface shows
    /// no screen of a known offset: before the first output, and from the
    /// start of a snapshot to its draw.
    private var resume: ResumePoint?
    private var task: Task<Void, Never>?
    private var stopped = false
    /// The most input that waits for an attach or for the shell.
    private static let inputLimit = 1 << 20
    /// Input that came before the first channel. Over `inputLimit` the rest
    /// is dropped. At the first attach it becomes `heldInput`.
    private var pendingInput = Data()
    private var attached = false
    /// Input that waits for the shell: a layout's `run:` (libghostty's
    /// `initial_input`), and keys typed while the pane connects or while a
    /// new shell starts. The pty echoes input at once, so input sent before
    /// the shell reads shows before the login lines and the prompt, and again
    /// after them. It therefore waits until the shell reads input: an OSC 133
    /// mark after the prompt, or a run, which the session parses
    /// (`events.zig`). A shell with no marks, and a question of a startup
    /// file, get it when the pane seems to read (`readSign`). With no sign
    /// it goes after `startWait`. Input of another client (`flushHeldInput`)
    /// and a key that stops a program (`stopsProgram`) also send it. It goes
    /// once.
    ///
    /// All input of the pane keeps one order: keys, pastes and IME text that
    /// come while input waits here wait behind it, or the first letters of a
    /// new pane change places. Only a reply of the terminal goes at once
    /// (`TerminalReport`): a shell can query the terminal before its first
    /// prompt and wait for the answer. Each element is one write.
    private var heldInput: [Data] = []
    /// Input waits for the shell. True from the first attach of a new shell,
    /// also with nothing typed yet, and from the first attach of any session
    /// when input came before it.
    private var holding = false
    /// The session was made for this pane now, and runs a shell.
    private var isNewShell = false
    /// The line modes of the pty, when the session was asked for them.
    private var ttyMode: MactermProtocol.TtyMode?
    /// The line that the output ends in, followed while `holding`.
    private var outputLine = OutputLine()
    /// When the output or the line modes last changed.
    private var changedAt = ContinuousClock.now
    private var readWatch: Task<Void, Never>?
    /// How many of `heldInput` came before the first attach. Only these
    /// outlive a lost remote link (`finish`).
    private var heldBeforeAttach = 0
    /// The calls of `flushHeldInput` that wait for the first attach.
    private var flushes: [CheckedContinuation<Void, Never>] = []
    /// The calls of `heldInputSent` that wait.
    private var sentWaits: [CheckedContinuation<ContinuousClock.Instant?, Never>] = []
    /// When the last input was written to the session.
    private let writtenAt = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)
    private var holdTimer: Task<Void, Never>?
    /// A claim that came before the first attach.
    private var claimPending = false
    /// No window shows the surface: the channel's output pauses
    /// (`PaneChannel.setPaused`), and the session's messages still come.
    private var hidden = false
    /// The last pause or resume of the channel. The next one waits for it,
    /// so that they reach the server in order.
    private var pausing: Task<Void, Never>?

    init(
        name: String,
        launch: Launch?,
        wantsForeground: Bool,
        wantsTty: Bool = false,
        startWait: Duration = PaneSession.shellStartWait,
        resume: ResumePoint? = nil,
        host: any PaneSessionHost,
        endpoint: any ServerEndpoint
    ) {
        self.name = name
        self.resume = resume
        self.launch = launch
        self.wantsForeground = wantsForeground
        self.wantsTty = wantsTty
        self.startWait = startWait
        self.host = host
        self.endpoint = endpoint
        let (stream, commands) = AsyncStream.makeStream(of: Command.self)
        self.commands = commands
        // The stream, not the session, keeps this task: it ends with the
        // session.
        Task { [weak self] in
            for await command in stream {
                await self?.handle(command)
            }
        }
    }

    deinit {
        commands.finish()
    }

    /// Starts the session and the reading. Call it once. With `newShell`,
    /// the session was made now and its shell still starts: input waits until
    /// the shell reads (`heldInput`).
    nonisolated func start(newShell: Bool = false) {
        commands.yield(.start(newShell: newShell))
    }

    /// Ends the reading and the channel. The session keeps running.
    nonisolated func stop() {
        commands.yield(.stop)
    }

    /// Stops the session and waits until its reading ended and the host got
    /// every callback. Then no byte goes to the host any more. The result has
    /// the offset of the last byte that it got, and the input that never
    /// reached a channel, also input that came before this call and was not
    /// taken yet. A driver that starts a new session for the same pane takes
    /// both from here.
    nonisolated func finish() async -> Finished {
        await withCheckedContinuation { commands.yield(.finish($0)) }
    }

    /// Sends the input that waits for the shell now, and returns when it is
    /// written, so that input of another client (`pane run`), which does not
    /// pass through this session, goes behind it. Before the first attach it
    /// waits for it, at most `flushWait`.
    nonisolated func flushHeldInput() async {
        await withCheckedContinuation { commands.yield(.flush($0)) }
    }

    /// Returns when no input waits for the attach or the shell, and what
    /// waited is written. Unlike `flushHeldInput`, it sends nothing earlier.
    /// The result is when the last input was written.
    nonisolated func heldInputSent() async -> ContinuousClock.Instant? {
        await withCheckedContinuation { commands.yield(.heldInputSent($0)) }
    }

    /// Where the surface can resume now.
    var resumePoint: ResumePoint? {
        resume
    }

    private func handle(_ command: Command) {
        switch command {
        case let .start(newShell):
            guard task == nil, !stopped else { return }
            isNewShell = newShell
            task = Task { await run() }
        case .stop:
            shutDown()
        case let .input(data):
            input(data)
        case let .claim(grid):
            takeLead(grid)
        case let .size(grid):
            resize(grid)
        case .seen:
            write { try $0.send(MactermProtocol.Seen()) }
        case let .visible(visible):
            guard hidden == visible else { return }
            hidden = !visible
            if let channel, channel.pauses { setPaused(channel, hidden) }
        case let .finish(done):
            shutDown()
            let reading = task
            Task {
                await reading?.value
                await withCheckedContinuation { delivered in deliveries.async { delivered.resume() } }
                done.resume(returning: takeFinished())
            }
        case let .flush(done):
            flush(done)
        case let .heldInputSent(done):
            sentWaits.append(done)
            if stopped || (pendingInput.isEmpty && heldInput.isEmpty) { endSentWaits() }
        }
    }

    /// Ends each `heldInputSent`, after the writes before it.
    private func endSentWaits() {
        let waiting = sentWaits
        sentWaits = []
        output.async { [writtenAt] in
            let last = writtenAt.withLock { $0 }
            waiting.forEach { $0.resume(returning: last) }
        }
    }

    private func flush(_ done: CheckedContinuation<Void, Never>) {
        if !attached, !pendingInput.isEmpty, !stopped {
            flushes.append(done)
            guard flushes.count == 1 else { return }
            Task { [weak self] in
                try? await Task.sleep(for: Self.flushWait)
                await self?.endFlushes()
            }
            return
        }
        releaseHeldInput()
        output.async { done.resume() }
    }

    /// Ends each waiting flush, after the writes before it.
    private func endFlushes() {
        let waiting = flushes
        flushes = []
        output.async { waiting.forEach { $0.resume() } }
    }

    private func takeFinished() -> Finished {
        defer {
            heldInput = []
            heldBeforeAttach = 0
            pendingInput = Data()
        }
        // Input typed after the attach is lost with its link, as input that
        // goes at once is.
        return Finished(resume: resume, pendingInput: Data(heldInput.prefix(heldBeforeAttach).joined()) + pendingInput)
    }

    /// Calls the host on its queue, after every call that came before.
    nonisolated private func deliver(_ body: @escaping @Sendable (any PaneSessionHost) -> Void) {
        deliveries.async { [host] in body(host) }
    }

    private func shutDown() {
        stopped = true
        task?.cancel()
        endFlushes()
        endSentWaits()
        endHoldTasks()
        if let channel {
            self.channel = nil
            Task { await channel.close() }
        }
    }

    // MARK: - Input

    /// Keys, pastes and terminal replies. Input that the channel cannot take
    /// goes back to the host (`paneInputUndelivered`). Input that waits for
    /// the first attach or for the shell is returned by `finish`.
    nonisolated func sendInput(_ data: Data) {
        commands.yield(.input(data))
    }

    /// Takes the lead: this client's size becomes the pty's.
    nonisolated func claim(grid: PaneGrid?) {
        commands.yield(.claim(grid))
    }

    /// The user saw the pane: the session clears its attention flags and
    /// sends them again to every client.
    nonisolated func seen() {
        commands.yield(.seen)
    }

    /// Whether a window shows the surface. While none does, the channel's
    /// output pauses; when one shows it again, the session's snapshot draws
    /// the screen as it is now (design/003 §6). The title, the marks, the
    /// run state and the exit still come.
    nonisolated func setVisible(_ visible: Bool) {
        commands.yield(.visible(visible))
    }

    /// Tells the session the surface's size. Only the leader's size reaches
    /// the pty.
    nonisolated func sendSize(_ known: PaneGrid?) {
        commands.yield(.size(known))
    }

    private func input(_ data: Data) {
        if !attached {
            if pendingInput.count + data.count <= Self.inputLimit { pendingInput.append(data) }
            return
        }
        guard let channel else {
            deliver { $0.paneInputUndelivered(data) }
            // A key in a channel that ended reports it again.
            deliver { $0.paneLinkLost() }
            return
        }
        if holding, !TerminalReport.answers(data) || TerminalReport.isMouse(data) {
            if !Self.stopsProgram(data), heldInput.reduce(data.count, { $0 + $1.count }) <= Self.inputLimit {
                heldInput.append(data)
                watchForRead()
                return
            }
            // Too much to wait, or a key that acts now: what waits goes
            // first, then this.
            releaseHeldInput()
        }
        output.async { [host, name, writtenAt] in
            defer { writtenAt.withLock { $0 = .now } }
            do { try channel.sendInput(data) } catch ProtocolFrame.FrameError.tooLarge {
                // A paste over the frame limit never fits: the link is fine.
                logger.info("pane \(name, privacy: .public): input too large")
            } catch {
                logger.info("pane \(name, privacy: .public): input not sent: \(String(describing: error), privacy: .public)")
                host.paneInputUndelivered(data)
                host.paneLinkLost()
            }
        }
    }

    /// Whether `data` is Ctrl-C, Ctrl-\ or Ctrl-Z: the user stops a startup
    /// file that hangs.
    private static func stopsProgram(_ data: Data) -> Bool {
        data == Data([0x03]) || data == Data([0x1C]) || data == Data([0x1A])
    }

    private func takeLead(_ grid: PaneGrid?) {
        if !attached {
            claimPending = true
            return
        }
        write { try $0.send(MactermProtocol.Claim()) }
        resize(grid)
    }

    private func resize(_ known: PaneGrid?) {
        let grid = known ?? host.paneGrid()
        let resize = MactermProtocol.Resize(
            cols: grid.cols, rows: grid.rows,
            xpixel: Self.clamp(grid.widthPx), ypixel: Self.clamp(grid.heightPx)
        )
        write { try $0.send(resize) }
    }

    /// Writes on the channel, after every write that came before.
    private func write(_ body: @escaping @Sendable (PaneChannel) throws -> Void) {
        guard let channel else { return }
        output.async { [name] in
            do { try body(channel) } catch {
                logger.info("pane \(name, privacy: .public): send failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Pauses or resumes `channel`, after the request before it. A request
    /// that fails leaves the channel in a state that is not known: a resume
    /// that did not arrive would freeze the pane. The channel then closes,
    /// and the session attaches again as after a lost link.
    private func setPaused(_ channel: PaneChannel, _ paused: Bool) {
        let previous = pausing
        pausing = Task { [weak self, name] in
            await previous?.value
            do { try await channel.setPaused(paused) } catch {
                let reason = String(describing: error)
                logger.info("pane \(name, privacy: .public): pause=\(paused, privacy: .public) failed: \(reason, privacy: .public)")
                await self?.requestFailed(on: channel)
            }
        }
    }

    private func requestFailed(on failed: PaneChannel) {
        guard let channel, channel === failed else { return }
        // The events end at once: the reading sees the end of the channel.
        // The close waits for the link.
        channel.sink.finish()
        Task { await failed.close() }
    }

    private static func clamp(_ value: UInt32) -> UInt16 {
        UInt16(min(value, UInt32(UInt16.max)))
    }

    // MARK: - The reading

    private func run() async {
        var firstAttach = true
        var reconnected = false
        var tries = 0
        while !Task.isCancelled {
            let channels: any PaneChannelOpener
            do {
                channels = try await endpoint.paneChannels()
            } catch {
                if !(error is CancellationError), !Task.isCancelled {
                    logger.info("pane \(self.name, privacy: .public): no connection: \(String(describing: error), privacy: .public)")
                    deliver { $0.paneGone() }
                }
                return
            }
            // After a failed try, wait before the next one. The endpoint
            // answers first: one with no next connection ends the pane now.
            if tries > 0 { try? await Task.sleep(for: Self.channelWait) }
            if Task.isCancelled { return }
            do {
                // Only the first attach makes the session. A session that is
                // gone later ended: the server ends a session whose shell
                // exited, and a new shell here would hide that.
                if firstAttach, let launch {
                    // Only a test gives a launch here (`PaneLink` makes the
                    // session). On a relay, the create goes on the channel's
                    // own connection: a second `connection()` can be another
                    // link.
                    let link: any ServerLink = if let relay = channels as? any ServerLink {
                        relay
                    } else {
                        try await endpoint.connection()
                    }
                    isNewShell = await Self.isNew(name, on: link) == true && !launch.runsProgramFirst
                    try await createSession(on: link, launch)
                }
                let channel = try await channels.openChannel(session: name)
                guard install(channel) else {
                    await channel.close()
                    return
                }
                // A hidden surface's channel pauses before its attach: the
                // attach's snapshot still comes, and no output after it.
                if hidden, channel.pauses {
                    setPaused(channel, true)
                    await pausing?.value
                }
                let caps = channel.caps
                deliver { $0.paneChannelOpened(caps: caps) }
                let grid = host.paneGrid()
                let resuming = matchingResumePoint(channel)
                try sendAttach(channel, grid, resume: resuming)
                // The offset that the screen shows. Only a cleared screen
                // is at 0: a session with no output sends no snapshot.
                var shown = resuming?.offset
                if firstAttach {
                    // A pane that asks to resume keeps its screen. Its
                    // reset waits for a snapshot.
                    if resuming == nil {
                        deliver { $0.paneFeed(Self.resetScreen) }
                        shown = 0
                    }
                    firstAttach = false
                }
                if markAttached(channel) { takeLead(nil) }
                if !flushes.isEmpty {
                    releaseHeldInput()
                    endFlushes()
                }
                let started = Date()
                if await read(channel, reconnected: reconnected || resuming != nil, shows: shown, attachedAt: grid) {
                    return
                }
                reconnected = true
                // A channel that ends at once counts as a failed try.
                tries = Date().timeIntervalSince(started) < 2 ? tries + 1 : 0
                uninstall()
                channelEnded()
                deliver { $0.paneLinkLost() }
            } catch is CancellationError {
                return
            } catch let ProtocolControlError.errorResponse(info) where info.errorCode == .notFound && !firstAttach {
                deliver { $0.paneExited(code: nil, signal: nil) }
                return
            } catch is SessionSocket.Gone where !firstAttach {
                // The session's socket has no listener: the session ended
                // with no exit status (killed, or crashed), as a relay's
                // channel ends with an empty `exit`.
                deliver { $0.paneExited(code: nil, signal: nil) }
                return
            } catch {
                logger.info("pane \(self.name, privacy: .public): \(String(describing: error), privacy: .public)")
                if let channel = uninstall() {
                    await channel.close()
                    channelEnded()
                }
                tries += 1
            }
            if tries > Self.channelTries {
                deliver { $0.paneGone() }
                return
            }
        }
    }

    nonisolated private func sendAttach(_ channel: PaneChannel, _ grid: PaneGrid, resume: ResumePoint? = nil) throws {
        try channel.send(MactermProtocol.Attach(
            cols: grid.cols, rows: grid.rows,
            xpixel: Self.clamp(grid.widthPx), ypixel: Self.clamp(grid.heightPx),
            foreground: wantsForeground,
            tty: wantsTty,
            resumeEpoch: resume?.epoch,
            resumeOffset: resume?.offset
        ))
    }

    /// The point to resume on `channel`: only for the epoch of the session
    /// that the surface shows. Another epoch is another session process,
    /// whose offsets count from 0.
    private func matchingResumePoint(_ channel: PaneChannel) -> ResumePoint? {
        guard let point = resume, point.epoch == channel.epoch else { return nil }
        return point
    }

    /// The reading of `channel` ended: the next attach resumes after
    /// `offset`, the last output byte that the surface got. Nil when the
    /// screen shows no known offset: the next attach gets a snapshot.
    private func keepResumePoint(_ channel: PaneChannel, _ offset: UInt64?) {
        resume = channel.epoch.flatMap { epoch in offset.map { ResumePoint(epoch: epoch, offset: $0) } }
    }

    /// Reads events until the channel ends. True when the session ended (an
    /// exit) or the reading was cancelled.
    ///
    /// The snapshot of an attach is laid out at the attach's grid, with the
    /// cursor at an absolute row. Drawn at another grid, it puts the cursor
    /// on the wrong line, and the shell's redraw writes over lines (0430).
    /// So it is held until its end. When the grid changed while this client
    /// leads, it is dropped with the output after it, and the client attaches
    /// again at the new grid. The second snapshot has that output.
    ///
    /// It counts the output offset that the surface shows: a drawn
    /// snapshot's `offset` or a `resumed` offset, and the output bytes after
    /// it, from `start`, the offset that the screen shows at the attach. The
    /// relay's skip-ahead, the channel's own (`skipped`) and a resume drop
    /// output and bring a snapshot, which sets the count again. After
    /// `skipped` there is no count until that snapshot. When the channel
    /// ends, the count is the next attach's resume point.
    private func read(_ channel: PaneChannel, reconnected: Bool, shows start: UInt64?, attachedAt grid: PaneGrid) async -> Bool {
        var needsReset = reconnected
        // A resume's `resumed` comes before any output, and repeats the
        // offset. A channel that ends before it leaves the screen as it was.
        var offset = start
        // The offset of the snapshot that is in progress.
        var snapshotOffset: UInt64?
        defer { keepResumePoint(channel, offset) }
        var leads = false
        // The grid of the last attach, until its snapshot or the first
        // output: an attach to a session with no output gets no snapshot.
        var attachGrid: PaneGrid? = grid
        var attachesAgain = 0
        // The bytes of the snapshot that is in progress.
        var held: Data?
        var dropsOutput = false
        // The output bytes given to the host since the host last caught up.
        var unfed = 0
        for await event in channel.events {
            switch event {
            case let .output(data):
                if held != nil {
                    held?.append(data)
                } else if !dropsOutput {
                    attachGrid = nil
                    offset = offset.map { $0 + UInt64(data.count) }
                    deliver { $0.paneFeed(data) }
                    noteOutput(data)
                    unfed = await waitForHost(unfed + data.count)
                }
            case let .snapshotStart(start):
                // The first snapshot comes over the cleared screen. One after
                // a lost link comes over the old screen: clear it first.
                if needsReset {
                    deliver { $0.paneFeed(Self.resetScreen) }
                    needsReset = false
                }
                dropsOutput = false
                held = Data()
                // The screen changes: no offset until the snapshot is drawn.
                offset = nil
                snapshotOffset = start.offset
            case .snapshotEnd:
                let bytes = held ?? Data()
                held = nil
                let now = host.paneGrid()
                // The server ignores an attach of size 0.
                if leads, let laidOut = attachGrid, laidOut.cols != now.cols || laidOut.rows != now.rows,
                   now.cols > 0, now.rows > 0, attachesAgain < Self.attachAgainLimit
                {
                    attachesAgain += 1
                    attachGrid = now
                    dropsOutput = true
                    let change = "\(laidOut.cols)x\(laidOut.rows) to \(now.cols)x\(now.rows)"
                    logger.info("pane \(self.name, privacy: .public): grid \(change, privacy: .public), attach again")
                    // On the queue of the sizes, so that it goes after a
                    // resize that waits there.
                    write { [self] in try sendAttach($0, now) }
                    continue
                }
                attachGrid = nil
                deliver { $0.paneSnapshot(started: true) }
                if !bytes.isEmpty { deliver { $0.paneFeed(bytes) } }
                deliver { $0.paneSnapshot(started: false) }
                noteOutput(bytes)
                offset = snapshotOffset
                unfed = await waitForHost(unfed + bytes.count)
            case let .lead(leader):
                leads = leader
                // A client that starts to lead sends its size.
                if leader { resize(nil) }
                deliver { $0.paneLead(leader) }
            case let .foreground(foreground):
                deliver { $0.paneForeground(foreground) }
            case let .ttyMode(mode):
                ttyMode = mode
                changedAt = .now
                watchForRead()
                deliver { $0.paneTtyMode(mode) }
            case let .attention(flags):
                deliver { $0.paneAttention(flags) }
            case let .programStatus(records):
                deliver { $0.paneProgramStatus(records) }
            case let .progress(progress):
                // Only `set` and `indeterminate` report work that goes on.
                // `remove` goes on as it is (`PaneSessionHost.paneProgress`).
                // `error` and `pause` end the report's run (the session's
                // status and flags tell the result). A state that this
                // build does not know changes nothing.
                switch progress.state {
                case .set,
                     .indeterminate,
                     .remove: deliver { $0.paneProgress(progress) }
                case .error,
                     .pause: deliver { $0.paneProgress(nil) }
                case .unknown: break
                }
            case let .exit(exit):
                deliver { $0.paneExited(code: exit.code, signal: exit.signal) }
                return true
            case let .mark(mark):
                // After the prompt mark the shell may not own the tty yet,
                // and the pty would echo the input before the prompt.
                if mark.kind != .prompt { releaseHeldInput() }
                deliver { $0.paneMark(mark) }
            case let .status(status):
                // A program runs and reads its input.
                releaseHeldInput()
                deliver { $0.paneStatus(status) }
            case let .state(state):
                deliver { $0.paneState(state) }
            case let .title(title):
                deliver { $0.paneTitle(title) }
            case let .cwd(url):
                deliver { $0.paneCwd(url) }
            case let .notification(title, body):
                deliver { $0.paneNotification(title: title, body: body) }
            case .bell:
                deliver { $0.paneBell() }
            case .skipped:
                // The channel dropped output that the surface did not get.
                // The screen shows no known offset until the snapshot.
                offset = nil
            case let .resumed(resumed):
                // The bytes after the surface's offset follow: the screen
                // and the scrollback stay.
                needsReset = false
                offset = resumed.offset
            case .other:
                break
            }
        }
        return Task.isCancelled
    }

    /// With `unfed` bytes given to the host and not fed yet: at
    /// `feedAhead`, waits until the host got every call before, and gives
    /// 0. A terminal that feeds slower than the output comes then holds the
    /// reading, and the output waits in the channel, under its limit.
    private func waitForHost(_ unfed: Int) async -> Int {
        guard unfed >= Self.feedAhead else { return unfed }
        await withCheckedContinuation { caughtUp in deliveries.async { caughtUp.resume() } }
        return 0
    }

    /// Makes the session, or finds it. The server ends a session whose shell
    /// exited while no client read its status and makes a new one
    /// (`replace_exited`), as `zmx attach` did in v1.
    private func createSession(on connection: any ServerLink, _ launch: Launch) async throws {
        try await Self.create(on: connection, name: name, launch: launch, grid: host.paneGrid())
    }

    /// Whether `create` will start a shell for `name`: no session runs under
    /// the name. Nil when the server does not say.
    static func isNew(_ name: String, on connection: any ServerLink) async -> Bool? {
        do {
            let found = try await connection.call(MactermProtocol.SessionInfo.self, .init(id: name), timeout: .seconds(1))
            return found.session.state == .exited
        } catch let ProtocolControlError.errorResponse(info) where info.errorCode == .notFound {
            return true
        } catch {
            return nil
        }
    }

    /// Makes the session `name` at the size `grid`, or finds it. A pane's
    /// `PaneLink` calls it once for the pane, before any surface opens a
    /// channel, so that two windows make one session.
    static func create(on connection: any ServerLink, name: String, launch: Launch, grid: PaneGrid) async throws {
        let args = MactermProtocol.SessionCreate.Args(
            id: name,
            cwd: launch.cwd.map { ProtocolBin(Data($0.utf8)) },
            command: launch.argv.map { $0.map { ProtocolBin(Data($0.utf8)) } },
            cols: grid.cols,
            rows: grid.rows,
            env: launch.env.map { ProtocolBin(Data($0.utf8)) },
            replaceExited: true
        )
        _ = try await connection.call(MactermProtocol.SessionCreate.self, args)
    }

    /// The channel ended. The lead, the flags, the run status, the program
    /// records and the progress report were this channel's: the next attach
    /// tells them again. The session sends its flags, its status and its records at an
    /// attach only when they are not clear, so a copy kept here could stay
    /// wrong.
    private func channelEnded() {
        deliver { $0.paneLead(nil) }
        deliver { $0.paneAttention(MactermProtocol.Attention()) }
        deliver { $0.paneProgramStatus([]) }
        deliver { $0.paneProgress(nil) }
        deliver { $0.paneStatus(MactermProtocol.Status(state: .idle)) }
    }

    private func install(_ channel: PaneChannel) -> Bool {
        guard !stopped else { return false }
        self.channel = channel
        return true
    }

    /// The channel that was installed.
    @discardableResult
    private func uninstall() -> PaneChannel? {
        defer { channel = nil }
        return channel
    }

    /// An attach went out. The input from before the first attach becomes
    /// `heldInput`, and the input of a new shell waits from now on. True when
    /// a claim waited too.
    private func markAttached(_ channel: PaneChannel) -> Bool {
        if !attached {
            heldInput = pendingInput.isEmpty ? [] : [pendingInput]
            heldBeforeAttach = heldInput.count
            pendingInput = Data()
            holding = isNewShell || !heldInput.isEmpty
        }
        attached = true
        // A new channel tells the line modes and the screen again.
        ttyMode = nil
        outputLine = OutputLine()
        changedAt = .now
        if holding {
            // The wait starts again at each attach: the input went nowhere.
            holdTimer?.cancel()
            holdTimer = Task { [weak self, startWait] in
                try? await Task.sleep(for: startWait)
                guard !Task.isCancelled else { return }
                await self?.releaseHeldInput()
            }
        }
        defer { claimPending = false }
        return claimPending
    }

    /// The sign that something in the pane waits for input, as the time that
    /// the pane must be quiet for it: a program took the tty out of line mode
    /// (a line editor) or turned the echo off (a password), or the output
    /// ends after text (a question, or the prompt of a shell that reads in
    /// line mode). Nil with no sign.
    ///
    /// The text is no sign for input from before the attach: a layout's
    /// `run:` is for the prompt, never for a question before it.
    private var readSign: Duration? {
        if let ttyMode, !ttyMode.canonical || !ttyMode.echo { return Self.modeSettle }
        return outputLine.hasText && heldBeforeAttach == 0 ? Self.textSettle : nil
    }

    private func noteOutput(_ data: Data) {
        guard holding else { return }
        outputLine.add(data)
        changedAt = .now
        watchForRead()
    }

    /// While input waits, sends it when the pane seems to read and is quiet.
    private func watchForRead() {
        guard holding, !heldInput.isEmpty, readSign != nil, readWatch == nil else { return }
        readWatch = Task { [weak self] in
            while let wait = await self?.releaseWhenRead() {
                try? await Task.sleep(for: wait)
            }
        }
    }

    /// The time until the next look, or nil when there is none: the input
    /// went out, or a later change starts the watch again.
    private func releaseWhenRead() -> Duration? {
        guard !Task.isCancelled else { return nil }
        guard let settle = readSign else {
            readWatch = nil
            return nil
        }
        let quiet = changedAt.duration(to: .now)
        guard quiet >= settle else { return settle - quiet }
        readWatch = nil
        releaseHeldInput()
        return nil
    }

    private func endHoldTasks() {
        holdTimer?.cancel()
        holdTimer = nil
        readWatch?.cancel()
        readWatch = nil
    }

    /// Ends the hold and sends `heldInput`, once. A stopped session sends
    /// nothing, and `finish` gives the input back.
    private func releaseHeldInput() {
        guard holding, !stopped, let channel else { return }
        holding = false
        endHoldTasks()
        guard !heldInput.isEmpty else { return }
        let held = heldInput
        heldInput = []
        heldBeforeAttach = 0
        output.async { [host, name, writtenAt] in
            defer { writtenAt.withLock { $0 = .now } }
            for (index, data) in held.enumerated() {
                do { try channel.sendInput(data) } catch ProtocolFrame.FrameError.tooLarge {
                    logger.info("pane \(name, privacy: .public): held input too large")
                } catch {
                    logger.info("pane \(name, privacy: .public): held input not sent: \(String(describing: error), privacy: .public)")
                    host.paneInputUndelivered(Data(held[index...].joined()))
                    return
                }
            }
        }
        endSentWaits()
    }
}
