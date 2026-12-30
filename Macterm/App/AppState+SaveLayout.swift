import Foundation
import os

/// What a pane runs now, for Save Layout.
struct LayoutPaneReading: Equatable {
    /// The command in front, nil at a shell prompt.
    var command: String?
    /// A shell in front that is not the login shell.
    var shell: String?
    /// The folder of a local pane, nil for the folder where it was made.
    var folder: String?
    /// The name of a process whose arguments do not read, such as `sudo`. The
    /// pane then counts as not read.
    var hidden: String?

    /// A local pane from the shell of its session: what a pane reads that no
    /// window drew since the launch, so it has no view and no link. nil when
    /// the foreground does not read.
    static func local(shell: pid_t) -> LayoutPaneReading? {
        guard let pid = ProcessInspector.foregroundGroup(ofLeader: shell) else { return nil }
        return local(front: pid)
    }

    /// A local pane from the leader of its foreground group. Arguments that
    /// do not read, as those of a command of root (`sudo`), are a command and
    /// not a prompt: the reading then has only its name. nil with no name.
    static func local(front pid: pid_t) -> LayoutPaneReading? {
        guard let args = ProcessInspector.argv(pid: pid), !args.isEmpty else {
            return ProcessInspector.runningProcessName(pid: pid).map { LayoutPaneReading(hidden: $0) }
        }
        return LayoutPaneReading(
            command: ProcessInspector.runningCommand(pid: pid),
            shell: ProcessInspector.runningShell(pid: pid),
            folder: ProcessInspector.workingDirectory(pid: pid)
        )
    }

    /// The most bytes of arguments that a session gives (`args_max` of the
    /// server's `foreground.zig`), less the bytes of one character.
    private static let argumentsCut = 1020

    /// A remote pane. `reported` is the command line that the pane's link
    /// last gave, and `state` the host's answer to `session.inspect`, nil
    /// when it did not answer. A pane with no link takes the host's
    /// arguments, where one word that names a shell is a shell at its prompt.
    /// Arguments that the host cut are not a command. nil when nothing says
    /// what runs.
    static func remote(_ state: MactermProtocol.TerminalState?, reported: String?) -> LayoutPaneReading? {
        if let state, state.exited || state.busy == false { return LayoutPaneReading() }
        if let reported { return LayoutPaneReading(command: reported) }
        guard let state, state.busy == true,
              let words = state.foregroundArgv?.map({ String(decoding: $0.bytes, as: UTF8.self) }),
              let first = words.first
        else { return nil }
        if words.count == 1, ProcessInspector.isShellProcessName(first) { return LayoutPaneReading() }
        let command = words.joined(separator: " ")
        return command.utf8.count < argumentsCut ? LayoutPaneReading(command: command) : nil
    }
}

extension AppState {
    /// What each terminal pane of `panes` runs. A pane that is not in the
    /// result could not be read: its session is not there, its server or
    /// host did not answer, or its command does not show. A pane that shows a
    /// file runs nothing.
    func layoutReadings(of panes: [Pane]) async -> [UUID: LayoutPaneReading] {
        var readings: [UUID: LayoutPaneReading] = [:]
        var unshown: [(pane: UUID, session: String)] = []
        var remote: [(pane: Pane, session: String)] = []
        for pane in panes {
            guard let session = pane.sessionName else { continue }
            if pane.isRemote {
                remote.append((pane, session))
            } else if let front = ProcessInspector.foregroundPID(forPane: pane) {
                var reading = LayoutPaneReading.local(front: front)
                if let folder = SurfaceRegistry.shared.view(of: pane)?.currentPwd { reading?.folder = folder }
                readings[pane.id] = reading
            } else {
                unshown.append((pane.id, session))
            }
        }
        // The hosts are asked at once: the CLI waits a few seconds only.
        let inspect = sessionClient.inspectSession
        let states = await withTaskGroup(of: (UUID, MactermProtocol.TerminalState?).self) { group in
            for entry in remote {
                let id = entry.pane.id
                let session = entry.session
                group.addTask { await (id, inspect(session)) }
            }
            var states: [UUID: MactermProtocol.TerminalState] = [:]
            for await (id, state) in group {
                states[id] = state
            }
            return states
        }
        for (pane, _) in remote {
            readings[pane.id] = .remote(states[pane.id], reported: pane.remoteForegroundCommand)
        }
        guard !unshown.isEmpty, let listed = await sessionClient.listSessions() else { return readings }
        for (id, name) in unshown {
            guard let session = listed.first(where: { $0.name == name }) else { continue }
            if !session.isRunning {
                readings[id] = LayoutPaneReading()
            } else if let shell = session.shellPID {
                readings[id] = readLocalShell(shell)
            }
        }
        return readings
    }

    /// Throws when a save would write over `run` or `shell` lines of the
    /// project's file while a pane could not be read. A file that does not
    /// read can have such lines too.
    func refuseLossySave(of project: Project, readings: [UUID: LayoutPaneReading]) throws {
        let unreadPanes = panes(inProject: project.id).filter { pane in
            pane.sessionName != nil && (readings[pane.id] == nil || readings[pane.id]?.hidden != nil)
        }
        // A command that does not show has its own advice, so it comes first.
        guard let unread = unreadPanes.first(where: { readings[$0.id]?.hidden != nil }) ?? unreadPanes.first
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
