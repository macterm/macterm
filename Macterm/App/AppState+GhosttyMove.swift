import Foundation

extension AppState {
    /// Shows what the move of the Ghostty config did, one time. A user with
    /// no Ghostty config sees nothing. The record is marked as seen when the
    /// sheet closes, so a quit before that shows it again.
    func presentGhosttyMoveIfNeeded(in window: WindowState, record url: URL = GhosttyMoveRecord.url()) {
        guard let record = GhosttyMoveRecord.read(from: url), record.isOver, record.hasNews, !record.isSeen else { return }
        window.ghosttyMove = record
    }
}
