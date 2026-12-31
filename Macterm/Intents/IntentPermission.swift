import AppKit
import os

private let logger = Logger(subsystem: appBundleID, category: "IntentPermission")

/// Whether Shortcuts, Spotlight and the `shortcuts` CLI may drive this app
/// through its App Intents: the first intent of a launch asks (design 022,
/// ghostty's `macos-shortcuts = ask`). Apart from `IntentPermissionGate`, so
/// that it can be tested without an alert.
enum IntentPermission {
    enum Decision: Equatable {
        /// Run the intent.
        case allow
        /// Fail the intent.
        case deny
        /// Put the alert up, then remember the answer.
        case ask
    }

    /// `recorded` is the answer already given this launch, if any.
    ///
    /// A harness run never asks: nobody is at the keyboard, so a modal alert
    /// would block the launch run loop.
    static func decide(recorded: Bool?, isHarnessRun: Bool) -> Decision {
        if let recorded { return recorded ? .allow : .deny }
        return isHarnessRun ? .allow : .ask
    }
}

/// The effectful half: puts the alert up and remembers the answer for the rest
/// of the launch.
///
/// The grant is deliberately per-run and in memory: a stored answer would make
/// a single "Allow" a grant for every future launch.
@MainActor
final class IntentPermissionGate {
    static let shared = IntentPermissionGate()

    /// The answer given this launch, nil until the first ask.
    private var recorded: Bool?

    /// Injectable so tests drive the policy without AppKit. Returns whether the
    /// user allowed it.
    var presentAlert: @MainActor () -> Bool = IntentPermissionGate.runModalAlert

    private init() {}

    /// Throws `MactermIntentError.accessDenied` unless the intent may run.
    func authorize() throws {
        switch IntentPermission.decide(recorded: recorded, isHarnessRun: BenchmarkControl.isEnabled) {
        case .allow:
            return
        case .deny:
            logger.info("intent refused: the user did not allow it in this launch")
            throw MactermIntentError.accessDenied
        case .ask:
            let allowed = presentAlert()
            recorded = allowed
            logger.info("intent permission asked: allowed=\(allowed, privacy: .public)")
            if !allowed { throw MactermIntentError.accessDenied }
        }
    }

    /// Forget the recorded answer and the injected seam — tests only;
    /// production records once per process and never clears.
    func resetForTesting() {
        recorded = nil
        presentAlert = IntentPermissionGate.runModalAlert
    }

    private static func runModalAlert() -> Bool {
        // The intent runs on the main actor, so this is a plain modal — the
        // same shape as `QuitConfirmation.runModal`.
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = String(localized: "Allow Shortcuts to control \(appDisplayName)?")
        alert.informativeText = String(localized: """
        A shortcut wants to run an action in \(appDisplayName). \
        It can create projects and tabs. It can also type into your terminals.
        """)
        alert.alertStyle = .warning
        alert.addButton(withTitle: String(localized: "Allow", comment: "Button of a permission alert"))
        alert.addButton(withTitle: String(localized: "Don't Allow", comment: "Button of the Shortcuts permission alert"))
        return alert.runModal() == .alertFirstButtonReturn
    }
}
