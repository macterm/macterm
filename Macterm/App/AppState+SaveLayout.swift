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
            folder: ProcessInspector.workingDirectory(pid: pid),
            process: ProcessInspector.runningProcessName(pid: pid)
        )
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
    /// something else than it last reported. A pane with no link takes the
    /// host's arguments, where one word that names a shell is a shell at its
    /// prompt. Arguments that the host cut are not a command. nil when
    /// nothing says what runs.
    static func remote(_ state: MactermProtocol.TerminalState?, reported: String?) -> LayoutPaneReading? {
        guard let state else { return nil }
        if state.exited || state.busy == false { return LayoutPaneReading() }
        if let reported { return LayoutPaneReading(command: reported) }
        guard state.busy == true,
              let words = state.foregroundArgv?.map({ String(decoding: $0.bytes, as: UTF8.self) }),
              let first = words.first
        else { return nil }
        if words.count == 1, ProcessInspector.isShellProcessName(first) { return LayoutPaneReading() }
        let command = words.joined(separator: " ")
        return command.utf8.count < argumentsCut ? LayoutPaneReading(command: command) : nil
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
        for pane in panes {
            guard let session = pane.sessionName else { continue }
            if let host = pane.remoteDestination, isPlainHost(host), SurfaceRegistry.shared.view(of: pane) == nil {
                // A plain ssh shell runs in a view, and no window made one.
                readings[pane.id] = LayoutPaneReading(hasSession: false)
            } else if pane.isRemote {
                remote.append((pane, session))
            } else if let front = ProcessInspector.foregroundPID(forPane: pane) {
                var reading = LayoutPaneReading.local(front: front)
                if let folder = SurfaceRegistry.shared.view(of: pane)?.currentPwd { reading?.folder = folder }
                readings[pane.id] = reading
            } else {
                unshown.append((pane, session))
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
        for (pane, name) in unshown {
            let id = pane.id
            guard let session = listed.first(where: { $0.name == name }) else {
                readings[id] = LayoutPaneReading(hasSession: false)
                continue
            }
            if !session.isRunning {
                readings[id] = LayoutPaneReading()
            } else if let shell = session.shellPID {
                var reading = readLocalShell(shell)
                if let folder = reading?.folder { reading?.folder = LayoutPaneReading.spelled(folder, under: pane.projectPath) }
                readings[id] = reading
            }
        }
        return readings
    }

    /// Throws when a save would write over `run` or `shell` lines of the
    /// project's file while a pane could not be read. A file that does not
    /// read can have such lines too.
    func refuseLossySave(of project: Project, readings: [UUID: LayoutPaneReading]) throws {
        let unreadPanes = panes(inProject: project.id).filter { pane in
            pane.sessionName != nil && (readings[pane.id]?.hasSession != true || readings[pane.id]?.hidden != nil)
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
