import CoreGraphics
import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "Pane")

/// A pane is the leaf of the split tree: one terminal, or one Markdown file.
@MainActor @Observable
final class Pane: Identifiable {
    /// The fixed name of the What's New file (design 019 §6), which is not a
    /// path.
    nonisolated static let whatsNewFile = "macterm:whats-new"

    /// What a pane shows: one or the other, as the server's model has it
    /// (design/019 §2). A pane never changes from one to the other.
    enum Content: Equatable {
        /// A session, by its name.
        case terminal(session: String)
        /// A Markdown file: an absolute path on the pane's host, or
        /// `macterm:whats-new`. The pane has no session, no shell and no
        /// terminal view.
        case markdown(file: String)
    }

    /// The pane's id. For a terminal pane, it is also the session id. A
    /// restore keeps it.
    let id: UUID
    let projectPath: String
    /// The project this pane currently belongs to — the ROUTING identity used
    /// to locate the pane's tab (notification-click navigation bakes this into
    /// `userInfo`; the quit sweep groups panes by it). Restampable because a tab
    /// can be moved between projects (`AppState.moveTab`); `rebind(projectID:)`
    /// updates it. Distinct from SESSION identity (`sessionName`/`sessionSlug`/
    /// `projectPath`/`remoteSpec`), which stays tied to where the session was
    /// created and must NOT change on a move — the shell keeps running on its
    /// original host under its original name.
    private(set) var projectID: UUID
    /// The pane's zmx session name (`macterm-<slug>-<hex>`), fixed at creation
    /// and — once persistence lands — stored verbatim in the snapshot, never
    /// re-derived: the slug embeds the project *at creation*, and a later
    /// project rename must not orphan the session. The slug comes from the
    /// project path's basename (which is the project's name for every project
    /// added from a folder); callers with a better label (quick terminal)
    /// pass `sessionSlug` explicitly, and splits inherit the source pane's.
    /// nil for a pane that shows a Markdown file: it has no session.
    var sessionName: String? {
        if case let .terminal(session) = content { session } else { nil }
    }

    /// The Markdown file that the pane shows, or nil for a terminal pane.
    var markdownFile: String? {
        if case let .markdown(file) = content { file } else { nil }
    }

    /// The Markdown file of a local pane, as a URL of this Mac:
    /// `macterm:whats-new` is the file of the app in the user's language
    /// (`WhatsNew.fileURL`). Nil for a terminal pane and a remote pane (the
    /// path is on the host).
    var localMarkdownURL: URL? {
        guard !isRemote, let markdownFile else { return nil }
        if markdownFile == Self.whatsNewFile { return WhatsNew.fileURL() }
        guard markdownFile.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: markdownFile)
    }

    /// The Markdown file that the document view reads: on this Mac, or on
    /// the host of a remote pane (`RemoteFile`).
    var markdownURL: URL? {
        localMarkdownURL ?? remoteMarkdownFile?.url
    }

    /// The Markdown file of a remote pane, on its host.
    var remoteMarkdownFile: RemoteFile? {
        guard let markdownFile, markdownFile.hasPrefix("/"), let target = RemoteHosts.Target(self) else { return nil }
        return RemoteFile(destination: target.destination, path: markdownFile)
    }

    /// The pane shows What's New in Macterm v2: a file of the app, which the
    /// user does not edit.
    var showsWhatsNew: Bool { markdownFile == Self.whatsNewFile }

    /// What the pane shows. Only the file can change (`showMarkdown`).
    private(set) var content: Content
    /// The raw slug this pane's session was named under, so a split-off
    /// sibling groups under the same project in `zmx ls`.
    let sessionSlug: String
    /// Whether this pane's project is remote (#104) — its `projectPath` is an
    /// scp-style spec and its session lives on the remote host. Cached at
    /// init.
    let isRemote: Bool
    /// The remote host name for display fallback (`processTitle` shows it
    /// while no remote process name is known). nil for local panes.
    let remoteHost: String?
    /// The parsed scp-style spec for a remote pane (`.remote(user,host,dir)`),
    /// or nil for a local pane. Cached at init so the spawn (`TerminalContent.ensureNSView`)
    /// and teardown (`killPersistentSession`) paths don't re-parse
    /// `projectPath` — they read this instead.
    @ObservationIgnored
    let remoteSpec: ProjectPath?
    /// For a remote pane, the host folder of its session, once its session
    /// attached on the host's server (0057, `RemoteHost.sessionAttached`):
    /// the folder of its creation, then the shell's own (OSC 7) at each
    /// save. nil: the pane never had a v2 session there (a new pane, or one
    /// from before v2), so a missing session is made. When it is set and
    /// the session is gone, the pane closes. It is persisted
    /// (`PaneSnapshot.hostSessionDirectory`).
    @ObservationIgnored
    var hostSessionDirectory: String?
    /// The host of a remote pane (`RemoteHosts.host(of:)`), set when its
    /// first view asks. The pane reads its link state from it. A host lives
    /// for the run of the app.
    var linkHost: RemoteHost?

    /// A remote pane whose connection stopped or failed (its host's session
    /// table, 0264): the app tries again by itself, and a key connects at
    /// once. Its frozen screen is not dimmed: its cursor is faint and does
    /// not blink (`GhosttyTerminalNSView.isCursorDisabled`), and its badge row
    /// says `Connection Lost` (`TerminalPane`), so that it does not look
    /// live. A pane that shows a file of the host has no session: it reads
    /// the host's connection (`RemoteHost.connectionEnded`). Never
    /// persisted.
    var isRemoteLinkLost: Bool {
        guard let linkHost else { return false }
        return sessionName.map(linkHost.isLost) ?? linkHost.connectionEnded
    }

    /// A try runs now for a lost pane, or a slow first connect runs for a
    /// pane that came back after a restart (`RemoteHost.firstConnectIsSlow`),
    /// or a request or a login runs for the quiet link of the pane
    /// (`RemoteHost.isReconnecting`): its badge says `Reconnecting`. Never persisted.
    var isRemoteReconnecting: Bool {
        guard let linkHost else { return false }
        return sessionName.map(linkHost.isReconnecting) ?? linkHost.isReconnectingFiles
    }

    /// The badge of a remote pane whose connection is lost or slow, or nil.
    enum RemoteLinkBadge: CaseIterable {
        /// A try, or a slow first connect, runs now.
        case reconnecting
        /// No try runs now.
        case lost
    }

    /// A remote pane on a roaming link that heard nothing from its host for
    /// 10 s (`RemoteHost.isOnQuietLink`, 0329). It looks lost: the faint
    /// cursor and `Connection Lost`. Its channel stays, so it is live again
    /// with no try when a packet comes. It is not `isDisconnected`: the
    /// sweep tries nothing for it. Never persisted.
    var isRemoteLinkQuiet: Bool {
        guard let linkHost else { return false }
        return sessionName.map(linkHost.isOnQuietLink) ?? linkHost.isQuiet
    }

    /// The pane shows the signs of a lost connection: its link is lost, or
    /// its roaming link is quiet.
    var looksRemoteLinkLost: Bool {
        isRemoteLinkLost || isRemoteLinkQuiet
    }

    var remoteLinkBadge: RemoteLinkBadge? {
        if isRemoteReconnecting { return .reconnecting }
        return looksRemoteLinkLost ? .lost : nil
    }

    /// The command the pane runs when its shell starts (`PaneStartCommand`).
    /// nil for a plain shell.
    let start: PaneStartCommand?
    /// Shell binary to launch as the pane's program. nil → resolved from the
    /// ghostty config / login shell at surface-creation time.
    let shell: String?
    /// Extra environment variables for the spawned shell. nil/empty → none.
    let env: [String: String]?
    /// The latest foreground that the pane's session reported, and when it
    /// came (`ForegroundSample`): the same input for local and remote panes
    /// (`applyForeground`). nil before the first report, and while no
    /// channel is up: a state the busy-close policy treats conservatively.
    /// Republished only when the report changes.
    private(set) var foregroundSample: ForegroundSample?

    /// The basename of the pane's live foreground process — a running command
    /// (`hx`, `btop`), or the pane's shell when idle at a prompt (so a nested
    /// `zsh` launched inside `nu` shows `zsh`). This is the tab name's
    /// default source. Reads through `foregroundSample`; the setter is a
    /// seam for tests. Reports go through `applyForeground`.
    var foregroundProcessName: String? {
        get { foregroundSample?.name }
        set {
            guard let newValue else {
                foregroundSample = nil
                return
            }
            foregroundSample = ForegroundSample(
                name: newValue,
                isIdleShell: ProcessInspector.isShellProcessName(newValue),
                sampledAt: Date()
            )
        }
    }

    /// A title that a foreground *program* set with OSC 0/2 (claude's session
    /// summary, ssh's `user@host`). When present it wins over
    /// `foregroundProcessName` in `displayTitle`. The escape sequence has no
    /// provenance: a shell that titles from its prompt (nushell, Starship)
    /// looks the same as a program that names its session. So
    /// `receiveReportedTitle` judges it against the session's foreground
    /// report, which comes in order with the output.
    private(set) var programTitle: String?

    /// The AI coding agent in this pane's foreground (claude, codex, …), for
    /// the sidebar's agent logo. Matched again only when the report changes
    /// (`applyForeground`).
    private(set) var agentIcon: AgentIcon?

    /// The session's attention flags (design/004 §6). `unseen`: a run ended
    /// and no client showed the pane since. `failed`: that run failed.
    /// `bell`: the bell rang. `output`: a program printed (`ProgramBadge.output`).
    /// The session keeps them, also while the app is
    /// quit. It sends them on the pane's channel (`receiveAttention`). The
    /// badges and the Dock badge read them. Each change posts
    /// `.paneAttentionDidChange`.
    private(set) var attention = MactermProtocol.Attention() {
        didSet {
            guard attention != oldValue else { return }
            NotificationCenter.default.post(name: .paneAttentionDidChange, object: id)
        }
    }

    private static func onlyOutputDiffers(_ a: MactermProtocol.Attention, _ b: MactermProtocol.Attention) -> Bool {
        var a = a
        a.output = b.output
        return a == b
    }

    func receiveAttention(_ flags: MactermProtocol.Attention) {
        guard flags != attention else { return }
        let text = "unseen=\(flags.unseen) failed=\(flags.failed) bell=\(flags.bell) output=\(flags.output)"
        // A pane that the user sees gets and clears `output` up to twice a
        // second while its program prints.
        if Self.onlyOutputDiffers(flags, attention) {
            logger.debug("pane \(self.id, privacy: .public) attention: \(text, privacy: .public)")
        } else {
            logger.info("pane \(self.id, privacy: .public) attention: \(text, privacy: .public)")
        }
        attention = flags
    }

    /// The user looked at the pane. The flags and the `unseen` flag of each
    /// record clear here at once, and the session clears its own
    /// (`sendSeenToSession`). A `.done` run state goes back to `.idle`,
    /// because it is the `unseen` flag.
    func markSeen() {
        let unseenRecords = programRecords.contains(where: \.unseen)
        guard attention != MactermProtocol.Attention() || unseenRecords else { return }
        if unseenRecords || !Self.onlyOutputDiffers(attention, MactermProtocol.Attention()) {
            logger.info("pane \(self.id, privacy: .public) seen")
        } else {
            logger.debug("pane \(self.id, privacy: .public) seen")
        }
        // The records first: the change of the flags posts a notice.
        if unseenRecords {
            programRecords = programRecords.map { record in
                var record = record
                record.unseen = false
                return record
            }
        }
        attention = MactermProtocol.Attention()
        sendSeenToSession()
    }

    /// Every OSC 7501 record of the pane's session, as the session sent
    /// them last. The session sends all of them at each change, and at an
    /// attach when it has one. They clear when the session sends none, when
    /// the channel ends (`PaneSession.channelEnded`), when the session ends,
    /// and at a teardown.
    private(set) var programRecords: [MactermProtocol.ProgramRecord] = []

    /// The OSC 9;4 report of work that goes on in the pane's session
    /// (`PaneSession.paneProgress`). It clears when the report ends, when
    /// the channel ends, when the session ends, and at a teardown.
    private(set) var progressReport: MactermProtocol.Progress?

    /// The status that represents the pane (`PaneProgramStatus`): an OSC
    /// 7501 record, or the OSC 9;4 report. The report counts only while the
    /// session says a run goes on: a program that stops with no `remove`
    /// leaves its report behind.
    var programStatus: PaneProgramStatus? {
        PaneProgramStatus(records: programRecords, progress: isSessionRunning ? progressReport : nil)
    }

    /// A list with an `unseen` record posts `.paneAttentionDidChange`, as a
    /// change of the flags does. A pane that the user looks at is then seen
    /// at once.
    func receiveProgramStatus(_ records: [MactermProtocol.ProgramRecord]) {
        guard records != programRecords else { return }
        let states = records.map(\.state.rawValue).joined(separator: ",")
        logger.info("pane \(self.id, privacy: .public) program records: [\(states, privacy: .public)]")
        programRecords = records
        if records.contains(where: \.unseen) {
            NotificationCenter.default.post(name: .paneAttentionDidChange, object: id)
        }
    }

    /// The status badge of the pane's tab (`ProgramBadge`).
    var programBadge: ProgramBadge? {
        ProgramBadge.badge(program: programStatus, commandRuns: commandRuns, attention: attention)
    }

    /// The badge of the pane's pill (`ProgramBadge.pillBadge`).
    var pillBadge: ProgramBadge? {
        ProgramBadge.pillBadge(program: programStatus, commandRuns: commandRuns, attention: attention)
    }

    /// The pane's run state, from its session only (design/004 §2): the
    /// session's status says `running`; else a run ended that no client
    /// showed (`attention.unseen`) is `.done`; else `.idle`. A pane with no
    /// channel (a plain surface, a remote shell with no server) has no
    /// status, so it stays idle.
    var executionState: TerminalExecutionState {
        if isSessionRunning { return .running }
        return attention.unseen ? .done : .idle
    }

    /// The session's run ended failed, and no client showed the pane since
    /// (`attention.failed` with `.done`). `pane list` says `failed` for it.
    /// It reads the session only, as `executionState` does: an OSC 7501
    /// record can give the tab another badge.
    var unseenRunFailed: Bool {
        executionState == .done && attention.failed
    }

    /// The session's last `status` message. The session ends a run at OSC
    /// 133;D, at a new prompt, at the end of a progress report, and for a
    /// program with no marks (`events.zig`). The pane's link gives it the
    /// status of one channel (`PaneLink.readsMessages(from:)`). When that
    /// channel ends, `PaneSession.channelEnded` sends `idle`: at an attach,
    /// the session sends its status only when it is not idle.
    private var sessionStatus = MactermProtocol.Status(state: .idle) {
        didSet {
            guard isSessionRunning != (oldValue.state == .running) else { return }
            // A program's OSC title expires when its command ends (see
            // `receiveReportedTitle`). An agent that finishes a turn ends its
            // run and keeps the foreground, so the title stays while the
            // latest report says a program holds the pty: the shell's own
            // report comes before the prompt that ended the run. A pane with
            // no report keeps no title.
            if !isSessionRunning, programTitle != nil, !programHoldsForeground {
                programTitle = nil
            }
            NotificationCenter.default.post(name: .terminalPollEvent, object: nil)
        }
    }

    /// The session says that a run goes on.
    private var isSessionRunning: Bool {
        sessionStatus.state == .running
    }

    /// The session's run draws the spinner (`ProgramBadge.commandRuns`).
    private var commandRuns: Bool {
        ProgramBadge.commandRuns(sessionStatus)
    }

    /// The session's `status` message, once for the pane.
    func receiveSessionStatus(_ status: MactermProtocol.Status) {
        sessionStatus = status
    }

    /// When the running command started: the session's `output` mark (OSC
    /// 133;C), for the `CommandEnd` of its `end` mark. nil while no command
    /// runs, and for a command that started before the channel attached.
    @ObservationIgnored
    var commandStartedAt: Date?

    /// The shell's folder that the session reports (OSC 7), for Project
    /// Insights. nil before the first report, and for a surface with no
    /// session, which keeps its own (`GhosttyTerminalNSView.currentPwd`).
    @ObservationIgnored
    private(set) var sessionDirectory: String?

    /// The session's shell and pty, from the channel's `state` message
    /// (`receiveSessionState`). Code that needs a local pid reads it:
    /// `ProcessInspector.passwordAsker` and the `run:` capture of a layout.
    /// nil for a remote pane, and while no channel is up.
    @ObservationIgnored
    private(set) var sessionShell: SessionShell?

    /// The pane's link to its session: made at the first surface that runs
    /// from a channel, and kept for the pane's life. It makes the session,
    /// runs a remote pane's driver, and gives the pane the session's
    /// messages and its end once (`receiveLinkEvent`), however many windows
    /// show the pane. nil for a pane with no session.
    @ObservationIgnored
    private var link: PaneLink?

    var sessionLink: PaneLink? {
        if let link { return link }
        guard let made = PaneLink.make(for: self) else { return nil }
        made.onEvent = { [weak self] event in self?.receiveLinkEvent(event) }
        link = made
        return made
    }

    /// The pane runs a plain ssh shell (a host with no server).
    var runsPlainShell: Bool {
        link?.runsPlainShell ?? false
    }

    /// The pane shows a v1 session that runs on after the update
    /// (`KeptV1Sessions`).
    var runsV1Session: Bool {
        link?.runsV1Session ?? false
    }

    /// `needsConfirmClose` for a pane that runs a plain shell, after its
    /// host answered (0494, `ForegroundPolicy.plainShellNeedsConfirmClose`).
    /// nil when the pane runs none.
    func plainShellNeedsConfirmClose(timeout: Duration) async -> Bool? {
        guard let idle = await link?.plainShellIsIdle(timeout: timeout) else { return nil }
        return ForegroundPolicy.plainShellNeedsConfirmClose(shellIdle: idle, executionState: executionState)
    }

    /// A message of the pane's session, once for the pane.
    func receiveLinkEvent(_ event: PaneLinkEvent) {
        switch event {
        case let .state(state): receiveSessionState(state)
        case let .foreground(foreground): applyForeground(foreground)
        case let .title(title): receiveReportedTitle(title)
        case let .ttyMode(mode): lineMode = mode
        case let .mark(mark): receiveCommandMark(mark)
        case let .cwd(path): sessionDirectory = path
        case let .status(status): receiveSessionStatus(status)
        case let .attention(flags): receiveAttention(flags)
        case let .programStatus(records): receiveProgramStatus(records)
        case let .progress(report): receiveProgressReport(report)
        case let .notification(title, body): postDesktopNotification(title: title, body: body)
        case .bell: ringBell()
        case .ended:
            programRecords = []
            progressReport = nil
            sessionDidEnd()
        case let .plainShellRunsIn(host): plainShellSurfaceID = host?.surfaceID
        }
    }

    /// The surface that runs the pane's plain ssh shell (a host with no
    /// server), or nil. A pty is one terminal and no session holds it, so
    /// no other window can take it: the pane's other surfaces show a notice
    /// in place of the terminal. When that surface goes, the pane gets a
    /// fresh shell. Live state only; the link sets it (`receiveLinkEvent`).
    var plainShellSurfaceID: UUID?

    /// Whether the surface `surfaceID` shows the notice that the pane's
    /// plain ssh shell runs in another window.
    func plainShellRunsElsewhere(than surfaceID: UUID) -> Bool {
        guard let owner = plainShellSurfaceID else { return false }
        return owner != surfaceID
    }

    /// The pid of a remote session's shell on its host, from the channel's
    /// `state` message: the host's server reads that process's folder for
    /// Change Project Directory (`RemoteHosts.processFolder`). nil for a
    /// local pane, which keeps `sessionShell`, and for a plain ssh shell.
    @ObservationIgnored
    private(set) var hostShellPID: Int32?

    /// The channel's `state` message. A remote session's pid is on the
    /// host: it is kept apart (`hostShellPID`), never as a local process.
    func receiveSessionState(_ state: MactermProtocol.State) {
        guard state.shellPid > 0, state.shellPid <= Int64(Int32.max) else { return }
        if isRemote {
            hostShellPID = Int32(state.shellPid)
            return
        }
        let tty = String(decoding: state.pty.bytes, as: UTF8.self)
        sessionShell = SessionShell(pid: pid_t(state.shellPid), ttyPath: tty.isEmpty ? nil : tty)
    }

    /// Whether the shell sits at its prompt: the session's last OSC 133 mark
    /// was the end of a command (133;D), with no new command (133;C) since.
    /// A foreground seen then is a prompt hook, not a command. The naming
    /// path, the title gate, project memory and the widget recipe capture
    /// read it. A shell with no marks never sets it, and a v1 session does not:
    /// libghostty reports only the end of a command, so nothing would clear
    /// the flag (`V1ForegroundFilter` drops the prompt hooks there).
    @ObservationIgnored
    private(set) var isShellAtPrompt = false

    /// How far the script of Macterm's own that started the pane is
    /// (`PaneStartCommand.Mode.script`: the editor of a text file).
    enum OwnScript {
        /// The shell did not start the program yet. The shell sets the title
        /// to each line that it runs, here to the script, so the pane takes
        /// no title.
        case starting
        /// The program of the script runs, in the shell's own process group
        /// (`exec`). The title is the program's. With no title, the name in
        /// the signal names the pane (`startedEditor`), then the report of
        /// the program does (`processTitle`).
        case program
    }

    /// nil for a pane that no script started, and after the script's end.
    ///
    /// The script sends `TextFileEditor.startSignal` right before the
    /// program: an empty title, then the end of a progress report
    /// (`remove`), then a title with the program's name. The session can hold a
    /// title for a moment (16 ms), but it sends only the newest one, and it
    /// sends the progress report after it parsed the empty title. So a title
    /// that comes after the report is never the shell's title of the script.
    /// With no signal (the editor is not found, the host has no awk), the
    /// pane takes no title.
    ///
    /// Before the signal, the end mark of a run that started after the pane
    /// (`ownScriptStarted`) ends it: fish sends an end mark before its first
    /// prompt, before Macterm types the script. After the signal, the shell
    /// is gone (`exec`), and each mark is the one of a shell that the program
    /// runs (`:sh` in vim).
    @ObservationIgnored
    private(set) var ownScript: OwnScript?

    /// The editor's name from the script's signal
    /// (`TextFileEditor.namePrefix`), until the first report after it: the
    /// report has the name of the program that runs (`vim` for `vi`).
    private var startedEditor: String?

    /// The name in the signal came, or a report already named the program
    /// that took the place of the shell: a later name in a signal is old.
    @ObservationIgnored
    private var startedEditorIsKnown = false

    /// Whether the shell started a run (133;C) while `ownScript` is set.
    @ObservationIgnored
    private var ownScriptStarted = false

    /// The program's OSC 9;4 report. `remove` is its end, and for
    /// `ownScript` the script's signal that the program starts. nil is
    /// another end (`PaneSessionHost.paneProgress`), and no signal.
    private func receiveProgressReport(_ report: MactermProtocol.Progress?) {
        let isRemoved = report?.state == .remove
        progressReport = isRemoved ? nil : report
        if isRemoved, ownScript == .starting { ownScript = .program }
    }

    /// An OSC 133 mark that the session parsed.
    func receiveSessionMark(_ mark: MactermProtocol.Mark) {
        switch mark.kind {
        case .end:
            if ownScriptStarted, ownScript == .starting { ownScript = nil }
            // nushell sends an end mark when it exits. When the program that
            // ran it is in front again, no shell is at a prompt.
            isShellAtPrompt = !runsV1Session && !ownProgramIsInFront
            // The shell owns the prompt again, so the program's title goes
            // now. Agents don't emit OSC 133; the shell around them does.
            programTitle = nil
        case .output:
            if ownScript != nil { ownScriptStarted = true }
            isShellAtPrompt = false
        case .prompt,
             .input:
            // The shell has a prompt and did not run the script yet: the
            // progress report was a prompt hook's. After the script started,
            // or with another group in front, a prompt is the one of a shell
            // that the program runs.
            if ownScript == .program, !ownScriptStarted, foregroundSample?.isIdleShell != false { ownScript = .starting }
        case .unknown:
            break
        }
    }

    /// When the user last typed or pasted text into a view of the pane, from
    /// before the send.
    @ObservationIgnored
    var typedAt: ContinuousClock.Instant?

    /// A close waits for that text (`AppState.judgeClose`). The pane takes no
    /// more keys: a command typed after Command-W never runs in it.
    @ObservationIgnored
    var closeWaitsForText = false

    /// Whether the pane's session can still hold text that the user typed: it
    /// holds input until it is attached and the shell reads
    /// (`PaneSession.heldInput`).
    var canHoldTypedText: Bool {
        guard let typedAt, let link else { return false }
        return typedAt.duration(to: .now) < .seconds(5) && link.madeAt.duration(to: .now) < .seconds(20)
    }

    /// Returns when the shell had the time to read all text that the user
    /// typed. For a remote pane that still connects, this is a fixed short
    /// time: its close never waits for a login.
    func typedTextSent() async {
        guard let typedAt else { return }
        // A key gets to the session through libghostty's own thread.
        try? await Task.sleep(until: typedAt + Self.keyTime, clock: .continuous)
        var written: ContinuousClock.Instant?
        if let link, link.hasSession {
            written = await Self.write(of: typedAt) { await link.heldInputSent() }
        }
        try? await Task.sleep(until: Self.textIsRead(typedAt: typedAt, writtenAt: written), clock: .continuous)
    }

    /// The write that has the key of `typedAt`. In a busy app the key can get to
    /// the session late, and the last write is then the one of an earlier key.
    /// A key that sends nothing has no write, so the wait has a limit.
    static func write(
        of typedAt: ContinuousClock.Instant, lastWrite: () async -> ContinuousClock.Instant?
    ) async -> ContinuousClock.Instant? {
        while true {
            let written = await lastWrite()
            if let written, written >= typedAt { return written }
            guard ContinuousClock.now < typedAt + writeLimit, !Task.isCancelled else { return written }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// When the shell has the text. The times count from the last key and from
    /// its write to the session, not from the close, so a close some tenths of
    /// a second after the last key does not wait.
    static func textIsRead(
        typedAt: ContinuousClock.Instant, writtenAt: ContinuousClock.Instant?
    ) -> ContinuousClock.Instant {
        max(typedAt + keyTime, writtenAt ?? typedAt) + readTime
    }

    private static let keyTime: Duration = .milliseconds(50)
    private static let readTime: Duration = .milliseconds(100)
    private static let writeLimit: Duration = .milliseconds(500)

    func recordUserInteraction() {
        // Typing into or clicking the pane is the user looking at it — the
        // same event ghostty clears its bell on (`keyDown`).
        markSeen()
        // Keystrokes are the strongest "about to launch something" signal —
        // and the only one available while the non-activating quick terminal
        // has keyboard focus without app focus.
        NotificationCenter.default.post(name: .terminalPollEvent, object: nil)
    }

    /// Whether a report must not name the pane: a program in front while the
    /// shell sits at its prompt (OSC 133;D since the last real submission).
    /// A hook-heavy shell starts a real process each time it draws a prompt
    /// (`starship prompt`, `mise hook-env`). nushell gives each one a process
    /// group of its own, so the session reports it in front for a moment.
    /// While the shell sits at a prompt nothing the user launched runs, so a
    /// program in front there is such a hook. A shell is always let through,
    /// so the return to the prompt names the pane at once. A shell with no
    /// OSC 133 marks never arms this.
    ///
    /// The program of a script of Macterm's own is no hook: the shell at the
    /// prompt was one that the program ran, and the program is back.
    private func isPromptHook(isShell: Bool, isIdleShell: Bool) -> Bool {
        isShellAtPrompt && !isShell && !(ownScript == .program && isIdleShell)
    }

    /// An OSC 0/2 title from the session's `title` message. The session sends
    /// the foreground before the output that follows it, so the title is
    /// judged against the report that holds the pane now.
    /// - A title while the session says a run goes on shows at
    ///   once: the program names itself.
    /// - A title at a prompt that OSC 133;D announced is the shell's: dropped.
    /// - Any other title shows when a program holds the pty (an agent idle
    ///   between turns: Claude Code's `✳ task`), and is dropped when the
    ///   shell does or when no report came. The current title that a new
    ///   channel gets at `hello` comes before its first report, so it is
    ///   dropped.
    ///
    /// It expires at the end of a run (`isSessionRunning`), at OSC
    /// 133;D (`receiveSessionMark`), and at a report of the shell or of
    /// another program (`applyForeground`).
    func receiveReportedTitle(_ title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // The end of the script's signal, and so a signal too. The session
        // sends it again at an attach, when the editor sets no title, and
        // can send it after the report of the editor.
        if trimmed.hasPrefix(TextFileEditor.namePrefix) {
            guard ownScript != nil else { return }
            ownScript = .program
            if !startedEditorIsKnown {
                startedEditorIsKnown = true
                startedEditor = String(trimmed.dropFirst(TextFileEditor.namePrefix.count))
            }
            return
        }
        // The shell's title for Macterm's own line: see `ownScript`.
        guard ownScript != .starting else { return }
        // A bare version number is not a title: Claude Code sets its version
        // (`2.1.202`) as the title at its prompt.
        guard !ProcessInspector.looksLikeVersionString(trimmed) else { return }
        if executionState != .running {
            guard !isShellAtPrompt, programHoldsForeground else { return }
        }
        if trimmed != programTitle { programTitle = trimmed }
    }

    /// Whether the latest report is a program rather than a shell: the
    /// session's own verdict and the shell name both, so a nested shell's
    /// prompt titles don't count. The program of a script of Macterm's own
    /// runs in the shell's group, so there that group is the program
    /// (`ownScript`), also while the report still says `sh`.
    private var programHoldsForeground: Bool {
        guard let sample = foregroundSample, sample.name != nil else { return false }
        if ownProgramIsInFront { return true }
        return !sample.isIdleShell && !foregroundReportIsShell
    }

    /// Whether the program of a script of Macterm's own is in front, and not
    /// a program that it runs in another group.
    private var ownProgramIsInFront: Bool {
        ownScript == .program && foregroundSample?.isIdleShell == true
    }

    /// The full command line of the remote foreground process, from the host's
    /// report (`ps -o args=` there) — what Save Layout records as the pane's `run:` and the
    /// reconciler matches against, standing in for the local KERN_PROCARGS2
    /// argv (`ProcessInspector.runningCommand`). nil while the remote pane is
    /// idle at its shell prompt or before any report has landed — the same
    /// "idle saves no run" contract local panes get. Not observed: only the
    /// on-demand layout paths read it, and each report applies it again.
    @ObservationIgnored
    private(set) var remoteForegroundCommand: String?

    /// The foreground that the pane's session reports: the tab's name, the
    /// agent logo and the title gate, for local and remote panes. The session reads the pty's foreground process group
    /// before it forwards each chunk of output, and every 500 ms
    /// (`foreground.zig`). macOS reports `comm` as a full executable path:
    /// the name is its basename. A version-shaped `comm` (Claude Code's
    /// native install sets its own to `2.1.207`) is named by its invoked name
    /// instead. nil keeps the last-known name and command.
    ///
    /// Both verdicts are the session's own, with the local shell database
    /// only as a fallback when the report has none. The idle verdict
    /// (`foreground.isIdle`) is foreground pgid == the process that the
    /// session started, and the shell verdict (`foreground.isShell`) is the
    /// host's `/etc/shells`. Under login(1), the session takes the shell's
    /// group as its own (issue 0448). Therefore, a nested shell is a running
    /// child in a local and a remote pane, as libghostty reads it. A prompt
    /// hook never names the pane (`isPromptHook`).
    ///
    /// `remoteForegroundCommand` follows the local `runningCommand` contract:
    /// a shell foreground records no command, anything else records the
    /// report's full command line, or the name when the report carried no
    /// args. It is the shell verdict, not the idle one: `runningCommand`
    /// returns nil for any shell argv[0], nested or not.
    func applyForeground(_ foreground: SessionForeground?) {
        guard let foreground, !foreground.comm.isEmpty, !Self.isSessionLogin(foreground) else { return }
        let name = Self.remoteProcessName(comm: foreground.comm, command: foreground.command)
        guard !name.isEmpty else { return }
        let isShell = foreground.isShell ?? ProcessInspector.isShellProcessName(name)
        let isIdleShell = foreground.isIdle ?? isShell
        // A prompt hook must not name the tab: see `isPromptHook`.
        guard !isPromptHook(isShell: isShell, isIdleShell: isIdleShell) else { return }
        // The `sh` of Macterm's own script must not either: it is there only
        // until it runs the editor. The pane keeps its name until then.
        if ownScript != nil, isIdleShell, TextFileEditor.isScript(commandLine: foreground.command ?? "") { return }
        if ownScript == .program, isIdleShell { isShellAtPrompt = false }
        if startedEditor != nil { startedEditor = nil }
        // Another name in the shell's own group, not the return of the shell
        // from a prompt hook.
        if ownScript != nil, isIdleShell, let last = foregroundSample, last.isIdleShell, last.name != name {
            startedEditorIsKnown = true
        }
        foregroundReportIsShell = isShell
        let nameChanged = name != foregroundProcessName
        // The program of Macterm's own script can set its title before the
        // report that names it: the shell's group had `sh` in front, and it
        // still is the same group.
        let isSameOwnScript = ownProgramIsInFront && isIdleShell
        if nameChanged || isIdleShell != foregroundSample?.isIdleShell {
            foregroundSample = ForegroundSample(name: name, isIdleShell: isIdleShell, sampledAt: Date())
        }
        remoteForegroundCommand = isShell ? nil : (foreground.command ?? name)
        // Another program took the pty: the title was the last one's.
        if nameChanged, !isSameOwnScript, programTitle != nil { programTitle = nil }
        // The shell is back in front: whatever program titled the pane has
        // gone, and the run-state edge may never have fired (it ended idle).
        if !programHoldsForeground, executionState != .running, programTitle != nil {
            programTitle = nil
        }
        // The agent logo: `comm` first, then the invoked name from the
        // report's command line. Matched again only when the report changes.
        guard foreground != lastAppliedForeground else { return }
        lastAppliedForeground = foreground
        let icon = isIdleShell ? nil : AgentIcon.match(comm: name) {
            foreground.command.flatMap { command in
                ProcessInspector.remoteInvokedNames(commandLine: command).first {
                    AgentIcon.match(processName: $0) != nil
                }
            }
        }
        if icon != agentIcon { agentIcon = icon }
    }

    /// How the session's pty reads input, from its `tty_mode`. nil until the
    /// first report, and for a pane with no session.
    @ObservationIgnored
    var lineMode: TerminalLineMode?

    /// The latest report's shell verdict on the foreground (see
    /// `applyForeground`).
    @ObservationIgnored
    private(set) var foregroundReportIsShell = false

    /// The latest report, for the password asker.
    var foregroundReport: SessionForeground? { lastAppliedForeground }

    /// The report the agent logo was last matched against.
    @ObservationIgnored
    private var lastAppliedForeground: SessionForeground?

    /// Whether the report is the session's own login(1), in front before the
    /// shell that it starts takes its own process group. libghostty starts a
    /// local shell through `/usr/bin/login` on macOS, and the session counts
    /// login as the shell's group (`isIdle`). It is not a program of the
    /// pane, so it does not name the pane: the pane keeps its name until the
    /// shell's report. A `login` that a user starts in a group of its own is
    /// not idle and names the pane. An `exec login` keeps the shell's group,
    /// and keeps the shell's name.
    static func isSessionLogin(_ foreground: SessionForeground) -> Bool {
        foreground.isIdle == true && foreground.comm == "/usr/bin/login"
    }

    /// The tab name for a reported foreground: the basename of `comm`
    /// (`normalizeRemoteComm`), or, when that is a bare version, the name the
    /// command line was invoked as. That is its first word: `args` loses
    /// argv's quoting, so an invoked path with a space in it names the tab
    /// after the part before the space. Pure + static for testing.
    static func remoteProcessName(comm: String, command: String?) -> String {
        let base = normalizeRemoteComm(comm)
        guard ProcessInspector.looksLikeVersionString(base),
              let argv0 = command?.split(separator: " ").first
        else { return base }
        let invoked = normalizeRemoteComm(String(argv0))
        return invoked.isEmpty ? base : invoked
    }

    /// Name-only convenience over `applyForeground` (no args, no host
    /// idle verdict — falls back to the local shell database).
    func applyForegroundName(_ comm: String?) {
        guard let comm else { return }
        applyForeground(SessionForeground(comm: comm, isIdle: nil, command: nil))
    }

    /// Basename of a remote `ps -o comm=` value, minus the leading `-` a
    /// login shell carries in its argv[0] (`-/opt/homebrew/bin/nu` → `nu`,
    /// `-zsh` → `zsh`). Local kernel `comm` never has this dash, so the
    /// stripping is remote-only. Pure + static for testing.
    static func normalizeRemoteComm(_ comm: String) -> String {
        let stripped = comm.hasPrefix("-") ? String(comm.dropFirst()) : comm
        return (stripped as NSString).lastPathComponent
    }

    /// Whether this remote pane's connection stopped (#281, 0057): its driver
    /// waits for its host's next try while the session lives on the host.
    /// Read at trigger time by the reconnect sweep. Local
    /// panes are never "disconnected": they have no network to lose.
    var isDisconnected: Bool {
        isRemote && isRemoteLinkLost
    }

    /// The ssh destination of a remote pane (`[user@]host`), the key of its
    /// host's one connection. nil for a local pane.
    nonisolated var remoteDestination: String? {
        guard case let .remote(user, host, _) = remoteSpec else { return nil }
        return HostCommands.destination(user: user, host: host)
    }

    /// The remote-side busy verdict alone (see
    /// `ForegroundPolicy.remoteNeedsConfirmClose`), nil when no report has
    /// ever arrived. Kept as a pane property so tests exercise the
    /// decision without a live NSView.
    var remoteNeedsConfirmClose: Bool? {
        ForegroundPolicy.remoteNeedsConfirmClose(
            sample: foregroundSample,
            executionState: executionState
        )
    }

    /// The model's half of a surface teardown, before
    /// `SurfaceRegistry.destroySurfaces` destroys the views. Safe to call
    /// more than once.
    func surfacesWillTearDown(hadView: Bool) {
        // A pane with no surface shows nothing. The panes of an unloaded
        // pinned tab stay in the tree, and must keep no status badge and no Dock badge.
        // Only the copy here clears. Before the guard, so that a pane with
        // no view also clears.
        attention = MactermProtocol.Attention()
        programRecords = []
        progressReport = nil
        guard hadView else { return }
        lineMode = nil
        // The reports described the channels that go now. The next channel's
        // session reports again; until then nothing is known, so the close
        // falls back to the surface's reading.
        foregroundSample = nil
        programTitle = nil
        startedEditor = nil
        remoteForegroundCommand = nil
        foregroundReportIsShell = false
        lastAppliedForeground = nil
        sessionShell = nil
        hostShellPID = nil
        sessionStatus = MactermProtocol.Status(state: .idle)
        isShellAtPrompt = false
        // A notification whose pane no longer exists routes nowhere on tap, so
        // drop any still sitting in Notification Center. Ghostty does the same
        // when a surface is removed.
        NotificationHandler.shared.clearDelivered(paneID: id)
    }

    var processTitle: String {
        // The live foreground process name (`hx`, `btop`) when a program is
        // running, else the shell name when idle. Always the session's report,
        // or the name of the editor that Macterm starts until that report
        // (never a program's OSC title): the quit confirmation lists real process
        // names, and `displayTitle` falls back here. Before a remote pane's
        // first report (or when the host has no server) the host name is the
        // fallback: the local login shell never runs in a remote pane.
        if let startedEditor, !startedEditor.isEmpty { return startedEditor }
        if let proc = foregroundProcessName, !proc.isEmpty { return proc }
        if let remoteHost { return remoteHost }
        return Self.defaultShellName
    }

    /// What the tab/sidebar shows for this pane: a program-reported OSC title
    /// when one is live (see `programTitle`), else the process name. For a
    /// Markdown file, its file name.
    var displayTitle: String {
        // Short, so that the pinned row shows it whole at the default
        // sidebar width. The menu item and the file's title keep "in Macterm v2".
        if showsWhatsNew { return String(localized: "What's New", comment: "The name of the What's New tab in the sidebar.") }
        if let markdownFile { return (markdownFile as NSString).lastPathComponent }
        if let title = programTitle, !title.isEmpty { return title }
        return processTitle
    }

    /// Display fallback for a pane with no foreground process yet (its surface
    /// hasn't been created) — the name of the login shell it will run. Resolves
    /// from the password database (`getpwuid`), the same shell libghostty
    /// launches when no explicit `command` is set. We avoid `$SHELL`: that's the
    /// shell of whatever launched the app (often `/bin/zsh`), not the user's
    /// login shell, so a `nu` user would otherwise see "zsh". Once the surface
    /// is live, `foregroundProcessName` (the actual `comm`) takes over.
    private static let defaultShellName: String = {
        let loginShell = getpwuid(getuid())?.pointee.pw_shell.map { String(cString: $0) }
        let shell = (loginShell?.isEmpty == false ? loginShell : nil)
            ?? ProcessInfo.processInfo.environment["SHELL"]
            ?? "/bin/zsh"
        return (shell as NSString).lastPathComponent
    }()

    var sidebarSegmentTitle: String {
        displayTitle
    }

    init(
        projectPath: String,
        projectID: UUID,
        id: UUID = UUID(),
        sessionSlug: String? = nil,
        sessionName persistedSessionName: String? = nil,
        markdown: String? = nil,
        start: PaneStartCommand? = nil,
        shell: String? = nil,
        env: [String: String]? = nil
    ) {
        // A project with no folder (`Project.hasFolder`) starts its shells
        // in the folder of the scratch tabs.
        let projectPath = projectPath.isEmpty ? ScratchTabs.fallbackRoot : projectPath
        self.projectPath = projectPath
        self.projectID = projectID
        self.id = id
        if case let .remote(_, host, _)? = ProjectPath.parse(projectPath) {
            isRemote = true
            remoteHost = host
            remoteSpec = ProjectPath.remote(from: projectPath)
        } else {
            isRemote = false
            remoteHost = nil
            remoteSpec = nil
        }
        if let markdown {
            // No session name is made: a pane has a session or a file.
            content = .markdown(file: markdown)
            self.sessionSlug = sessionSlug ?? (projectPath as NSString).lastPathComponent
        } else if let persistedSessionName {
            // Restore path: the snapshot's name is authoritative and used
            // VERBATIM — the slug inside it reflects the project at creation,
            // and re-deriving after a project rename would target a session
            // that doesn't exist. The slug is recovered only so a split off
            // this pane groups with it.
            content = .terminal(session: persistedSessionName)
            self.sessionSlug = ZmxSessionName.slug(fromName: persistedSessionName)
                ?? (projectPath as NSString).lastPathComponent
        } else {
            let slug = sessionSlug ?? (projectPath as NSString).lastPathComponent
            self.sessionSlug = slug
            content = .terminal(session: ZmxSessionName.make(projectName: slug, paneSessionID: id))
        }
        self.start = start
        self.shell = shell
        self.env = env
        ownScript = start?.mode == .script ? .starting : nil
    }

    /// Shows another file in a pane that shows one (`pane.set`). No effect on
    /// a terminal pane: the server refuses that.
    func showMarkdown(_ file: String) {
        guard case let .markdown(old) = content, old != file else { return }
        content = .markdown(file: file)
    }

    /// Re-point this pane at a new project after its tab is moved between
    /// projects (`AppState.moveTab`). Updates ONLY the routing identity — the
    /// `projectID` that notification navigation and the quit sweep key on — so a
    /// notification click after a move finds the tab in its new project.
    ///
    /// Session identity (`sessionName`, `sessionSlug`, `projectPath`,
    /// `remoteSpec`) is deliberately NOT touched: the shell
    /// keeps running on its original host under its original name, so a
    /// remote pane moved into a local project still tears down over ssh.
    func rebind(projectID: UUID) {
        self.projectID = projectID
    }

    /// Permanently kill this pane's session. Call ONLY when the pane is
    /// gone for good (closed, tab/project removed, dropped by a layout apply)
    /// — NOT on transient teardown (window hide, tab-switch churn), where the
    /// session must survive. Fire-and-forget: close paths aren't blocked on
    /// it; `serverRequestTimeout` (local) and the host link's request
    /// timeout (remote) bound a stuck peer. The client is
    /// a parameter so AppState's injectable instance flows through in tests.
    /// A pane with no session has nothing to end.
    func killPersistentSession(using sessionClient: SessionClient) {
        guard let name = sessionName else { return }
        if let remote = remoteSpec {
            Task {
                await sessionClient.killRemoteSession(remote, name)
                // Post AFTER the kill so observers that re-list sessions see
                // the post-kill state instead of racing the still-alive one.
                NotificationCenter.default.post(name: .zmxSessionsChanged, object: nil)
            }
            return
        }
        Task {
            await sessionClient.killSession(name)
            NotificationCenter.default.post(name: .zmxSessionsChanged, object: nil)
        }
    }
}
