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

    func captureKey(of pane: Pane) -> String? {
        pane.isRemote ? pane.remoteForegroundCommand : ProcessInspector.foregroundPID(forPane: pane).map(String.init)
    }

    /// What `pane` runs, by the last read of the server. nil with no read of
    /// what it runs now: the arguments alone can have the value of a variable,
    /// so a save then writes no command and keeps the `run:` that it has.
    func captureReading(of pane: Pane) -> LayoutPaneReading? {
        // What a prompt hook runs is not a command of the user.
        guard !pane.isShellAtPrompt, let held = captureReadings[pane.id], held.key == captureKey(of: pane) else { return nil }
        return held.reading
    }

    /// The declaration of a pinned tab or a widget. A pane at its prompt keeps
    /// the `run:` of `previous`. A command with no line takes it out, because
    /// an old command that starts at the next launch is worse than a shell.
    /// The `run:` stays when it is the line that the shell ran, and when that
    /// line is not known.
    func capturedDeclaration(
        for tab: TerminalTab,
        previous: LayoutTab?,
        read: ((Pane) -> LayoutPaneReading?)? = nil
    ) -> LayoutTab {
        let oldRuns = Set(previous?.layout.leaves.compactMap(\.run) ?? [])
        var commands: [UUID: String] = [:]
        var leftOut: [Int: String] = [:]
        for (index, pane) in tab.splitRoot.allPanes().enumerated() {
            guard let reading = read.map({ $0(pane) }) ?? captureReading(of: pane) else { continue }
            // A `run:` that is the line the shell ran stays as it is, also in
            // a tree that a split or a close changed.
            if let typed = reading.typedLine, oldRuns.contains(typed) {
                commands[pane.id] = typed
            } else if reading.unwritten == nil, reading.hidden == nil {
                commands[pane.id] = reading.command
            } else if let typed = reading.typedLine {
                leftOut[index] = typed
            }
        }
        var fresh = LayoutSerializer.pinnedDeclaration(for: tab, liveCommand: { commands[$0.id] })
        if let previous { fresh.layout = fresh.layout.preservingRuns(from: previous.layout) }
        let kept = fresh.layout.leaves
        let removed = Set(leftOut.filter { kept.indices.contains($0.key) && kept[$0.key].run != nil && kept[$0.key].run != $0.value }.keys)
        if !removed.isEmpty { logger.info("capture: a command has no line, so its run: is removed") }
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
