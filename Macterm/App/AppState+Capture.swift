import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "AppState+Capture")

/// A reading of a pane of a pinned tab or a desktop widget, and what ran then.
struct CapturedReading {
    /// The leader of the foreground group, or a remote pane's command line. A
    /// reading counts only while the pane still has it.
    var key: String
    var reading: LayoutPaneReading
}

/// Pinned tabs and desktop widgets save what a pane runs with no action of the
/// user. They use the reading and the rule of Save Layout (`RunLine`), so no
/// value of a variable goes into `pinned.yaml` or `widgets.yaml`.
///
/// A save of them can be at once (a pin, a quit), and the line that the shell
/// ran comes from the server. So the poll reads the panes before
/// (`refreshCaptureReadings`), and a save takes that reading.
extension AppState {
    private var capturedPanes: [Pane] {
        let tabs = pinnedTabs + desktopWidgets.compactMap(\.tab)
        return tabs.flatMap { $0.splitRoot.allPanes() }
    }

    private func captureKey(of pane: Pane) -> String? {
        pane.isRemote ? pane.remoteForegroundCommand : ProcessInspector.foregroundPID(forPane: pane).map(String.init)
    }

    /// What `pane` runs, and whether that is a whole reading. With no reading
    /// of the server, only the arguments show: a command with no line then
    /// keeps the old `run:`, because the typed line that can match it is not
    /// known. A command that came after a reading is not sure to be that line,
    /// so the old `run:` goes.
    func captureReading(of pane: Pane) -> (reading: LayoutPaneReading, isSure: Bool)? {
        // What a prompt hook runs is not a command of the user.
        guard !pane.isShellAtPrompt, let key = captureKey(of: pane) else { return nil }
        let held = captureReadings[pane.id]
        if let held, held.key == key { return (held.reading, true) }
        guard !pane.isRemote, let front = pid_t(key), let reading = LayoutPaneReading.local(front: front) else { return nil }
        return (reading, held != nil)
    }

    /// The declaration of a pinned tab or a widget. A pane at its prompt keeps
    /// the `run:` of `previous`. A command with no line takes it out, because
    /// an old command that starts at the next launch is worse than a shell.
    /// The `run:` stays when it is the line that the shell ran.
    func capturedDeclaration(
        for tab: TerminalTab,
        previous: LayoutTab?,
        read: ((Pane) -> (reading: LayoutPaneReading, isSure: Bool)?)? = nil
    ) -> LayoutTab {
        let panes = tab.splitRoot.allPanes()
        let old = previous?.layout.leaves ?? []
        var commands: [UUID: String] = [:]
        var removed: Set<Int> = []
        for (index, pane) in panes.enumerated() {
            guard let captured = read.map({ $0(pane) }) ?? captureReading(of: pane) else { continue }
            let oldRun = old.count == panes.count ? old[index].run : nil
            if captured.reading.unwritten == nil, captured.reading.hidden == nil {
                commands[pane.id] = captured.reading.command
            } else if let oldRun, captured.reading.typedLine == oldRun {
                commands[pane.id] = oldRun
            } else if captured.isSure {
                removed.insert(index)
            }
        }
        var fresh = LayoutSerializer.pinnedDeclaration(for: tab, liveCommand: { commands[$0.id] })
        if let previous { fresh.layout = fresh.layout.preservingRuns(from: previous.layout) }
        if fresh.layout.leaves.enumerated().contains(where: { removed.contains($0.offset) && $0.element.run != nil }) {
            logger.info("capture: a command has no line, so its run: is removed")
        }
        fresh.layout = fresh.layout.removingRuns(at: removed)
        return fresh
    }

    /// Reads what the panes of pinned tabs and widgets run, as a save does.
    func refreshCaptureReadings() async {
        let panes = capturedPanes
        let keys = Dictionary(panes.compactMap { pane in captureKey(of: pane).map { (pane.id, $0) } }) { first, _ in first }
        guard !keys.isEmpty else { return }
        let readings = await layoutReadings(of: panes)
        for pane in panes {
            // What started while the server was asked has no reading yet.
            guard let key = keys[pane.id], key == captureKey(of: pane), let reading = readings[pane.id], reading.hasSession
            else { continue }
            captureReadings[pane.id] = CapturedReading(key: key, reading: reading)
        }
    }
}

extension LayoutNode {
    /// The leaves in tree order, which is the order of a tab's panes.
    var leaves: [LayoutPane] {
        switch self {
        case let .pane(pane): [pane]
        case let .split(branch): branch.first.leaves + branch.second.leaves
        }
    }

    /// Without the `run:` of the leaves at `indexes`, counted in tree order.
    func removingRuns(at indexes: Set<Int>) -> LayoutNode {
        switch self {
        case var .pane(pane):
            if indexes.contains(0) { pane.run = nil }
            return .pane(pane)
        case let .split(branch):
            let count = branch.first.leaves.count
            return .split(LayoutBranch(
                direction: branch.direction,
                ratio: branch.ratio,
                first: branch.first.removingRuns(at: indexes),
                second: branch.second.removingRuns(at: Set(indexes.map { $0 - count }))
            ))
        }
    }
}
