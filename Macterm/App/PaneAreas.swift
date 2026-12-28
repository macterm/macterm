import CoreGraphics
import Foundation

/// The settled pane area of each window (`AppState.paneAreaChanged`).
///
/// - A size settles `settleDelay` after its last change. It does not settle
///   while the window lays out (`isLayingOut`): during a live resize, and
///   before the window's sidebar has its saved width, or is closed when it
///   was hidden at the quit (issue 1325). So a window resize
///   gives one layout of the background tabs, at its end. The open and the
///   close of the sidebar also give one layout, and so does a new window,
///   whose sidebar first has the width of its content (issue 1219).
/// - The first size of the first window settles at once, unless the window
///   lays out. The first size of another window waits as a change does, so
///   a change right after it gives no second layout. Another project at the
///   same size settles at once.
/// - **The area of a tab that no window shows** (`area(forProjectShownIn:)`):
///   the area of the window that settled last of the windows that show its
///   project. When no window shows its project, the area of the window that
///   settled last. A window that does not count (`counts`: minimized or
///   hidden) is skipped while another window counts. Its settles do not make
///   it the window that settled last.
@MainActor
final class PaneAreas {
    /// The quiet time after the last change before a size settles.
    static let settleDelay: TimeInterval = 0.3

    private struct Area {
        var size: CGSize
        /// Nil for a window that shows no project.
        var projectID: UUID?
        /// The order of the settles: a higher value settled later.
        var order: Int
    }

    private var settled: [UUID: Area] = [:]
    /// The last size of each window, settled or not.
    private var reported: [UUID: CGSize] = [:]
    private var nextOrder = 0
    private var pending: [UUID: DispatchWorkItem] = [:]

    /// Whether the window's area counts now: false for a minimized or a
    /// hidden window.
    var counts: (UUID) -> Bool = { _ in true }

    /// Whether the window lays out now: a live resize, or a sidebar that
    /// does not have its saved width yet, or is not closed yet
    /// (`WindowAppearance.isRestoringSidebarWidth`). A seam for tests.
    var isLayingOut: (UUID) -> Bool = { _ in false }
    /// Runs `work` after `delay`. A seam for tests.
    var schedule: (TimeInterval, DispatchWorkItem) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Window `windowID` shows `projectID` in a pane area of `size`. `settle`
    /// runs when the size settles.
    func report(_ size: CGSize, project projectID: UUID?, window windowID: UUID, settle: @escaping () -> Void) {
        guard size.width > 0, size.height > 0 else { return }
        reported[windowID] = size
        // A window that laid out a moment ago can still change: its hidden
        // sidebar closes with an animation.
        let waited = pending[windowID] != nil
        pending[windowID]?.cancel()
        pending[windowID] = nil
        let last = settled[windowID]
        if let last, last.size == size, last.projectID == projectID { return }
        if !isLayingOut(windowID), (last == nil && settled.isEmpty && !waited) || last?.size == size {
            commit(size, project: projectID, window: windowID, settle: settle)
        } else {
            wait(size, project: projectID, window: windowID, settle: settle)
        }
    }

    /// Forget a closed window. Returns whether it had a settled area, so
    /// that the tabs that took it can take another.
    @discardableResult
    func forget(_ windowID: UUID) -> Bool {
        reported[windowID] = nil
        pending[windowID]?.cancel()
        pending[windowID] = nil
        return settled.removeValue(forKey: windowID) != nil
    }

    /// Whether window `windowID` settled its area, or does not count.
    func isSettled(_ windowID: UUID) -> Bool {
        settled[windowID] != nil || !counts(windowID)
    }

    /// The pane area that window `windowID` has now, also before it settles.
    func current(in windowID: UUID) -> CGSize? {
        reported[windowID]
    }

    /// The area for a tab that no window shows. `showing` is the windows
    /// that show its project. Nil before a window settled.
    func area(forProjectShownIn showing: [UUID]) -> CGSize? {
        let counted = settled.filter { counts($0.key) }
        let base = counted.isEmpty ? settled : counted
        let candidates = showing.compactMap { base[$0] }
        let pool = candidates.isEmpty ? Array(base.values) : candidates
        return pool.max { $0.order < $1.order }?.size
    }

    /// `held`: an earlier wait found the window laying out. The size that
    /// the layout gives can come after the layout ends (the sidebar gets its
    /// width, and SwiftUI reports the new size on a later turn), so a held
    /// size waits one more delay. A new size cancels the wait.
    private func wait(
        _ size: CGSize, project projectID: UUID?, window windowID: UUID, held: Bool = false, settle: @escaping () -> Void
    ) {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            pending[windowID] = nil
            if isLayingOut(windowID) {
                wait(size, project: projectID, window: windowID, held: true, settle: settle)
            } else if held {
                wait(size, project: projectID, window: windowID, settle: settle)
            } else {
                commit(size, project: projectID, window: windowID, settle: settle)
            }
        }
        pending[windowID] = work
        schedule(Self.settleDelay, work)
    }

    private func commit(_ size: CGSize, project projectID: UUID?, window windowID: UUID, settle: () -> Void) {
        var order = settled[windowID]?.order ?? 0
        if counts(windowID) {
            nextOrder += 1
            order = nextOrder
        }
        settled[windowID] = Area(size: size, projectID: projectID, order: order)
        settle()
    }
}
