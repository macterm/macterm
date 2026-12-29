import AppKit

/// When a card of the project screen may run (design 017 §3, design 021 §3):
/// Macterm is the active app and the card's window is on screen. A window
/// that is minimized, on another space or covered runs nothing.
///
/// One rule for every card on a screen: the extension cards
/// (`ExtensionCardSchedule`) and the cards of the system samplers both ask it.
/// Do not write a second copy of it. The one use with no gate keeps the charts
/// of the placed system cards going (`SystemSamplers.follow`).
@MainActor
enum CardRunGate {
    static func isOpen(_ window: NSWindow?) -> Bool {
        guard NSApp.isActive, let window else { return false }
        return window.occlusionState.contains(.visible)
    }

    /// The notifications after which a closed gate can be open. A sampler
    /// with every gate closed waits for one of them, with no timer. A gate
    /// that closes needs no notification: the next sample sees it.
    static let openingNotifications: [Notification.Name] = [
        NSApplication.didBecomeActiveNotification,
        NSWindow.didChangeOcclusionStateNotification,
    ]
}
