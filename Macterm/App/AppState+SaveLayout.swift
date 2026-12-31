import Foundation
import os

/// What a pane runs now, for Save and Apply Layout.
struct LayoutPaneReading: Equatable {
    /// The command in front, nil at a shell prompt.
    var command: String?
    /// A shell in front that is not the login shell.
    var shell: String?
    /// The folder of a local pane, nil for the folder where it was made.
    var folder: String?
    /// The name of the process in front, which Apply Layout matches with a
    /// declared `shell:`. A save does not use it.
    var process: String?
    /// The server lists no session for the pane. A save does not know what
    /// it lost, and an apply has nothing to end.
    var hasSession = true
    /// The name of a process whose arguments do not read, such as `sudo`. The
    /// pane then counts as not read.
    var hidden: String?
    /// A command that Macterm cannot write so that it runs the same again
    /// (`RunLine`), as a message names it (`label`). A save leaves its `run:`
    /// out, and `command` is only what an apply matches.
    var unwritten: String?
    /// The line that the shell ran, where it is not `command`. Pinned tabs and
    /// widgets keep a `run:` that is this line.
    var typedLine: String?
    /// The joined arguments, where they are not `command`: what an earlier
    /// version wrote as `run:`. An apply also matches them.
    var argumentsLine: String?

    /// The other lines that an apply matches to this pane.
    var otherLines: Set<String> {
        Set([typedLine, argumentsLine].compactMap(\.self))
    }

    /// A local pane from the shell of its session: what a pane reads that no
    /// window drew since the launch, so it has no view and no link. nil when
    /// the foreground does not read.
    static func local(shell: pid_t, state: MactermProtocol.TerminalState? = nil) -> LayoutPaneReading? {
        guard let pid = ProcessInspector.foregroundGroup(ofLeader: shell) else { return nil }
        return local(front: pid, state: state)
    }

    /// A local pane from the leader of its foreground group. `state` is the
    /// session's answer to `session.inspect`, which has the shell's command
    /// line and the job. With no job (a session of an older build) the leader
    /// alone is read. Arguments that do not read, as those of a command of
    /// root (`sudo`), are a command and not a prompt: the reading then has
    /// only its name. nil with no name.
    static func local(front pid: pid_t, state: MactermProtocol.TerminalState? = nil) -> LayoutPaneReading? {
        guard let args = ProcessInspector.argv(pid: pid), !args.isEmpty else {
            let line = state?.foregroundPid == Int64(pid) ? typed(state) : nil
            return ProcessInspector.runningProcessName(pid: pid).map { LayoutPaneReading(hidden: $0, typedLine: line) }
        }
        var reading = LayoutPaneReading(
            shell: ProcessInspector.runningShell(pid: pid),
            folder: ProcessInspector.workingDirectory(pid: pid),
            process: ProcessInspector.runningProcessName(pid: pid)
        )
        // The session knows its own shell, whatever its name is.
        // The job of another group is of another moment.
        let current = state?.foregroundPid == Int64(pid) ? state : nil
        let isShell = ProcessInspector.isIdleShellInvocation(args)
        // A shell that did not exec is a copy of the shell, such as the one
        // of `(while …; done)`: the argv of the two is the same. A shell that
        // did, with no terminal, is at no prompt also (`bash < setup.sh`). A
        // job with a process of root has no list, so its leader is read here.
        let isSubshell = isSubshell(current) || isShell && (
            ProcessInspector.isForkedCopy(pid: pid)
                || state?.busy == true && current?.job == nil && !ProcessInspector.isOnTerminal(pid: pid)
        )
        guard state?.busy != false, isSubshell || !isShell else { return reading }
        // A subshell is a part of a command, and no `shell:`.
        if isSubshell { reading.shell = nil }
        let job = current?.job.flatMap(processes)
            ?? [RunLine.Process(argv: args, onTerminal: ProcessInspector.isOnTerminal(pid: pid))]
        let shell = shell(current, folder: reading.folder)
        // The arguments of a subshell are those of the shell, not its line.
        let line = isSubshell ? nil : RunLine.line(typed: typed(current), job: job, shell: shell)
        // An apply compares this with the file, also when a save leaves it out.
        reading.command = (isSubshell ? typed(current) : line ?? alone(job)) ?? args.joined(separator: " ")
        if line != typed(current) { reading.typedLine = typed(current) }
        // An earlier version wrote no shell as `run:`.
        let joined = isSubshell ? nil : ProcessInspector.displayCommand(args)
        reading.argumentsLine = joined == reading.command ? nil : joined
        if line == nil { reading.unwritten = label(
            typed: typed(current),
            argv: loopName(current, isSubshell: isSubshell) ?? args,
            shell: shell
        ) }
        return reading
    }

    /// Whether the leader of the job is a shell that runs a part of a command,
    /// such as the loop of `while …; done | tee log`. Its output or input is
    /// not the terminal, so it is at no prompt.
    static func isSubshell(_ state: MactermProtocol.TerminalState?) -> Bool {
        guard state?.busy == true, let leader = state?.job?.first, !leader.onTerminal else { return false }
        return ProcessInspector.isIdleShellInvocation(leader.argv.map { String(decoding: $0.bytes, as: UTF8.self) })
    }

    /// Whether `line` is one word that names a shell.
    private static func namesShell(_ line: String) -> Bool {
        line.split(whereSeparator: \.isWhitespace).count == 1 && ProcessInspector.isShellProcessName(line)
    }

    /// The first word of the typed line of a subshell, so that a message names
    /// the loop and not the shell.
    private static func loopName(_ state: MactermProtocol.TerminalState?, isSubshell: Bool) -> [String]? {
        isSubshell ? typed(state)?.split(separator: " ").first.map { [String($0)] } : nil
    }

    private static func shell(_ state: MactermProtocol.TerminalState?, folder: String?) -> RunLine.Shell {
        RunLine.Shell(home: state?.home.map { String(decoding: $0.bytes, as: UTF8.self) }, folder: folder)
    }

    /// How a message names a command with no line: the line that the user
    /// typed when it names the program in front, else the program with its
    /// arguments. The line of a shell in a shell names the inner shell only.
    /// An argument that can be the value of a variable shows as `…`.
    static func label(typed: String?, argv: [String], shell: RunLine.Shell = RunLine.Shell()) -> String {
        // A program that sets its own title has the whole line in one word.
        let isTitle = argv.dropFirst().allSatisfy(\.isEmpty) && !FileManager.default.fileExists(atPath: argv.first ?? "")
        let parts = isTitle ? argv.first?.split(separator: " ").map(String.init) ?? [] : argv
        let program = name(of: parts)
        let shown = RunLine.shown(parts, typed: typed, shell: shell)
        var words: [String] = []
        for (index, word) in parts.enumerated() {
            let text = index == 0 ? program : shown[index] ? word : "…"
            if text != "…" || words.last != "…" { words.append(text) }
        }
        let text = typed.flatMap { $0.contains(program) ? $0 : nil } ?? words.joined(separator: " ")
        // A forged line can have control characters, which a terminal obeys.
        let line = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .joined(separator: " ")
            .filter { !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) }
        return line.count > 40 ? line.prefix(39) + "…" : line
    }

    /// The quoted arguments of a job of one command on the terminal.
    private static func alone(_ job: [RunLine.Process]) -> String? {
        job.count == 1 && job[0].onTerminal ? RunLine.quoted(job[0].argv) : nil
    }

    private static func typed(_ state: MactermProtocol.TerminalState?) -> String? {
        state?.command.map { String(decoding: $0.bytes, as: UTF8.self) }
    }

    /// The job that a session gives, nil when the session cut the arguments of
    /// a process.
    private static func processes(_ job: [MactermProtocol.JobProcess]) -> [RunLine.Process]? {
        let processes = job.map { process in
            RunLine.Process(argv: process.argv.map { String(decoding: $0.bytes, as: UTF8.self) }, onTerminal: process.onTerminal)
        }
        let isCut = processes.contains { $0.argv.joined(separator: " ").utf8.count >= argumentsCut }
        return isCut ? nil : processes
    }

    private static func name(of argv: [String]) -> String {
        URL(fileURLWithPath: argv.first ?? "").lastPathComponent
    }

    /// `folder` with the spelling of `root`. The kernel gives the folder of a
    /// process with no symlinks, and a project can be at a path that has one.
    static func spelled(_ folder: String, under root: String) -> String {
        let base = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
        let path = URL(fileURLWithPath: folder).resolvingSymlinksInPath().path
        if path == base { return root }
        if path.hasPrefix(base + "/") { return root + path.dropFirst(base.count) }
        return folder
    }

    /// The most bytes of arguments that a session gives (`args_max` of the
    /// server's `foreground.zig`), less the bytes of one character.
    private static let argumentsCut = 1020

    /// A remote pane. `state` is the host's answer to `session.inspect`, and
    /// `reported` the command line that the pane's link last gave. With no
    /// answer (`state` nil) the pane does not read: a lost host can run
    /// something else than it last reported. A session of an older build gives
    /// no job, so nothing shows that its command has no pipe: the command is
    /// then not written. A host says whether a shell is a copy (`foregroundForked`):
    /// a copy is a command, and another shell with its job on the terminal is
    /// at its prompt. Where the host does not say, or a process of the job does
    /// not read, one word that names a shell is a shell at its prompt, unless
    /// the typed line does not name a shell. A host of an older build with no
    /// marks gives no typed line, and its subshell reads as idle. Arguments
    /// that the host cut are not a command. nil when nothing says what runs.
    static func remote(_ state: MactermProtocol.TerminalState?, reported: String?) -> LayoutPaneReading? {
        guard let state else { return nil }
        if state.exited || state.busy == false { return LayoutPaneReading() }
        let words = state.foregroundArgv?.map { String(decoding: $0.bytes, as: UTF8.self) } ?? []
        let isOneShell = state.busy == true && words.count == 1 && ProcessInspector.isShellProcessName(words[0])
        let isShell = state.busy == true && ProcessInspector.isIdleShellInvocation(words)
        let isCopy = isShell && state.foregroundForked == true
        // A shell that did `exec` and has the terminal is at its prompt.
        if isShell, state.foregroundForked == false, state.job != nil, !isSubshell(state) { return LayoutPaneReading() }
        // With no answer of the host, a busy shell is at its prompt only when
        // its typed line is the name of a shell: another one can be a copy
        // (`(while …; done)`, a piped loop with a process of root). A line that
        // starts a shell (`cd a && bash`) then also counts as a command, and
        // the save keeps the file. With a job that does not read, the shell
        // can have no terminal (`bash < setup.sh`), so the same rule holds.
        let isOtherLine = isOneShell && typed(state).map { !namesShell($0) } == true
        let isSubshell = isSubshell(state) || isCopy || isOtherLine
        if reported == nil, isOneShell, !isSubshell { return LayoutPaneReading() }
        let job = state.job.flatMap(processes) ?? []
        let joined = words.joined(separator: " ")
        let arguments = state.busy == true && !words.isEmpty && joined.utf8.count < argumentsCut ? joined : nil
        // An earlier version wrote the line that the link gave.
        let earlier = reported ?? arguments
        if !isSubshell, let line = RunLine.line(typed: typed(state), job: job, shell: shell(state, folder: nil)) {
            let typedLine = typed(state).flatMap { $0 == line ? nil : $0 }
            return LayoutPaneReading(command: line, typedLine: typedLine, argumentsLine: earlier == line ? nil : earlier)
        }
        guard let command = (isSubshell ? typed(state) : alone(job)) ?? reported ?? arguments else { return nil }
        let argv = loopName(state, isSubshell: isSubshell) ??
            (words.isEmpty ? command.split(separator: " ").map(String.init) : words)
        let label = label(typed: typed(state), argv: argv, shell: shell(state, folder: nil))
        let argumentsLine = isSubshell || earlier == command ? nil : earlier
        return LayoutPaneReading(command: command, unwritten: label, typedLine: typed(state), argumentsLine: argumentsLine)
    }
}

/// A command that a save did not write, and the tab of its pane.
struct LeftOutCommand: Equatable {
    var command: String
    var tab: String

    var resource: LocalizedStringResource {
        "\(command) in the tab “\(tab)”"
    }
}

/// Why Apply Layout asks also when the layout can match: what it could not
/// read in a pane that it closes.
enum UnreadPanes: Equatable {
    case command(String)
    case host(String)
    case panes

    /// nil for no pane.
    @MainActor
    init?(of panes: [Pane], readings: [UUID: LayoutPaneReading]) {
        guard !panes.isEmpty else { return nil }
        if let command = panes.compactMap({ readings[$0.id]?.hidden }).first {
            self = .command(command)
        } else if case let .remote(_, host, _)? = panes.compactMap(\.remoteSpec).first {
            self = .host(host)
        } else {
            self = .panes
        }
    }

    var sentence: LocalizedStringResource {
        switch self {
        case let .command(command): "Macterm cannot read what \(command) runs."
        case let .host(host): "Macterm cannot read what runs on \(host)."
        case .panes: "Macterm cannot read what runs in some panes."
        }
    }
}

extension AppState {
    /// What each terminal pane of `panes` runs. A pane that is not in the
    /// result could not be read: its server or host did not answer, or its
    /// command does not show. A pane that shows a file runs nothing.
    func layoutReadings(of panes: [Pane]) async -> [UUID: LayoutPaneReading] {
        var readings: [UUID: LayoutPaneReading] = [:]
        var unshown: [(pane: Pane, session: String)] = []
        var remote: [(pane: Pane, session: String)] = []
        var shown: [(pane: Pane, front: pid_t)] = []
        for pane in panes {
            guard let session = pane.sessionName else { continue }
            if let host = pane.remoteDestination, isPlainHost(host), SurfaceRegistry.shared.view(of: pane) == nil {
                // A plain ssh shell runs in a view, and no window made one.
                readings[pane.id] = LayoutPaneReading(hasSession: false)
            } else if pane.isRemote {
                remote.append((pane, session))
            } else if let front = ProcessInspector.foregroundPID(forPane: pane) {
                shown.append((pane, front))
            } else {
                unshown.append((pane, session))
            }
        }
        // The sessions are asked at once: the CLI waits a few seconds only.
        let inspect = sessionClient.inspectSession
        let asked = (remote.map(\.pane) + shown.map(\.pane) + unshown.map(\.pane))
            .compactMap { pane in pane.sessionName.map { (id: pane.id, session: $0) } }
        let states = await withTaskGroup(of: (UUID, MactermProtocol.TerminalState?).self) { group in
            for (id, session) in asked {
                group.addTask { await (id, inspect(session)) }
            }
            var states: [UUID: MactermProtocol.TerminalState] = [:]
            for await (id, state) in group {
                states[id] = state
            }
            return states
        }
        for (pane, front) in shown {
            var reading = LayoutPaneReading.local(front: front, state: states[pane.id])
            if let folder = SurfaceRegistry.shared.view(of: pane)?.currentPwd { reading?.folder = folder }
            readings[pane.id] = reading
        }
        for (pane, _) in remote {
            readings[pane.id] = .remote(states[pane.id], reported: pane.remoteForegroundCommand)
        }
        guard !unshown.isEmpty, let listed = await sessionClient.listSessions() else { return readings }
        for (pane, name) in unshown {
            let id = pane.id
            guard let session = listed.first(where: { $0.name == name }) else {
                readings[id] = LayoutPaneReading(hasSession: false)
                continue
            }
            if !session.isRunning {
                readings[id] = LayoutPaneReading()
            } else if let shell = session.shellPID {
                var reading = readLocalShell(shell, states[id])
                if let folder = reading?.folder { reading?.folder = LayoutPaneReading.spelled(folder, under: pane.projectPath) }
                readings[id] = reading
            }
        }
        return readings
    }

    /// The commands that a save of the project leaves out, one for each pane.
    func leftOutCommands(of project: Project, readings: [UUID: LayoutPaneReading]) -> [LeftOutCommand] {
        model.tabs(of: project.id).flatMap { tab in
            tab.splitRoot.allPanes().compactMap { pane in
                (readings[pane.id]?.unwritten ?? readings[pane.id]?.hidden).map {
                    LeftOutCommand(command: $0, tab: tab.sidebarTitle)
                }
            }
        }
    }

    /// Says that a save left commands out. A toast shows one command. More do
    /// not fit, so it has their count and a button that lists them.
    func presentLeftOut(_ left: [LeftOutCommand]) {
        let list = left.map { String(localized: $0.resource) }
        guard list.count > 1 else {
            presentToast(
                String(localized: "Layout saved without all commands"),
                subtitle: String(localized: "Not written: \(list.joined())")
            )
            return
        }
        let title = String(localized: "Layout saved without \(list.count) commands")
        let show = Toast.Action(title: String(localized: "Show Commands")) { [weak self] in
            self?.presentLayoutError(verb: .save, message: list.joined(separator: "\n"), title: title)
        }
        presentToast(title, action: show)
    }

    /// Throws when a save would write over `run` or `shell` lines of the
    /// project's file while a pane could not be read. A file that does not
    /// read can have such lines too.
    func refuseLossySave(of project: Project, readings: [UUID: LayoutPaneReading]) throws {
        let unreadPanes = panes(inProject: project.id).filter { pane in
            let reading = readings[pane.id]
            return pane.sessionName != nil
                && (reading?.hasSession != true || reading?.hidden != nil || reading?.unwritten != nil)
        }
        // A command that does not show, or that Macterm cannot write, has its
        // own advice, so it comes first.
        guard let unread = unreadPanes.first(where: { readings[$0.id]?.hidden != nil })
            ?? unreadPanes.first(where: { readings[$0.id]?.unwritten != nil })
            ?? unreadPanes.first
        else { return }
        do {
            let file = try layoutFiles.layout(for: project)
            guard file.tabs.contains(where: \.layout.declaresProgram) else { return }
        } catch LayoutFileError.noProjectFile, LayoutFileError.noTabs, LayoutFileError.noFolder {
            return
        } catch {
            logger.warning("saveLayout: the file does not read: \(EnglishErrorText.describe(error), privacy: .public)")
        }
        if let command = readings[unread.id]?.hidden { throw LayoutFileError.unreadCommand(command) }
        if readings[unread.id]?.unwritten != nil {
            throw LayoutFileError.unwritableCommands(leftOutCommands(of: project, readings: readings))
        }
        guard case let .remote(user, host, _)? = unread.remoteSpec else { throw LayoutFileError.unreadPanes(host: nil) }
        if isPlainHost(HostCommands.destination(user: user, host: host)) { throw LayoutFileError.plainHost(host) }
        throw LayoutFileError.unreadPanes(host: host)
    }
}

private let logger = Logger(subsystem: appBundleID, category: "AppState")

private extension LayoutNode {
    /// Whether a pane of this tree has a `run` or a `shell` line.
    var declaresProgram: Bool {
        switch self {
        case let .pane(pane): pane.run != nil || pane.shell != nil
        case let .split(branch): branch.first.declaresProgram || branch.second.declaresProgram
        }
    }
}
