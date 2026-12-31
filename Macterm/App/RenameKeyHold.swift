import AppKit

/// Keeps what the user types between a rename request and its field, and
/// gives it to the field (UI review 1489). The field comes some frames after
/// the request, and the first letters of a name must not get lost.
///
/// It keeps the events, not their characters: the field gets each one as a
/// new key press, so an input method composes, and Return and Escape end the
/// rename. A chord with Command is not kept.
@MainActor
final class RenameKeyHold: KeyResponder {
    private struct Hold {
        weak var window: NSWindow?
        weak var sidebar: SidebarPresentationState?
        let target: SidebarRenameTarget
        /// The field that had the keys at the request (another rename, a find
        /// bar). It does not get what the user types for this one.
        weak var otherField: AnyObject?
        var events: [NSEvent] = []

        /// The request waits for its row, or its row is open.
        @MainActor var isWaiting: Bool {
            sidebar?.renameRequest == target || sidebar?.isRenaming(target) == true
        }

        /// The field is the first responder, and SwiftUI knows it. The first fact
        /// alone is too early (`SidebarPresentationState.renameFieldHasFocus`).
        /// While the request waits, the open field of the same row is that of
        /// the rename before.
        @MainActor var fieldHasKeys: Bool {
            guard let sidebar, sidebar.renameRequest != target, sidebar.isRenaming(target), sidebar.renameFieldHasFocus,
                  let field = RenameKeyHold.field(in: window)
            else { return false }
            return field !== otherField
        }
    }

    private static let checkInterval: TimeInterval = 0.01

    /// The router that has this responder.
    weak var router: KeyRouter?
    private var hold: Hold?
    private var check: Task<Void, Never>?

    /// Keeps the keys of `window` from now until the field of `target` has
    /// them. It drops them when no field takes them in `wait` seconds. The
    /// limit counts checks, not the clock: the first text field of the app
    /// can stop the main thread for more than a second, and that time must
    /// not use up the limit.
    /// Call it before the request, in the same turn or the turn before. A
    /// second call for the same row keeps the keys of the first.
    func begin(
        _ target: SidebarRenameTarget,
        of sidebar: SidebarPresentationState,
        in window: NSWindow,
        wait: TimeInterval = SidebarPresentationState.renameWait
    ) {
        check?.cancel()
        let otherField = sidebar.isRenaming(target) ? nil : Self.field(in: window)
        let events = hold?.window === window && hold?.target == target ? hold?.events ?? [] : []
        hold = Hold(window: window, sidebar: sidebar, target: target, otherField: otherField, events: events)
        let checks = Int(wait / Self.checkInterval)
        check = Task { [weak self] in
            for _ in 0 ..< checks {
                try? await Task.sleep(for: .seconds(Self.checkInterval))
                guard !Task.isCancelled, let self, let hold = self.hold, hold.isWaiting else { break }
                if hold.fieldHasKeys { return giveKeys() }
            }
            if !Task.isCancelled { self?.hold = nil }
        }
    }

    /// A rename waits for its field, or the field is open.
    var isHolding: Bool { hold?.isWaiting == true }

    func handle(_ event: NSEvent) -> KeyDisposition {
        // The window became key at the request, so an event can still name
        // the window that was key before.
        guard let window = hold?.window, event.window === window || NSApp.keyWindow === window,
              !event.modifierFlags.contains(.command)
        else { return .passThrough }
        hold?.events.append(event)
        return .handled
    }

    /// Sends the kept events again, in their order, to the other responders
    /// and then to the window. Return and Escape end the
    /// rename, and what the user typed after them goes: a pane must not get it.
    private func giveKeys() {
        guard let hold, let window = hold.window else { return }
        self.hold = nil
        for event in hold.events {
            guard hold.fieldHasKeys else { return }
            if router?.dispatch(event) != true { window.sendEvent(event) }
        }
    }

    /// The text field that has the keys of `window`.
    private static func field(in window: NSWindow?) -> AnyObject? {
        guard let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor else { return nil }
        return editor.delegate
    }
}
