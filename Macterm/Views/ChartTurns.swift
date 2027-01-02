import AppKit
import SwiftUI

/// Builds the charts of a project screen after its first frame, one in each
/// frame (issue 1613). A `Chart` takes some milliseconds to build and only the
/// main thread can build it, so the screen shows first and no frame waits for
/// two of them. The frames of the display drive it, not a delay.
@MainActor
final class ChartTurns: NSObject {
    static let shared = ChartTurns()

    private var waiting: [(id: UUID, build: () -> Void)] = []
    private var link: CADisplayLink?
    /// The screen's first frame is on the display from the second tick.
    private var ticks = 0

    /// `build` runs in a frame of its own. With no display it runs at once.
    func wait(_ id: UUID, build: @escaping () -> Void) {
        waiting.append((id, build))
        guard link == nil else { return }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            waiting = []
            return build()
        }
        ticks = 0
        link = screen.displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }

    /// The chart left the window before its turn.
    func leave(_ id: UUID) {
        waiting.removeAll { $0.id == id }
        stopIfDone()
    }

    @objc
    private func tick() {
        ticks += 1
        guard ticks > 1, !waiting.isEmpty else { return }
        waiting.removeFirst().build()
        stopIfDone()
    }

    private func stopIfDone() {
        guard waiting.isEmpty else { return }
        link?.invalidate()
        link = nil
    }
}

extension EnvironmentValues {
    /// Whether the charts wait for a turn of `ChartTurns`: on the project
    /// screen, not in a preview of the gallery.
    @Entry var chartsTakeTurns = false
}

/// A chart, or its empty space until its turn. The space has the size of the
/// chart, so nothing moves.
struct ChartInTurn<Content: View>: View {
    @Environment(\.chartsTakeTurns) private var takesTurns
    @State private var id = UUID()
    @State private var isBuilt = false
    @ViewBuilder let chart: Content

    var body: some View {
        if isBuilt || !takesTurns {
            chart
        } else {
            Color.clear
                .onAppear { ChartTurns.shared.wait(id) { isBuilt = true } }
                .onDisappear { ChartTurns.shared.leave(id) }
        }
    }
}
