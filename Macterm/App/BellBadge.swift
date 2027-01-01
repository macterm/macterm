import AppKit

/// The Dock badge: how many tabs have a bell that the user did not see. It
/// is always on (Ethan, issue 1575), as ghostty's `bell-features = attention`.
///
/// Ghostty.app badges its Dock tile with the number of WINDOWS holding an
/// unacknowledged bell; Macterm's unit is the TAB, because tabs live in a
/// sidebar rather than in windows and a tab is what the user goes and looks
/// at. The derivation is pure — tab bell states in, a label out — and `apply` is the one place the AppKit write happens.
/// `AppState.syncDockBadge` glues the two together.
enum BellBadge {
    /// Ghostty's cap: past this the label reads `99+`.
    static let cap = 99

    /// How many of `tabs` carry an unacknowledged bell. A tab counts once no
    /// matter how many of its panes rang.
    @MainActor
    static func tabCount(_ tabs: some Sequence<TerminalTab>) -> Int {
        tabs.reduce(0) { $0 + ($1.hasUnseenBell ? 1 : 0) }
    }

    /// The badge text for `bellTabCount` ringing tabs: nil, no badge, when
    /// nothing rang.
    static func label(bellTabCount: Int) -> String? {
        guard bellTabCount > 0 else { return nil }
        return bellTabCount > cap ? "\(cap)+" : String(bellTabCount)
    }

    /// The single AppKit write. `NSApp` is nil while the SwiftUI `App` struct
    /// is being built, and a badge before the Dock tile exists is meaningless.
    @MainActor
    static func apply(_ label: String?) {
        guard let app = NSApp else { return }
        app.dockTile.badgeLabel = label
        app.dockTile.display()
    }
}
