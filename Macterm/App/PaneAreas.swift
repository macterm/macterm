import CoreGraphics
import Foundation

/// The settled pane area of each window (`AppState.paneAreaChanged`).
///
/// - A size settles `settleDelay` after its last change. It does not settle
///   during a live resize of the window. So a window resize gives one layout
///   of the background tabs, at its end. The open and the close of the
///   sidebar also give one layout.
/// - The first size of a window settles at once. Another project at the same
///   size also settles at once.
/// - **The area of a tab that no window shows** (`area(forProjectShownIn:)`):
///   the area of the window that settled last of the windows that show its
///   project. When no window shows its project, the area of the window that
///   settled last.
@MainActor
final class PaneAreas {
    /// The quiet time after the last change before a size settles.
    static let settleDelay: TimeInterval = 0.3

    private struct Area {
        var size: CGSize
        var projectID: UUID
        /// The order of the settles: a higher value settled later.
        var order: Int
    }

    private var settled: [UUID: Area] = [:]
    private var nextOrder = 0
    private var pending: [UUID: DispatchWorkItem] = [:]

    /// Whether the window is in a live resize. A seam for tests.
    var isResizing: (UUID) -> Bool = { _ in false }
    /// Runs `work` after `delay`. A seam for tests.
    var schedule: (TimeInterval, DispatchWorkItem) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Window `windowID` shows `projectID` in a pane area of `size`. `settle`
    /// runs when the size settles.
    func report(_ size: CGSize, project projectID: UUID, window windowID: UUID, settle: @escaping () -> Void) {
        guard size.width > 0, size.height > 0 else { return }
        pending[windowID]?.cancel()
        pending[windowID] = nil
        let last = settled[windowID]
        if let last, last.size == size, last.projectID == projectID { return }
        if last == nil || last?.size == size {
            commit(size, project: projectID, window: windowID, settle: settle)
        } else {
            wait(size, project: projectID, window: windowID, settle: settle)
        }
    }

    /// Forget a closed window.
    func forget(_ windowID: UUID) {
        pending[windowID]?.cancel()
        pending[windowID] = nil
        settled[windowID] = nil
    }

    /// The area for a tab that no window shows. `showing` is the windows
    /// that show its project. Nil before a window settled.
    func area(forProjectShownIn showing: [UUID]) -> CGSize? {
        let candidates = showing.compactMap { settled[$0] }
        let pool = candidates.isEmpty ? Array(settled.values) : candidates
        return pool.max { $0.order < $1.order }?.size
    }

    private func wait(_ size: CGSize, project projectID: UUID, window windowID: UUID, settle: @escaping () -> Void) {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            pending[windowID] = nil
            if isResizing(windowID) {
                wait(size, project: projectID, window: windowID, settle: settle)
            } else {
                commit(size, project: projectID, window: windowID, settle: settle)
            }
        }
        pending[windowID] = work
        schedule(Self.settleDelay, work)
    }

    private func commit(_ size: CGSize, project projectID: UUID, window windowID: UUID, settle: () -> Void) {
        nextOrder += 1
        settled[windowID] = Area(size: size, projectID: projectID, order: nextOrder)
        settle()
    }
}
