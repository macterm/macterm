import AppKit
import SwiftUI

/// The colors of the terminal and the tint of the window frame, from the
/// theme. The frame is the title bar, the sidebar background, the
/// strip around the panes and the split lines. With adaptive background on,
/// the tint follows a program's own background. `colorScheme` gives the light
/// or dark look of the window, from `window-theme`, never from the tint.
/// App UI that is drawn in the frame (text, rows, buttons, panels, icons)
/// never reads this type: it uses system colors and materials (root
/// `AGENTS.md`, UI principles).
enum MactermTheme {
    @MainActor
    static var bg: Color { Color(nsColor: nsBg) }
    @MainActor
    static var nsBg: NSColor { GhosttyApp.shared.effectiveBackgroundColor }
    /// The configured theme background, never the transient adaptive tint.
    /// Window chrome that is not the window the tint was sampled from has to
    /// use this: the tint belongs to one window's terminal, and painting it
    /// onto another (the quick terminal panel) shows a foreign color until the
    /// next sample takes it away again.
    @MainActor
    static var nsConfiguredBg: NSColor { GhosttyApp.shared.backgroundColor }
    /// `window`'s own background: its adaptive tint if it has one, else the
    /// configured theme. Window chrome must use this rather than `nsBg`, or
    /// one window paints another window's terminal colour (#345).
    @MainActor
    static func nsBg(for window: NSWindow?) -> NSColor {
        GhosttyApp.shared.effectiveBackgroundColor(for: window)
    }

    @MainActor
    static var border: Color { Color(nsColor: nsBorder) }
    @MainActor
    static var nsBorder: NSColor { nsFg.withAlphaComponent(0.12) }

    @MainActor
    static var nsFg: NSColor {
        let preferred = GhosttyApp.shared.foregroundColor
        guard preferred.contrastRatio(with: nsBg) < 4.5 else { return preferred }
        return nsBg.contrastingMonochromeColor
    }

    /// Scrollbar search-tick colors (NSColor: drawn by an AppKit overlay),
    /// mirroring the renderer's search highlight backgrounds
    /// (`search-background` / `search-selected-background`) so the ticks read
    /// as the same yellow/orange as the highlighted text in the terminal.
    @MainActor
    static var nsSearchTick: NSColor {
        nsColor(SearchHighlightColors.matchBackground(inThemeText: GhosttyApp.shared.themeColorLines))
    }

    @MainActor
    static var nsSearchTickSelected: NSColor {
        nsColor(SearchHighlightColors.selectedBackground(inThemeText: GhosttyApp.shared.themeColorLines))
    }

    @MainActor
    private static func nsColor(_ rgb: SearchHighlightColors.RGB) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb.r) / 255, green: CGFloat(rgb.g) / 255, blue: CGFloat(rgb.b) / 255, alpha: 1)
            .withNumbers(in: GhosttyApp.shared.programColorSpace)
    }

    /// The translucent overlay that dims an unfocused split pane, honoring the
    /// loaded `unfocused-split-opacity` (a setting) and `unfocused-split-fill` with
    /// Ghostty.app's exact semantics. The fill defaults to the background of
    /// the pane: that of the program in it (`PaneSurface.programBackgroundColor`),
    /// else the theme's. So the pane fades toward its background — which reads
    /// correctly on light themes too, where dimming toward black would not.
    @MainActor
    static func dimOverlay(programBackground: CGColor? = nil) -> Color {
        let app = GhosttyApp.shared
        let fill = app.unfocusedSplitFill(over: programBackground.flatMap { NSColor(cgColor: $0) })
        return Color(nsColor: fill.withAlphaComponent(app.unfocusedSplitDimOpacity))
    }

    /// Scene-level light/dark scheme: `GhosttyApp.windowScheme`, from the
    /// user's `window-theme`, the `set_window_theme` override and the
    /// background of the configured theme. It never
    /// follows the adaptive tint. `.preferredColorScheme` applies to every
    /// scene, also the Settings window. A scheme that flaps at runtime
    /// breaks SwiftUI's window management: the closed Settings window opens
    /// again on app activation, and the WindowGroup window loses the cached
    /// identity that gates every hotkey. A config reload, a system switch
    /// and the action change it one time each. In-window chrome adapts
    /// through `nsBg`/`nsFg`, which are window-scoped.
    @MainActor
    static var colorScheme: ColorScheme {
        GhosttyApp.shared.windowScheme == .dark ? .dark : .light
    }

    /// `colorScheme` as an AppKit appearance, for a window that SwiftUI
    /// does not show and so does not get `.preferredColorScheme`
    /// (`SurfaceIncubator`). A view in that window resolves the system
    /// colors as a view in a main window does.
    @MainActor
    static var appearance: NSAppearance? {
        NSAppearance(named: GhosttyApp.shared.windowScheme == .dark ? .darkAqua : .aqua)
    }
}
