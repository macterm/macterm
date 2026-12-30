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

    /// A local pane from the shell of its session: what a pane reads that no
    /// window drew since the launch, so it has no view and no link. nil when
    /// the foreground does not read.
    static func local(shell: pid_t) -> LayoutPaneReading? {
        guard let pid = ProcessInspector.foregroundGroup(ofLeader: shell) else { return nil }
        return LayoutPaneReading(
            command: ProcessInspector.runningCommand(pid: pid),
            shell: ProcessInspector.runningShell(pid: pid),
            folder: ProcessInspector.workingDirectory(pid: pid)
        )
    }

    /// A remote pane from its host's answer to `session.inspect`. `reported`
    /// is the command line of the pane's link, which is not cut; a pane with
    /// no link takes the host's arguments, where one word that names a shell
    /// is a shell at its prompt. nil when the host cannot say.
    static func remote(_ state: MactermProtocol.TerminalState, reported: String?) -> LayoutPaneReading? {
        if state.exited || state.busy == false { return LayoutPaneReading() }
        if let reported { return LayoutPaneReading(command: reported) }
        guard state.busy == true, let words = state.foregroundArgv?.map({ String(decoding: $0.bytes, as: UTF8.self) }),
              let first = words.first
        else { return nil }
        if words.count == 1, ProcessInspector.isShellProcessName(first) { return LayoutPaneReading() }
        return LayoutPaneReading(command: words.joined(separator: " "))
    }
}

extension AppState {
    /// What each terminal pane of `panes` runs. A pane that is not in the
    /// result could not be read: its session is not there, or its server or
    /// host did not answer. A pane that shows a file runs nothing.
    func layoutReadings(of panes: [Pane]) async -> [UUID: LayoutPaneReading] {
        var readings: [UUID: LayoutPaneReading] = [:]
        var unshown: [(pane: UUID, session: String)] = []
        for pane in panes {
            guard let session = pane.sessionName else { continue }
            if pane.isRemote {
                guard let state = await sessionClient.inspectSession(session) else { continue }
                readings[pane.id] = .remote(state, reported: pane.remoteForegroundCommand)
            } else if ProcessInspector.rootPID(forPane: pane) != nil {
                readings[pane.id] = LayoutPaneReading(
                    command: ProcessInspector.runningCommand(forPane: pane),
                    shell: ProcessInspector.runningShell(forPane: pane),
                    folder: SurfaceRegistry.shared.view(of: pane)?.currentPwd
                )
            } else {
                unshown.append((pane.id, session))
            }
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
        guard let unread = panes(inProject: project.id).first(where: { $0.sessionName != nil && readings[$0.id] == nil })
        else { return }
        do {
            let file = try layoutFiles.layout(for: project)
            guard file.tabs.contains(where: \.layout.declaresProgram) else { return }
        } catch LayoutFileError.noProjectFile, LayoutFileError.noTabs, LayoutFileError.noFolder {
            return
        } catch {
            logger.warning("saveLayout: the file does not read: \(EnglishErrorText.describe(error), privacy: .public)")
        }
        throw LayoutFileError.unreadPanes(host: unread.remoteSpec.flatMap { spec in
            if case let .remote(_, host, _) = spec { host } else { nil }
        })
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
