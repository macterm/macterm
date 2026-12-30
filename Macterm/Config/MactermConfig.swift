import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "MactermConfig")

/// Generates the ghostty config that Macterm gives libghostty. Macterm reads
/// no config file of Ghostty: the settings of `settings.yaml` are the only
/// ones that a user can change (design 022).
///
/// `GhosttyApp.loadConfig` loads the files in this order:
///   defaults → overrides
/// The defaults have the keys with one fixed value, where it is not
/// ghostty's default. The overrides have the settings and the keys that
/// Macterm itself needs. A hermetic run can load a file of the harness
/// between the two (`harnessConfigPath`).
///
/// `@Observable` isn't applied: all stored state is `let` (nothing to observe),
/// and no view tracks this type. `@MainActor` isolation is kept for the singleton.
@MainActor
final class MactermConfig {
    static let shared = MactermConfig()

    let defaultsURL: URL
    let overridesURL: URL
    /// The last layer of the config of a remote pane whose connection is
    /// lost (`disabledCursorBody`).
    let disabledCursorURL: URL
    /// The last layer of the config that reads one side of a
    /// `theme = light:X,dark:Y` pair (`ThemeResolver.sideLayer`).
    let themeSideURL: URL

    private init() {
        let dir = FileStorage.appSupportDirectory()
        defaultsURL = dir.appendingPathComponent("macterm-defaults.conf")
        overridesURL = dir.appendingPathComponent("macterm-overrides.conf")
        disabledCursorURL = dir.appendingPathComponent("macterm-disabled-cursor.conf")
        themeSideURL = dir.appendingPathComponent("macterm-theme-side.conf")
        regenerate()
    }

    /// True under unit tests and the benchmark and e2e harnesses. The Ghostty
    /// config is not moved then (`GhosttyMoveRun`), so a run is the same on
    /// any Mac. To see the move live, use a throwaway `HOME` with
    /// `MACTERM_BENCHMARK_DATA_DIR` and no `MACTERM_BENCHMARK`.
    static var isHermetic: Bool {
        Preferences.isTestRun || BenchmarkControl.isEnabled
    }

    /// A config file of the harness (`MACTERM_BENCHMARK_CONFIG`), so that a
    /// test can change a key with a fixed value. In a hermetic run only.
    static var harnessConfigPath: String? {
        isHermetic ? BenchmarkControl.configPath : nil
    }

    var defaultsPath: String { defaultsURL.path }
    var overridesPath: String { overridesURL.path }

    /// The cursor of a lost remote pane says that the pane takes no input:
    /// a faint cursor that does not blink, in the user's own cursor color
    /// and style. It differs from the hollow block of an unfocused pane.
    /// libghostty applies `cursor-opacity` to a focused surface only, and the
    /// fork's smooth cursor draws its own rect at full opacity, so this layer
    /// turns the smooth cursor and its trail off.
    static let disabledCursorBody = """
    cursor-opacity = 0.3
    cursor-style-blink = false
    smooth-cursor = false
    cursor-trail = false

    """

    /// Rewrite the config files. Cheap and idempotent; safe to call on launch
    /// and at each change of a setting. `GhosttyApp.loadConfig` calls this
    /// before every load, so that a changed theme file applies too.
    func regenerate() {
        write(Data(Self.defaultsBody.utf8), to: defaultsURL)
        write(Data(Self.disabledCursorBody.utf8), to: disabledCursorURL)

        let body = Self.overridesBody(
            windowOpacity: Preferences.shared.windowOpacity,
            shimDirectory: Self.sshShimDirectory,
            animations: .init(
                smoothScrolling: Preferences.shared.smoothScrolling,
                smoothScrollRows: Preferences.shared.snapScrollToRow,
                smoothCursor: Preferences.shared.smoothCursor,
                cursorMorph: Preferences.shared.cursorMorph,
                trail: Preferences.shared.cursorTrail
            ),
            terminal: Preferences.shared.terminalSettings.onThisMac().withThemeFiles(TerminalThemeFiles.shared),
            behavior: Preferences.shared.terminalBehavior,
            confirmCloseSurface: BenchmarkControl.confirmCloseSurface ?? Preferences.shared.confirmCloseSurface
        )
        write(Data(body.utf8), to: overridesURL)
    }

    /// The Settings → Animations toggles that are ghostty-side switches the
    /// overrides file flips, each a fork key the renderer reads. Smooth
    /// scrolling and its snap to whole row ship on; the two cursor effects are
    /// opt-in, so a user who never opens the pane gets the plain cursor
    /// behavior.
    ///
    /// - Smooth scrolling is `smooth-scroll`: libghostty already accumulates
    ///   precise trackpad deltas in pixels, and with the key on it renders
    ///   the sub-row remainder. Macterm forwards every wheel event untouched
    ///   (#393), so the gate must live on that side.
    /// - Snap to whole row is `smooth-scroll-rows`, a mode of the same key:
    ///   input commits whole rows as it does without smooth scrolling, and
    ///   each row the viewport moves eases into place on the curve `less`'s
    ///   region scrolls use, so the viewport never rests between rows. The
    ///   renderer owns the motion; written only under `smooth-scroll`, which
    ///   it modifies.
    /// - Smooth cursor is `smooth-cursor`: the renderer's own cell shaders
    ///   draw the focused cursor at an eased rectangle and color the text
    ///   under it by coverage, so a glyph the cursor is halfway across is
    ///   two-toned. It replaced a custom shader that could only move a block
    ///   over an already-composited frame (the destination glyph was
    ///   cursor-colored from the first frame, and a partly covered cell's
    ///   own background was lost), and the `cursor-opacity = 0` override
    ///   that shader needed.
    /// - Morph cursor while moving is `cursor-morph`, a mode of
    ///   `smooth-cursor`: the gliding block cursor is a comet, longer when
    ///   it is faster, and lands as a block. Written only under
    ///   `smooth-cursor`, which it modifies.
    /// - Cursor trail is `cursor-trail`: the streak behind the same motion,
    ///   drawn by the background shader under the text. It replaced a
    ///   bundled custom shader, which cost a full re-render of every frame
    ///   at the display's refresh for as long as it was loaded (libghostty
    ///   animates any custom shader continuously while focused) and could
    ///   only read the cursor's cell, not where the glide had drawn it.
    struct Animations: Equatable {
        var smoothScrolling = false
        var smoothScrollRows = false
        var smoothCursor = false
        var cursorMorph = false
        var trail = false

        static let none = Animations()

        var overrideLines: [String] {
            var lines: [String] = []
            if smoothScrolling {
                lines.append("smooth-scroll = true")
                if smoothScrollRows {
                    lines.append("smooth-scroll-rows = true")
                }
            }
            if smoothCursor {
                lines.append("smooth-cursor = true")
                if cursorMorph {
                    lines.append("cursor-morph = true")
                }
            }
            if trail {
                lines.append("cursor-trail = true")
            }
            return lines
        }
    }

    /// The first config layer, `macterm-defaults.conf`: the keys that have
    /// one fixed value which is not ghostty's default (design 022, "Ghostty
    /// keys"). A key at ghostty's default needs no line. The keys of the
    /// settings are in the overrides.
    ///
    /// - The password bubble marks a password prompt, so the lock badge of
    ///   `macos-secure-input-indication` does not draw over the pane. Secure
    ///   input itself stays on.
    /// - `background-opacity-cells`: a program's painted backgrounds follow
    ///   the window opacity, so a translucent window stays translucent.
    /// - `desktop-notifications` is ghostty's default. It is here with the
    ///   other notification keys.
    /// - The flags of `notify-on-command-finish-action` start from ghostty's
    ///   defaults, which have `bell` on, so the line has `no-bell`.
    /// - The scrollback has a limit, because a program that prints without
    ///   pause otherwise fills the memory until macOS kills the app.
    static let defaultsBody = """
    macos-secure-input-indication = false
    background-opacity-cells = true
    desktop-notifications = true
    notify-on-command-finish = unfocused
    notify-on-command-finish-action = no-bell,notify
    scrollback-limit-bytes = 500000000
    clipboard-paste-protection = false

    """

    /// The full text of `macterm-overrides.conf`. Pure — live inputs are
    /// passed in — so the wire contract with libghostty (most importantly the
    /// fork's `background-default-transparent` key) is unit-testable without
    /// touching disk.
    static func overridesBody(
        windowOpacity: Double,
        shimDirectory: String,
        animations: Animations = .none,
        terminal: TerminalSettings = .defaults,
        behavior: TerminalBehavior = .defaults,
        confirmCloseSurface: ConfirmCloseSurface = .false
    ) -> String {
        var overrides = [
            // Macterm composites window translucency at the AppKit level —
            // ghostty must not paint the default background or we'd double-
            // tint. See WindowAppearance.swift. This fork key skips exactly
            // that paint (the same renderer mechanism ghostty's own macOS
            // glass styles use) while leaving `background-opacity`
            // meaningful for everything else.
            "background-default-transparent = true",
            // The real window opacity, so `background-opacity-cells` works as
            // ghostty documents it: TUI-painted cell backgrounds become translucent at the window
            // opacity. Before the fork key existed this was pinned to 0 —
            // which that flag multiplies into every painted cell, turning
            // them invisible instead of translucent. Kept current by the
            // debounced reload in `Preferences.windowOpacity`.
            "background-opacity = \(windowOpacity)",
            // We call CGSSetWindowBackgroundBlurRadius ourselves; ghostty's
            // own blur would compose on top of it.
            "background-blur = 0",
        ]

        // The shell-integration `ssh` wrapper (the `ssh-env`/`ssh-terminfo`
        // features) execs `"$GHOSTTY_BIN_DIR/ghostty" +ssh` — an action
        // Macterm serves natively via the bundled `ghostty` shim, which
        // relays to `macterm ssh` (see SSHWrapper). Point GHOSTTY_BIN_DIR at
        // the shim's directory so those features work with no Ghostty.app
        // installed; libghostty would otherwise auto-populate it with the
        // host executable's directory (Contents/MacOS), where no `ghostty`
        // exists.
        overrides.append("env = GHOSTTY_BIN_DIR=\(shimDirectory)")

        // `path` is off: its sole effect is putting GHOSTTY_BIN_DIR on PATH,
        // and the shim answers nothing but `+ssh` — exposing it as a bare
        // `ghostty` would impersonate the real CLI. `cursor` belongs to the
        // cursor shape setting (`TerminalBehavior.shellCursorFlag`). Each
        // other flag has ghostty's default.
        overrides.append("shell-integration-features = no-path,\(behavior.shellCursorFlag)")

        overrides.append(contentsOf: animations.overrideLines)
        overrides.append("confirm-close-surface = \(confirmCloseSurface.rawValue)")
        overrides.append(contentsOf: terminal.overrideLines)
        overrides.append(contentsOf: behavior.overrideLines)

        return overrides.joined(separator: "\n") + "\n"
    }

    /// Write a wrapper-config file, logging on failure. These writes are
    /// behavior-changing — a failed overrides write silently breaks the
    /// translucency contract (`background-default-transparent` never lands,
    /// causing double-tinting) — so a swallowed `try?` would leave zero
    /// diagnostics.
    private func write(_ data: Data, to url: URL) {
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            logger.error("failed to write \(url.lastPathComponent, privacy: .public): \(error, privacy: .public)")
        }
    }

    /// The bundle directory holding the `ghostty` shim that serves the
    /// shell-integration ssh wrapper (`scripts/ghostty-shim.sh`, installed by
    /// the "Bundle helpers" post-build step, which fails the build if it
    /// cannot copy it).
    /// Its own directory, NOT `Resources/bin` or `Contents/MacOS`, because
    /// both of those land on pane PATHs and a `ghostty` that only answers
    /// `+ssh` must never be reachable by name.
    static var sshShimDirectory: String {
        (Bundle.main.resourceURL ?? Bundle.main.bundleURL)
            .appendingPathComponent("ssh-bridge", isDirectory: true).path
    }
}
