import AppKit
import Foundation
import Observation

enum SidebarItem: Hashable {
    case project(UUID)
    case tab(projectID: UUID, tabID: UUID)

    var isTab: Bool {
        if case .tab = self { true } else { false }
    }
}

enum SidebarRenameTarget: Equatable {
    case project(UUID)
    case tab(UUID)
}

/// Transient UI state shared by every presentation of `SidebarContent`.
///
/// The native split-view sidebar remains mounted while the hover overlay shows
/// a second copy of the same content. Keeping this state on either view would
/// give the copies different selection state and two competing rename fields.
/// `MainWindow` tells each copy whether it is interactive; this shared state
/// makes them one logical sidebar without lifecycle arbitration. Which project
/// sections are open is not here: it is per window and persisted, so it lives
/// on `WindowState.expandedRows`, which both copies read.
@MainActor @Observable
final class SidebarPresentationState {
    var selection: Set<SidebarItem> = []
    var scrollPosition: SidebarItem?
    var renameText = ""

    /// Every row the sidebar is currently showing, in visual order (pinned
    /// records, then each project's header followed by its tabs while it is
    /// expanded). `SidebarContent` publishes it because it is the view that
    /// builds that order; the sidebar's keys read it
    /// (`AppState.requestRemove`). Empty until the first publish.
    var orderedItems: [SidebarItem] = []

    private(set) var renameTarget: SidebarRenameTarget?
    private(set) var originalCustomTitle: String?
    /// Ends the open rename with its text. The row of the rename sets it.
    @ObservationIgnored
    private var commitOpenRename: (() -> Void)?

    func beginRename(
        _ target: SidebarRenameTarget,
        text: String,
        originalCustomTitle: String? = nil,
        commit: (() -> Void)? = nil
    ) {
        // A second rename keeps the text of the first, as a click away does.
        commitOpenRename?()
        commitOpenRename = commit
        renameTarget = target
        renameText = text
        self.originalCustomTitle = originalCustomTitle
        // A rename opened by double-clicking an inactive row also switches to
        // it, and the pane that becomes focused asks for first responder on a
        // retry loop that can outlive this gesture. See the flag's own notes.
        FocusRestoration.isEditingInlineName = true
    }

    func isRenaming(_ target: SidebarRenameTarget) -> Bool {
        renameTarget == target
    }

    func completeRename(_ target: SidebarRenameTarget) -> (text: String, originalCustomTitle: String?)? {
        guard isRenaming(target) else { return nil }
        let result = (renameText, originalCustomTitle)
        clearRename()
        return result
    }

    func cancelRename(_ target: SidebarRenameTarget) -> Bool {
        guard isRenaming(target) else { return false }
        clearRename()
        return true
    }

    /// Drop any draft when a temporary overlay closes without being promoted.
    /// Promotion deliberately skips this so the native presentation can carry
    /// the same editor forward.
    func discardRename() {
        clearRename()
    }

    private func clearRename() {
        renameTarget = nil
        renameText = ""
        originalCustomTitle = nil
        commitOpenRename = nil
        FocusRestoration.isEditingInlineName = false
    }
}
