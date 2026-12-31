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

    func isRow(_ item: SidebarItem) -> Bool {
        switch (self, item) {
        case let (.project(id), .project(row)): id == row
        case let (.tab(id), .tab(_, row)): id == row
        default: false
        }
    }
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

    /// The row that a rename waits for (`AppState.requestTabRename`). The row
    /// takes it when it is in the sidebar, and opens its field.
    private(set) var renameRequest: SidebarRenameTarget?
    private(set) var renameTarget: SidebarRenameTarget?
    /// The number of the last rename that began. Each rename makes a new
    /// field, also in the same row: an older field reports the loss of its
    /// focus late, and that must not end the new rename (issue 1495).
    private(set) var renameID = 0
    /// SwiftUI knows that the open field has the focus. Before that, the
    /// field can be the first responder already, but SwiftUI does not write
    /// what the user types to `renameText` (issue 1495).
    @ObservationIgnored
    private(set) var renameFieldHasFocus = false
    private(set) var originalCustomTitle: String?
    /// Ends the open rename with its text. The row of the rename sets it.
    @ObservationIgnored
    private var commitOpenRename: (() -> Void)?
    @ObservationIgnored
    private var requestTimeout: Task<Void, Never>?
    @ObservationIgnored
    private var keysHeldUntil = Date.distantPast

    /// How long a request waits for its row and its field. The sidebar can
    /// have to open first.
    static let renameWait: TimeInterval = 2

    /// True from a request until its rename ends, for `renameWait` at most:
    /// no pane takes the keys (`FocusRestoration.keepKeysForRename`). The
    /// limit is for a row that goes away while its field is open.
    var holdsKeysForRename: Bool {
        (renameRequest != nil || renameTarget != nil) && Date() < keysHeldUntil
    }

    /// Asks the row of `target` to open its field. A request that no row
    /// takes in `wait` seconds goes, so that no field opens late (issue
    /// 1472), and `onDrop` runs.
    func requestRename(
        _ target: SidebarRenameTarget,
        wait: TimeInterval = renameWait,
        onDrop: @escaping () -> Void = {}
    ) {
        renameRequest = target
        keysHeldUntil = Date().addingTimeInterval(wait)
        requestTimeout?.cancel()
        requestTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self, renameRequest != nil else { return }
            renameRequest = nil
            onDrop()
        }
    }

    func beginRename(
        _ target: SidebarRenameTarget,
        text: String,
        originalCustomTitle: String? = nil,
        commit: (() -> Void)? = nil
    ) {
        // A second rename keeps the text of the first, as a click away does.
        commitOpenRename?()
        commitOpenRename = commit
        renameRequest = nil
        requestTimeout?.cancel()
        renameID += 1
        renameFieldHasFocus = false
        renameTarget = target
        renameText = text
        self.originalCustomTitle = originalCustomTitle
        // A rename opened by double-clicking an inactive row also switches to
        // it, and the pane that becomes focused asks for first responder on a
        // retry loop that can outlive this gesture. See the flag's own notes.
        FocusRestoration.isEditingInlineName = true
    }

    /// A new field, also one that a rebuild of the rows makes for the same
    /// rename.
    func renameFieldAppeared() {
        renameFieldHasFocus = false
    }

    func renameFieldTookFocus() {
        renameFieldHasFocus = true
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
