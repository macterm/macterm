import AppKit
import Foundation
import GhosttyKit
import os

private let logger = Logger(subsystem: appBundleID, category: "GhosttyApp")

/// Manages the libghostty application lifecycle: init, config, tick loop, color queries.
@MainActor @Observable
final class GhosttyApp {
    static let shared = GhosttyApp()

    /// libghostty's version string (`1.3.2-main+b368389`), the value it sets
    /// as `TERM_PROGRAM_VERSION` in a local pane. A build constant, so
    /// `ghostty_info` needs no `ghostty_init` first, and no actor either, so
    /// `HostCommands`'s constants can read it. nil if it comes back empty.
    nonisolated static let version: String? = {
        let info = ghostty_info()
        guard info.version_len > 0 else { return nil }
        let bytes = UnsafeRawBufferPointer(start: info.version, count: Int(info.version_len))
        return String(decoding: bytes, as: UTF8.self)
    }()

    @ObservationIgnored
    private(set) var app: ghostty_app_t?
    private(set) var config: ghostty_config_t?
    /// `config` with the disabled cursor last (`MactermConfig.
    /// disabledCursorBody`), for a remote pane whose connection is lost.
    /// Built with `config`, from the same files.
    private var disabledCursorConfig: ghostty_config_t?
    private(set) var configVersion = 0
    @ObservationIgnored
    private var tickTimer: Timer?
    /// The one callbacks object, nonisolated: libghostty calls the runtime
    /// callbacks from its own threads, so the closures that name it are
    /// built off the main actor (`makeRuntimeConfig`).
    @ObservationIgnored
    nonisolated static let sharedCallbacks = GhosttyCallbacks()
    private let callbacks = GhosttyApp.sharedCallbacks
    @ObservationIgnored
    private var resourcesDir: String?
    @ObservationIgnored
    private var appearanceObserver: NSKeyValueObservation?
    @ObservationIgnored
    private var systemAppearanceObserver: (any NSObjectProtocol)?
    /// The OS-level light/dark scheme. Split resolution must key off this —
    /// never an `effectiveAppearance`, which our own `.preferredColorScheme`
    /// pins, latching the theme after one system switch (issue #144).
    private(set) var systemScheme: ThemeResolver.Scheme = .light
    /// Chrome colors as libghostty resolved them for a live surface — the
    /// active `theme = light:X,dark:Y` side already applied. Populated from
    /// `GHOSTTY_ACTION_CONFIG_CHANGE` (see `adoptResolvedColors`) and preferred
    /// over the app-global config getters, which always collapse a split to its
    /// light side. Nil until the first surface reports its config. A test that
    /// adopts a theme puts the value back here. It is observed, because a
    /// view that draws a color from it must draw again when the side changes.
    var resolvedColors: ResolvedColors?
    /// Opt-in window-wide background inferred from a lone visible terminal
    /// pane. Split-pane colors stay local to their panes, so nil also means
    /// window chrome continues to use the configured Ghostty theme.
    /// The adaptive TUI tint, PER WINDOW (#345).
    ///
    /// Was a single app-wide value. With one window that was the same thing;
    /// with several it meant every window wore whatever the focused one's
    /// terminal had painted — and swapped colour again as focus moved. The
    /// tint belongs to the window it was sampled from, which is the same rule
    /// `MactermTheme.nsConfiguredBg` already encodes for the quick terminal.
    ///
    /// A window keeps its last sampled colour while it is in the background
    /// (sampling only ever follows the key window), so losing focus does not
    /// strip a window's tint.
    private var adaptiveBackgrounds: [WindowTint] = []

    private struct WindowTint {
        weak var window: NSWindow?
        var color: NSColor
    }

    /// The tint of whichever window is currently key, for the few consumers
    /// that are not painting a specific window (a drag proxy, the split lines).
    /// Never for a pane preview (`PanePreviewCapture.background(of:)`).
    private(set) var adaptiveBackgroundColor: NSColor?
    /// The sides that `splitSides` read, until a reload clears them: they
    /// build three whole configs, and `MactermTheme` fans one SwiftUI render
    /// into a dozen color reads. The outer nil is "not read yet".
    @ObservationIgnored
    private var splitSidesCache: SplitSides??

    private struct SplitSides {
        var light: ResolvedColors
        var dark: ResolvedColors?
        /// The user's `window-theme`, before libghostty turns `auto` into
        /// `system` for the split.
        var windowTheme: WindowTheme
    }

    private init() {
        // ghostty_init captures `environ` as a pointer+length slice for the
        // life of the process (surface spawns read it; no C API re-syncs it).
        // Any setenv/unsetenv after that capture leaves the slice dangling —
        // observed as a startup crash in the spawn path. App-level env
        // mutation lives in EnvironmentSetup, which must already have run;
        // resolveResources() below also setenvs, deliberately before the
        // ghostty_init call on this same path.
        precondition(
            EnvironmentSetup.didRun,
            "EnvironmentSetup.runOnce() must precede ghostty_init — environ is captured here"
        )
        systemScheme = Self.readSystemScheme()
        resolveResources()
        guard ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == GHOSTTY_SUCCESS else {
            logger.error("ghostty_init failed")
            return
        }
        // ghostty_init just ran `setlocale(LC_ALL, "")` on this process. A
        // comma-decimal LC_NUMERIC crashes macOS 27's SwiftUI toolbar at
        // launch (#370) — see ProcessLocale for the full account. Must run
        // before the first window can build its toolbar, i.e. here.
        let numericLocale = ProcessLocale.pinNumericToC()
        logger.info("LC_NUMERIC pinned to C (libghostty had set \(numericLocale, privacy: .public))")
        copyTerminalSettingsOnce()
        let loaded = loadConfig()
        disabledCursorConfig = loaded.disabledCursor
        guard let cfg = loaded.config else {
            logger.error("ghostty_config_new failed")
            return
        }

        var rt = Self.makeRuntimeConfig()

        guard let createdApp = ghostty_app_new(&rt, cfg) else {
            logger.error("ghostty_app_new failed")
            ghostty_config_free(cfg)
            return
        }
        app = createdApp
        config = cfg
        AdaptiveIconController.shared.start()

        // Ticking is event-driven: libghostty's `wakeup_cb` fires whenever the
        // core needs `ghostty_app_tick` (GhosttyCallbacks.wakeup schedules it
        // on the main queue) — the same model as upstream Ghostty.app. A slow
        // 1s timer remains as a safety net so a missed wakeup degrades to one
        // extra tick per second instead of a wedged UI; it replaces a 120Hz
        // timer that burned 120 wakeups/sec even while the app was hidden.
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer

        // React to system light/dark switches. Two triggers: the KVO goes
        // silent once our own preferredColorScheme pins the app's appearance
        // (issue #144); the distributed notification always fires.
        //
        // Deferred off the init stack: observing `NSApp.effectiveAppearance`
        // can re-enter `GhosttyApp.shared` mid-init, deadlocking its
        // dispatch_once.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            appearanceObserver = NSApp.observe(\.effectiveAppearance, options: [.new]) { _, _ in
                MainActor.assumeIsolated { GhosttyApp.shared.systemAppearanceMayHaveChanged() }
            }
            systemAppearanceObserver = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
                object: nil,
                queue: .main
            ) { _ in
                MainActor.assumeIsolated { GhosttyApp.shared.systemAppearanceMayHaveChanged() }
            }
        }
    }

    /// Re-resolve everything appearance-derived against the new system scheme.
    /// Deduped — an ordinary (unpinned) switch fires both observers.
    private func systemAppearanceMayHaveChanged() {
        let scheme = Self.readSystemScheme()
        guard scheme != systemScheme else { return }
        let oldScheme = terminalScheme
        systemScheme = scheme
        logger.info("system appearance changed: \(scheme == .dark ? "dark" : "light", privacy: .public)")
        appearanceDidChange(schemeChanged: terminalScheme != oldScheme)
    }

    // MARK: - Window theme (`window-theme`, `set_window_theme`)

    /// The session override from the `set_window_theme` action. In memory
    /// only, so it survives a config reload and ends at quit, as in
    /// Ghostty.app.
    private(set) var windowThemeOverride: WindowTheme.Override?

    /// The user's `window-theme`, off the loaded config.
    var windowTheme: WindowTheme {
        WindowTheme.resolve(configValue: read(WindowTheme.key))
    }

    /// The light or dark look of the windows (`MactermTheme.colorScheme`).
    /// It is `terminalScheme`, except for a split with two different sides
    /// and no `window-theme` of the user. libghostty gives `system` there,
    /// but a side can have a background of the other kind (a light theme as
    /// the dark side). The window then follows the background of the side in
    /// use, as for a theme with one side. A side whose colors cannot be read
    /// keeps `terminalScheme`.
    var windowScheme: ThemeResolver.Scheme {
        windowScheme(forSystem: systemScheme)
    }

    /// The look of the windows if the system were on `system`.
    func windowScheme(forSystem system: ThemeResolver.Scheme) -> ThemeResolver.Scheme {
        let side = terminalScheme(forSystem: system)
        guard let configured = splitSides?.windowTheme, let background = splitThemeColors(side)?.background else {
            return side
        }
        return WindowTheme.scheme(
            configured: configured,
            override: windowThemeOverride,
            system: system,
            backgroundIsLight: nsColor(background).prefersDarkForeground
        )
    }

    /// The scheme that each surface gets, which picks the side of a
    /// `theme = light:X,dark:Y` split and which programs read. Ghostty.app
    /// sets `NSApp.appearance` from the same rule and gives the surfaces its
    /// effective appearance. See `WindowTheme`. It never follows the
    /// background of a split: a light theme as the dark side would then
    /// pick the light side.
    ///
    /// `auto` reads the background off the app config, never
    /// `backgroundColor`: its theme-file fallback reads this scheme. For a
    /// split with two different sides libghostty turns `auto` into `system`,
    /// so the app config holds `auto` only for a theme with one side.
    var terminalScheme: ThemeResolver.Scheme {
        terminalScheme(forSystem: systemScheme)
    }

    /// The scheme of the surfaces if the system were on `system`, with the
    /// keys and the override of now.
    func terminalScheme(forSystem system: ThemeResolver.Scheme) -> ThemeResolver.Scheme {
        WindowTheme.scheme(
            configured: windowTheme,
            override: windowThemeOverride,
            system: system,
            backgroundIsLight: (read(Keys.background) ?? Self.fallbackBackground).prefersDarkForeground
        )
    }

    /// Apply `set_window_theme`. A nil override (`config`) goes back to the
    /// key.
    func setWindowThemeOverride(_ override: WindowTheme.Override?) {
        guard override != windowThemeOverride else { return }
        let oldScheme = terminalScheme
        windowThemeOverride = override
        logger.info("window theme override: \(String(describing: override), privacy: .public)")
        appearanceDidChange(schemeChanged: terminalScheme != oldScheme)
    }

    /// Re-derive the chrome after the system scheme, the override or the key
    /// changed.
    private func appearanceDidChange(schemeChanged: Bool) {
        if schemeChanged {
            resyncSurfaceScheme()
        }
        configVersion += 1
        NotificationCenter.default.post(name: .mactermConfigDidChange, object: nil)
    }

    /// Push a new scheme to every surface.
    private func resyncSurfaceScheme() {
        // A window held by preferredColorScheme never delivers
        // viewDidChangeEffectiveAppearance — push the scheme to surfaces
        // directly; each push re-emits CONFIG_CHANGE with the new side.
        for view in GhosttyTerminalNSView.allLiveViews() {
            view.syncColorScheme()
        }
        for view in PreviewSurfaceView.allLiveViews() {
            view.syncColorScheme()
        }
        // Stale until those re-emits land (and no surface may be alive to
        // emit) — fall back to the theme file meanwhile.
        resolvedColors = nil
    }

    /// Inputs for `ThemeResolver.systemScheme` (the tested decision logic).
    /// CFPreferences because `AppleInterfaceStyle` is OS global-domain state,
    /// not app state.
    private static func readSystemScheme() -> ThemeResolver.Scheme {
        let style = CFPreferencesCopyAppValue(
            "AppleInterfaceStyle" as CFString,
            kCFPreferencesAnyApplication
        ) as? String
        return ThemeResolver.systemScheme(
            appHasAppearanceOverride: NSApp.appearance != nil,
            effectiveAppearanceIsDark: NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua,
            globalInterfaceStyle: style
        )
    }

    func tick() {
        guard let app else { return }
        ghostty_app_tick(app)
    }

    /// Set app focus for non-global keybinds. Surface focus controls cursor
    /// blinking and animations and must be sent separately.
    func setAppFocus(_ focused: Bool) {
        guard let app else { return }
        ghostty_app_set_focus(app, focused)
    }

    // MARK: - Config

    /// Result of a config (re)load. `missingUserConfigPaths` is populated when
    /// the user pointed to paths that don't exist on disk — useful to
    /// surface from the Settings reload button. `diagnostics` are libghostty's
    /// parse warnings/errors (unknown keys, bad values, etc.). Both are
    /// empty on a clean reload.
    struct ReloadResult {
        var missingUserConfigPaths: [String] = []
        var diagnostics: [String]
    }

    @discardableResult
    func reloadConfig() -> ReloadResult {
        guard let app else { return ReloadResult(diagnostics: []) }
        let loaded = loadConfig()
        let (newConfig, newDisabledCursor, result) = (loaded.config, loaded.disabledCursor, loaded.result)
        guard let newConfig else {
            if let newDisabledCursor { ghostty_config_free(newDisabledCursor) }
            return result
        }
        let oldScheme = terminalScheme
        // The new config goes to every surface, so a preview ends here.
        let preview = themePreview
        themePreview = nil
        defer { preview?.free() }
        // The window padding can be new here, and only here: the other
        // updates give the same settings again. The app's update gives every
        // surface the config too, so the hold starts before it.
        let views = GhosttyTerminalNSView.allLiveViews()
        let releases = views.map { $0.holdReadableGrid(padding: $0.sizeGatePadding) }
        ghostty_app_update_config(app, newConfig)
        // Also update each existing surface so changes take effect immediately
        for view in views {
            guard let surface = view.surface else { continue }
            ghostty_surface_update_config(surface, view.isCursorDisabled ? newDisabledCursor ?? newConfig : newConfig)
        }
        releases.forEach { $0() }
        for view in PreviewSurfaceView.allLiveViews() {
            guard let surface = view.surface else { continue }
            ghostty_surface_update_config(surface, newConfig)
        }
        if let old = config { ghostty_config_free(old) }
        config = newConfig
        splitSidesCache = nil
        if let old = disabledCursorConfig { ghostty_config_free(old) }
        disabledCursorConfig = newDisabledCursor
        // A changed `window-theme` or background can change the scheme.
        if terminalScheme != oldScheme {
            resyncSurfaceScheme()
        }
        configVersion += 1
        NotificationCenter.default.post(name: .mactermConfigDidChange, object: nil)
        return result
    }

    /// Re-apply the *current* config object to the app and every live surface,
    /// without re-reading any file from disk.
    ///
    /// libghostty emits a soft `GHOSTTY_ACTION_RELOAD_CONFIG` whenever a
    /// surface's conditional state changes — most importantly when we call
    /// `ghostty_surface_set_color_scheme`, which flips the `theme =
    /// light:X,dark:Y` split's resolved side. The surface mutates its
    /// conditional state but defers re-deriving its colors until the apprt
    /// hands the config back. If we ignore the action, the surface keeps
    /// rendering the side it resolved at creation (libghostty defaults a new
    /// surface's conditional state to `.light`), so a new dark-mode pane shows
    /// light-side foreground until something else reloads the config. Feeding
    /// the existing config back here re-derives the colors against the updated
    /// conditional state. Each `ghostty_surface_update_config` also makes the
    /// surface re-emit `GHOSTTY_ACTION_CONFIG_CHANGE` with its resolved config,
    /// which is how Macterm's chrome adopts the new split side (see
    /// `adoptResolvedColors`). (Companion to issue #38.)
    func softReloadConfig() {
        // During a theme preview, the preview's configs.
        guard let app, let config = themePreview?.config ?? config else { return }
        ghostty_app_update_config(app, config)
        for (surface, cursorDisabled) in liveSurfaces() {
            ghostty_surface_update_config(surface, self.config(disabledCursor: cursorDisabled) ?? config)
        }
    }

    // MARK: - Theme preview (Settings → Appearance → Terminal)

    /// The configs of a theme preview: the app's config with the theme as
    /// its last layer, and the same with the disabled cursor. In memory only.
    private struct ThemePreview {
        var theme: String
        var config: ghostty_config_t
        var disabledCursor: ghostty_config_t?

        func free() {
            ghostty_config_free(config)
            if let disabledCursor { ghostty_config_free(disabledCursor) }
        }
    }

    @ObservationIgnored
    private var themePreview: ThemePreview?

    /// True while a theme of the Settings menu shows in the app. Followers
    /// that are slow (the Dock icon) wait for the choice
    /// (`AdaptiveIconController`).
    var isPreviewingTheme: Bool {
        themePreview != nil
    }

    /// Shows `theme` in every pane and the window frame, in both light and
    /// dark mode, with no file or preference written: the app's config with
    /// `theme = <name>` as its last layer goes to the app and to each
    /// surface. Nil goes back to the app's config, as it was. A reload of
    /// the config (a choice in the menu saves, and reloads) ends a preview.
    func previewTheme(_ theme: String?) {
        guard let app, config != nil else { return }
        guard theme != themePreview?.theme else { return }
        let oldScheme = terminalScheme
        let previous = themePreview
        if let theme {
            let layer = "theme = \(TerminalSettings.themeValue(light: theme, dark: theme))\n"
            guard let previewConfig = self.config(withLastLayer: layer) else {
                // The preview in use, if any, stays as it is.
                logger.warning("cannot build the config of the theme preview")
                return
            }
            // Built every time: a remote pane can lose its connection
            // during the preview.
            let disabledCursor = self.config(withLastLayer: MactermConfig.disabledCursorBody + layer)
            themePreview = ThemePreview(theme: theme, config: previewConfig, disabledCursor: disabledCursor)
            ghostty_app_update_config(app, previewConfig)
            for (surface, cursorDisabled) in liveSurfaces() {
                ghostty_surface_update_config(surface, cursorDisabled ? disabledCursor ?? previewConfig : previewConfig)
            }
        } else {
            themePreview = nil
            softReloadConfig()
        }
        // The app and every surface have their new config now.
        previous?.free()
        // The surfaces get the scheme of the theme in view.
        if terminalScheme != oldScheme {
            resyncSurfaceScheme()
        }
        configVersion += 1
        NotificationCenter.default.post(name: .mactermConfigDidChange, object: nil)
    }

    /// The first launch with Macterm's terminal settings copies the theme,
    /// the font family, the font size and the padding of the user's ghostty config into them
    /// (`TerminalSettings.copied`), so the look does not change at the
    /// update. Then the same for `confirm-close-surface`
    /// (`ConfirmCloseSurface.copied`), with a flag of its own, so a user who
    /// set it to ask keeps the question, and for the cursor, the Option key,
    /// the bell and the split dim (`TerminalBehavior.copied`). One time for
    /// this install each, never under a hermetic run.
    private func copyTerminalSettingsOnce() {
        guard !MactermConfig.isHermetic else { return }
        // Its init adds `~/.config/macterm/config.ghostty` to the custom
        // files on the first launch, so the copies read that file too.
        _ = MactermConfig.shared
        Preferences.shared.copyTerminalSettingsOnce {
            var ignored: [String] = []
            let userLayers = buildConfig(missingPaths: &ignored, mactermLayers: false)
            defer { userLayers.map(ghostty_config_free) }
            let theme = userLayers.flatMap { Keys.theme.read(from: $0) }
            let settings = TerminalSettings.copied(theme: theme, userConfigText: MactermConfig.userGhosttyConfigText())
            let summary = "theme \(settings.themeValue), font family \(settings.fontFamily), "
                + "font size \(settings.fontSize), padding \(settings.paddingX) \(settings.paddingY)"
            logger.info("copied the terminal settings: \(summary, privacy: .public)")
            return settings
        }
        Preferences.shared.copyConfirmCloseSurfaceOnce {
            let value = ConfirmCloseSurface.copied(userConfigText: MactermConfig.userGhosttyConfigText())
            logger.info("copied confirm-close-surface: \(value?.rawValue ?? "none", privacy: .public)")
            return value
        }
        Preferences.shared.copyTerminalBehaviorOnce {
            let behavior = TerminalBehavior.copied(userConfigText: MactermConfig.userGhosttyConfigText())
            logger.info("copied the terminal behavior: \(behavior.overrideLines(), privacy: .public)")
            return behavior
        }
    }

    /// The config for a surface: the app's, or the one with the disabled
    /// cursor (built with it, `loadConfig`).
    func config(disabledCursor: Bool) -> ghostty_config_t? {
        if let themePreview {
            return disabledCursor ? themePreview.disabledCursor ?? themePreview.config : themePreview.config
        }
        return disabledCursor ? disabledCursorConfig ?? config : config
    }

    /// Every live surface: the panes, and the previews of Settings →
    /// Animations (`PreviewSurfaceView`), which take each config too. A pane
    /// whose connection is lost takes the disabled cursor
    /// (`GhosttyTerminalNSView.isCursorDisabled`).
    private func liveSurfaces() -> [(surface: ghostty_surface_t, cursorDisabled: Bool)] {
        GhosttyTerminalNSView.allLiveViews().compactMap { view in view.surface.map { ($0, view.isCursorDisabled) } }
            + PreviewSurfaceView.allLiveViews().compactMap { view in view.surface.map { ($0, false) } }
    }

    /// Reload and surface any user-visible errors (missing file, parse errors)
    /// as a modal alert. Used by both the Settings reload button and the
    /// rebindable "Reload Ghostty config" hotkey.
    ///
    /// Returns whether the reload was clean. A successful reload is invisible
    /// unless the config happened to change a color, so the command path uses
    /// this to confirm with a toast; Settings ignores it (its own window is
    /// front, and an alert already covers the failure case).
    @discardableResult
    func reloadAndReport() -> Bool {
        let result = reloadConfig()
        var lines: [String] = []
        for missing in result.missingUserConfigPaths {
            lines.append(String(
                localized: "File not found: \(missing)",
                comment: "A line of the Ghostty config alert. The argument is a file path."
            ))
        }
        if !result.diagnostics.isEmpty {
            lines.append(contentsOf: result.diagnostics)
        }
        guard !lines.isEmpty else { return true }

        let alert = NSAlert()
        alert.messageText = if result.missingUserConfigPaths.count > 1 {
            String(localized: "Ghostty configs not found")
        } else if result.missingUserConfigPaths.count == 1 {
            String(localized: "Ghostty config not found")
        } else {
            String(localized: "Issues in your Ghostty config")
        }
        alert.informativeText = lines.joined(separator: "\n\n")
        alert.alertStyle = result.missingUserConfigPaths.isEmpty ? .informational : .warning
        alert.addButton(withTitle: String(localized: "OK"))
        alert.runModal()
        return false
    }

    /// The background when no config gives one.
    private static let fallbackBackground = NSColor(srgbRed: 0.11, green: 0.11, blue: 0.14, alpha: 1)

    /// Color accessors prefer the colors libghostty resolved for a live surface
    /// (`resolvedColors`, fed by `GHOSTTY_ACTION_CONFIG_CHANGE`): that config has
    /// the active `theme = light:X,dark:Y` side applied, so it's correct for both
    /// plain and split themes — the same source Ghostty's own window chrome uses.
    /// Before the first surface reports (e.g. the launch window) they fall back
    /// to the side in use as libghostty merges it (`splitThemeColors`, issue
    /// #38), then to libghostty's app-global getters, which are correct only for
    /// a theme with one side.
    var backgroundColor: NSColor {
        if let rgb = resolvedColors?.background { return nsColor(rgb) }
        if let rgb = splitThemeColors(terminalScheme)?.background { return nsColor(rgb) }
        return read(Keys.background) ?? Self.fallbackBackground
    }

    /// The color space the renderer paints in (`window-colorspace`, the
    /// P3 colors setting, which the overrides write). Sampled pixels and
    /// OSC 11 colors are numbers in this space. Read as sRGB while ghostty
    /// paints Display P3, the chrome tint lands about (-2, +0.5, -2) off
    /// the pane that it must match, a seam where the pane meets the
    /// padding. libghostty gives no value for this enum, so Macterm reads
    /// its own setting.
    var surfaceColorSpace: NSColorSpace {
        Preferences.shared.terminalBehavior.colorSpace
    }

    /// `mouse-scroll-multiplier`, the scroll speed settings, which the
    /// overrides write. Only the scroller-drag path reads it, to speak the
    /// core's own scroll units back to it — a wheel event is forwarded
    /// untouched and multiplied inside ghostty (#393). See
    /// `MouseScrollMultiplier`. Set at each load, with the config that it
    /// belongs to.
    private(set) var mouseScrollMultiplier: MouseScrollMultiplier = .default

    var effectiveBackgroundColor: NSColor {
        adaptiveBackgroundColor ?? backgroundColor
    }

    /// `window`'s own adaptive tint, falling back to the configured theme
    /// background. What window chrome must use, so one window never paints
    /// another's terminal colour.
    func effectiveBackgroundColor(for window: NSWindow?) -> NSColor {
        guard let window else { return backgroundColor }
        return adaptiveBackgrounds.first { $0.window === window }?.color ?? backgroundColor
    }

    var foregroundColor: NSColor {
        if let rgb = resolvedColors?.foreground { return nsColor(rgb) }
        if let rgb = splitThemeColors(terminalScheme)?.foreground { return nsColor(rgb) }
        return read(Keys.foreground) ?? .white
    }

    func paletteColor(at index: Int) -> NSColor? {
        guard (0 ..< 256).contains(index) else { return nil }
        if let rgb = resolvedColors?.palette[index] { return nsColor(rgb) }
        if let rgb = splitThemeColors(terminalScheme)?.palette[index] { return nsColor(rgb) }
        return read(Keys.palette)?[index]
    }

    /// The alpha of the overlay that dims an unfocused split pane, derived
    /// from the loaded `unfocused-split-opacity` (the Dim unfocused splits
    /// setting, `TerminalBehavior`). Ghostty defines that key as
    /// the unfocused *pane's* opacity (1 = no dimming; libghostty clamps it to
    /// 0.15…1 at load), so the overlay draws at its complement — the same
    /// reading Ghostty.app applies.
    var unfocusedSplitDimOpacity: Double {
        guard let opacity = read(Keys.unfocusedSplitOpacity) else { return 0 }
        return 1 - opacity
    }

    /// The color of that overlay (`unfocused-split-fill`). The key is unset by
    /// default and Ghostty falls back to the theme background, so the dim
    /// reads as the pane fading toward the background — correct on light and
    /// dark themes alike.
    var unfocusedSplitFill: NSColor {
        read(Keys.unfocusedSplitFill) ?? backgroundColor
    }

    // MARK: - Config keys

    /// The one reader for a key off the loaded config. Which C shape the key
    /// needs is the key's own business (`GhosttyConfigKey`); nil when no
    /// config has loaded, the getter fails or the value is unset.
    private func read<T>(_ key: GhosttyConfigKey<T>) -> T? {
        guard let config = themePreview?.config ?? config else { return nil }
        return key.read(from: config)
    }

    /// Keys read only here. Keys a Macterm type interprets live on that
    /// type (`MacosHidden.key`, `ShortcutsAccess.key`, `WindowTheme.key`,
    /// `ConfirmCloseSurface.key`, `CommandFinishNotification.conditionKey`).
    private enum Keys {
        static let background = GhosttyConfigKey.color("background")
        static let foreground = GhosttyConfigKey.color("foreground")
        static let palette = GhosttyConfigKey.palette("palette")
        static let theme = GhosttyConfigKey.theme("theme")
        static let unfocusedSplitOpacity = GhosttyConfigKey.double("unfocused-split-opacity")
        static let unfocusedSplitFill = GhosttyConfigKey.color("unfocused-split-fill")
        static let bellFeatures = GhosttyConfigKey.packed("bell-features")
        static let bellAudioPath = GhosttyConfigKey.path("bell-audio-path")
        static let bellAudioVolume = GhosttyConfigKey.double("bell-audio-volume")
        static let autoSecureInput = GhosttyConfigKey.bool("macos-auto-secure-input")
        static let secureInputIndication = GhosttyConfigKey.bool("macos-secure-input-indication")
        static let backgroundOpacityCells = GhosttyConfigKey.bool("background-opacity-cells")
        static let tabInheritWorkingDirectory = GhosttyConfigKey.bool("tab-inherit-working-directory")
        static let splitInheritWorkingDirectory = GhosttyConfigKey.bool("split-inherit-working-directory")
        static let focusFollowsMouse = GhosttyConfigKey.bool("focus-follows-mouse")
        static let desktopNotifications = GhosttyConfigKey.bool("desktop-notifications")
    }

    // MARK: - Bell & secure input config (read by GhosttyCallbacks)

    /// The user's `bell-features` set. Same bit layout as Ghostty.app's
    /// `BellFeatures`; `title` and `border` exist in the config but Macterm
    /// implements only the app-level features (see `GhosttyCallbacks`'s
    /// `RING_BELL` case) plus `attention`'s Dock badge (`BellBadge`).
    struct BellFeatures: OptionSet {
        let rawValue: CUnsignedInt
        static let system = BellFeatures(rawValue: 1 << 0)
        static let audio = BellFeatures(rawValue: 1 << 1)
        static let attention = BellFeatures(rawValue: 1 << 2)
        static let title = BellFeatures(rawValue: 1 << 3)
        static let border = BellFeatures(rawValue: 1 << 4)
    }

    var bellFeatures: BellFeatures {
        BellFeatures(rawValue: read(Keys.bellFeatures) ?? 0)
    }

    /// Absolute path of the user's `bell-audio-path`, or nil when unset.
    var bellAudioPath: String? {
        read(Keys.bellAudioPath)
    }

    var bellAudioVolume: Float {
        Float(read(Keys.bellAudioVolume) ?? 0.5)
    }

    /// `macos-auto-secure-input`: gate for enabling secure keyboard input
    /// automatically while a surface reports a password prompt.
    var autoSecureInput: Bool {
        read(Keys.autoSecureInput) ?? true
    }

    /// `macos-secure-input-indication`: whether to show the per-pane lock
    /// badge while secure input is active.
    var secureInputIndication: Bool {
        read(Keys.secureInputIndication) ?? true
    }

    /// `background-opacity-cells`: whether the renderer paints explicitly
    /// colored cell backgrounds at `background-opacity` rather than opaque.
    /// Read by the adaptive chrome, which has to know the alpha a TUI's paint
    /// arrives at — a reported OSC 11 color says nothing about it.
    var backgroundOpacityCells: Bool {
        read(Keys.backgroundOpacityCells) ?? false
    }

    /// `macos-hidden`: whether the app runs as an accessory (no Dock tile, no
    /// menu bar, no ⌘-Tab entry). Applied by `AppDelegate.applyActivationPolicy`.
    var macosHidden: MacosHidden {
        MacosHidden.resolve(configValue: read(MacosHidden.key))
    }

    /// `macos-shortcuts`: whether Shortcuts, Spotlight and the `shortcuts` CLI
    /// may drive the app through its App Intents. Read live by
    /// `IntentPermissionGate` on every authorize, so a config reload takes
    /// effect on the next intent.
    var shortcutsAccess: ShortcutsAccess {
        ShortcutsAccess.resolve(configValue: read(ShortcutsAccess.key))
    }

    /// `tab-inherit-working-directory`: a new tab starts in the focused pane's
    /// cwd (true) or at the project directory (false — Macterm's reading of
    /// ghostty's "default working directory"). The New tab folder setting
    /// writes it in the overrides (`TerminalBehavior`). False is also the
    /// fallback here for the moment before any config has loaded.
    var tabInheritsWorkingDirectory: Bool {
        read(Keys.tabInheritWorkingDirectory) ?? false
    }

    /// `split-inherit-working-directory`: the same choice for a new split
    /// (the New split folder setting).
    var splitInheritsWorkingDirectory: Bool {
        read(Keys.splitInheritWorkingDirectory) ?? true
    }

    /// `focus-follows-mouse`: moving the pointer over a pane of the key window
    /// focuses it, as clicking it would. Read live by the terminal view on
    /// each pointer move, so a config reload takes effect at once.
    var focusFollowsMouse: Bool {
        read(Keys.focusFollowsMouse) ?? false
    }

    /// `desktop-notifications`: whether a program can post a notification
    /// (OSC 9, OSC 777). libghostty applies it to the notifications of a
    /// surface only, and a pane's session sends its own (`Pane`).
    var desktopNotifications: Bool {
        read(Keys.desktopNotifications) ?? true
    }

    /// The `notify-on-command-finish` keys. Read live at the end of each
    /// command, so a config reload takes effect at the next one.
    var commandFinishNotification: CommandFinishNotification {
        config.map(CommandFinishNotification.init(config:)) ?? CommandFinishNotification()
    }

    /// `confirm-close-surface`: when a close or a quit asks first
    /// (`ConfirmCloseSurface`). Read live by every close guard, so a config
    /// reload takes effect at the next close.
    var confirmCloseSurface: ConfirmCloseSurface {
        ConfirmCloseSurface.resolve(configValue: read(ConfirmCloseSurface.key))
    }

    /// `macos-option-as-alt`, with ghostty's default for the keyboard layout
    /// when no config sets it. The server's `session.key` encodes Option with
    /// it (`AppActions`, `pane.surface`).
    var optionAsAlt: MactermProtocol.OptionAsAlt {
        MacosOptionAsAlt.resolve(configValue: read(MacosOptionAsAlt.key), layoutID: MacosOptionAsAlt.currentLayoutID())
    }

    /// The app's config, and the same config with the disabled cursor last
    /// (`MactermConfig.disabledCursorBody`) for a remote pane whose
    /// connection is lost. Both come from the same files at the same moment.
    private struct Loaded {
        var config: ghostty_config_t?
        var disabledCursor: ghostty_config_t?
        var result: ReloadResult
    }

    private func loadConfig() -> Loaded {
        var result = ReloadResult(diagnostics: [])

        // Recompute the wrapper files against the user's config as it exists
        // right now: the overrides' shell-integration-features line merges the
        // user's own value (#75), which may have changed since the last load.
        MactermConfig.shared.regenerate()

        guard let cfg = buildConfig(missingPaths: &result.missingUserConfigPaths) else {
            return Loaded(config: nil, disabledCursor: nil, result: result)
        }
        var ignored: [String] = []
        let disabledCursor = buildConfig(missingPaths: &ignored, last: MactermConfig.shared.disabledCursorURL.path)

        // Collect ghostty's diagnostics (parse errors, unknown keys, bad
        // values). Log them and surface to the caller so the Settings reload
        // button can show them in an alert.
        let diagCount = ghostty_config_diagnostics_count(cfg)
        for i in 0 ..< diagCount {
            let diag = ghostty_config_get_diagnostic(cfg, i)
            let s = String(cString: diag.message)
            logger.warning("config: \(s, privacy: .public)")
            result.diagnostics.append(s)
        }

        // A value that the C API cannot answer, with the config that it
        // belongs to.
        mouseScrollMultiplier = Preferences.shared.terminalBehavior.mouseScrollMultiplier

        return Loaded(config: cfg, disabledCursor: disabledCursor, result: result)
    }

    /// One finalized config from the layers. `last`: one more file, after
    /// every other layer.
    /// `mactermLayers` false: the user's files and their includes alone, for
    /// the copy of their settings (`copyTerminalSettingsOnce`).
    private func buildConfig(missingPaths: inout [String], mactermLayers: Bool = true, last: String? = nil) -> ghostty_config_t? {
        guard let cfg = ghostty_config_new() else { return nil }
        // Three-layer ghostty config:
        //   1. Macterm defaults — Macterm's values where they depart from
        //      ghostty's.
        //   2. User's Ghostty config files, overriding any default. In automatic
        //      mode, libghostty loads its default roots; the custom files
        //      follow, among them `~/.config/macterm/config.ghostty`
        //      (`MactermConfigFile`) unless the user removed it. Then the
        //      `config-file` includes of those files.
        //   3. Macterm overrides — keys Macterm absolutely needs to control
        //      (the window-level translucency contract) and the settings of
        //      Settings → Appearance → Terminal (`TerminalSettings`). Loaded
        //      after the includes so it overrides the user.
        // libghostty merges last-wins, so this ordering produces:
        //   Macterm defaults < user's Ghostty config < Macterm overrides
        if mactermLayers {
            MactermConfig.shared.defaultsPath.withCString { ghostty_config_load_file(cfg, $0) }
        }
        let source = GhosttyConfigSource(selection: MactermConfig.userConfigSelection)
        missingPaths = source.load(
            loadDefaultFiles: { ghostty_config_load_default_files(cfg) },
            loadCustomFile: { path in
                guard FileManager.default.fileExists(atPath: path) else {
                    if last == nil { logger.info("user Ghostty config not found at \(path, privacy: .public); skipping") }
                    return false
                }
                path.withCString { ghostty_config_load_file(cfg, $0) }
                return true
            }
        )
        // The `config-file` includes of the user's files, then the overrides,
        // so that an include cannot win over a locked key or a setting of
        // Settings → Appearance → Terminal either.
        ghostty_config_load_recursive_files(cfg)
        if mactermLayers {
            MactermConfig.shared.overridesPath.withCString { ghostty_config_load_file(cfg, $0) }
        }
        last?.withCString { ghostty_config_load_file(cfg, $0) }
        ghostty_config_finalize(cfg)
        return cfg
    }

    /// Candidate ghostty resource dirs, highest priority first. Macterm ships
    /// the ghostty resources in its own bundle (downloaded by setup.sh) under
    /// `Contents/Resources/ghostty`, mirroring a real Ghostty.app, with the
    /// compiled terminfo DB at the sibling `Contents/Resources/terminfo`. So
    /// TERM=xterm-ghostty, named themes, and shell integration resolve with no
    /// Ghostty.app install. The installed Ghostty.app dirs remain as fallbacks
    /// for the rare case the bundle is missing them (e.g. an unprepared dev
    /// checkout).
    private static let resourcePaths: [String] = {
        var paths: [String] = []
        if let resources = Bundle.main.resourceURL?.path {
            paths.append(resources + "/ghostty")
        }
        paths.append("/Applications/Ghostty.app/Contents/Resources/ghostty")
        paths.append(NSHomeDirectory() + "/Applications/Ghostty.app/Contents/Resources/ghostty")
        return paths
    }()

    private func resolveResources() {
        // Always resolve from our own candidates (bundle first), ignoring any
        // inherited GHOSTTY_RESOURCES_DIR. A stale value — e.g. pointing at an
        // installed Ghostty.app/Macterm.app that lacks terminfo — would
        // otherwise shadow our complete bundle and leave libghostty deriving a
        // broken TERMINFO, reintroducing #39/#40.
        //
        // We only set GHOSTTY_RESOURCES_DIR. TERMINFO is NOT set here on
        // purpose: libghostty unconditionally overwrites it at shell spawn with
        // dirname(GHOSTTY_RESOURCES_DIR)/terminfo (src/termio/Exec.zig), so any
        // setenv here would be clobbered. Because our resources dir is
        // .../Resources/ghostty, that derivation lands on .../Resources/terminfo
        // — the sibling dir we ship — which is exactly what we want.
        let resolver = GhosttyResourceResolver(
            candidates: Self.resourcePaths,
            fileExists: { FileManager.default.fileExists(atPath: $0) }
        )
        guard let resourcesDir = resolver.resolve() else {
            unsetenv("GHOSTTY_RESOURCES_DIR")
            return
        }
        self.resourcesDir = resourcesDir
        setenv("GHOSTTY_RESOURCES_DIR", resourcesDir, 1)
    }

    /// Our bundled compiled terminfo DB, for callers that need to read the
    /// `xterm-ghostty` entry with a tool of their own (`RemoteTerminfo` pipes
    /// `infocmp` output to a remote `tic`). nil before `resolveResources` has
    /// run or when no candidate qualified.
    var bundledTerminfoDirectory: String? {
        resourcesDir.map { GhosttyResourceResolver.terminfoDirectory(forResourcesDir: $0) }
    }

    /// The bundle's themes folder (`TerminalThemeCatalog`).
    var themesDirectory: String? {
        resourcesDir.map { ($0 as NSString).appendingPathComponent("themes") }
    }

    // MARK: - Theme split resolution (issue #38)

    /// The two sides of the `theme` value that libghostty merged, from the
    /// app's config. Nil when no config file sets a theme.
    private var themeSides: ThemeResolver.Sides? {
        read(Keys.theme)
    }

    /// Whether the theme is a `light:X,dark:Y` pair with two different sides.
    /// The colors of the app are those of the side in use. The other side's
    /// colors come from `splitThemeColors`.
    var themeHasTwoSides: Bool {
        themeSides?.areDifferent ?? false
    }

    /// The colors of one side of a `light:X,dark:Y` pair, as libghostty
    /// merges them: the config of the app with the side as its last layer
    /// (`ThemeResolver.sideLayer`). Nil for a theme with one side, and when
    /// the light side cannot be read with certainty (`readThemeSideColors`).
    /// Both sides are read together and kept until the next reload.
    func splitThemeColors(_ scheme: ThemeResolver.Scheme) -> ResolvedColors? {
        scheme == .light ? splitSides?.light : splitSides?.dark
    }

    /// Nil during a theme preview, which has one side.
    private var splitSides: SplitSides? {
        guard themeHasTwoSides else { return nil }
        if let cached = splitSidesCache { return cached }
        let sides = computeSplitSides()
        splitSidesCache = .some(sides)
        return sides
    }

    private func computeSplitSides() -> SplitSides? {
        var ignored: [String] = []
        guard let baseline = buildConfig(missingPaths: &ignored) else { return nil }
        defer { ghostty_config_free(baseline) }
        // The sides of the baseline, not of the app's config: the files can
        // change after the last reload, and the side layers load them now.
        guard let sides = Keys.theme.read(from: baseline), sides.areDifferent else { return nil }
        guard let light = readSide(sides.light, baseline: baseline) else {
            logger.info("the light side of the theme pair does not read; one icon")
            return nil
        }
        return SplitSides(
            light: light.colors,
            dark: readSide(sides.dark, baseline: baseline)?.colors,
            windowTheme: light.windowTheme
        )
    }

    /// The app's config with `lines` as its last layer: the theme of a
    /// preview (`previewTheme`), and a debug probe (`PaneProbe.capture`).
    /// libghostty reads a layer only from a file, so the layer is a file in
    /// the temporary folder for the time of the load, and nothing reads it
    /// again. The caller frees the config.
    func config(withLastLayer lines: String) -> ghostty_config_t? {
        let layer = FileManager.default.temporaryDirectory.appendingPathComponent("macterm-probe-\(UUID().uuidString).ghostty")
        defer { try? FileManager.default.removeItem(at: layer) }
        do {
            try Data(lines.utf8).write(to: layer, options: .atomic)
        } catch {
            logger.warning("cannot write the probe layer: \(EnglishErrorText.describe(error), privacy: .public)")
            return nil
        }
        var ignored: [String] = []
        return buildConfig(missingPaths: &ignored, last: layer.path)
    }

    /// The colors of the config with `side` as its last layer, and its
    /// `window-theme`. The two sides of the layer are equal, so libghostty
    /// keeps the user's value.
    private func readSide(
        _ side: String,
        baseline: ghostty_config_t
    ) -> (colors: ResolvedColors, windowTheme: WindowTheme)? {
        let layer = MactermConfig.shared.themeSideURL
        do {
            try Data(ThemeResolver.sideLayer(side).utf8).write(to: layer, options: .atomic)
        } catch {
            logger.warning("cannot write the theme side layer: \(EnglishErrorText.describe(error), privacy: .public)")
            return nil
        }
        var ignored: [String] = []
        guard let cfg = buildConfig(missingPaths: &ignored, last: layer.path) else { return nil }
        defer { ghostty_config_free(cfg) }
        guard let colors = Self.readThemeSideColors(from: cfg, baseline: baseline) else { return nil }
        return (colors, WindowTheme.resolve(configValue: WindowTheme.key.read(from: cfg)))
    }

    /// The colors of a config whose last layer is a side of a split theme.
    /// `baseline` is the same config with no side layer, built at the same
    /// moment. A diagnostic that the baseline does not have comes from the
    /// side (a theme that does not load, a bad line in its file), and
    /// libghostty then keeps colors that are not the side's: the read gives
    /// nil.
    nonisolated static func readThemeSideColors(
        from cfg: ghostty_config_t,
        baseline: ghostty_config_t
    ) -> ResolvedColors? {
        func messages(_ config: ghostty_config_t) -> [String] {
            (0 ..< ghostty_config_diagnostics_count(config)).map {
                String(cString: ghostty_config_get_diagnostic(config, $0).message)
            }
        }
        let known = Set(messages(baseline))
        guard messages(cfg).allSatisfy(known.contains) else { return nil }
        return readColors(from: cfg)
    }

    // MARK: - Surface-resolved chrome colors (Ghostty's CONFIG_CHANGE pattern)

    /// A snapshot of the chrome colors read out of a libghostty config handle,
    /// held as plain values so it can cross from the action callback (which may
    /// run off the main actor) to the main actor. `palette` always has 256
    /// entries; an entry is nil only when the getter fails.
    struct ResolvedColors: Equatable {
        struct RGB: Equatable {
            var r: UInt8
            var g: UInt8
            var b: UInt8
        }

        var background: RGB?
        var foreground: RGB?
        var palette: [RGB?]
    }

    /// The runtime callbacks for `ghostty_app_new`. The header marks them
    /// non-null, so the struct has no zero initializer: every callback is
    /// given here. No `userdata`: the app-target callbacks reach the shared
    /// callbacks object directly (the singleton outlives the app, and these
    /// fire only after init). The per-surface callbacks recover their owner
    /// from the SURFACE userdata instead (see `surface(from:)`).
    ///
    /// `nonisolated`, and never a closure literal inside `init`: a closure
    /// made in a `@MainActor` context is inferred main-actor-isolated, and
    /// libghostty calls the wakeup callback from its own threads. That was a SIGTRAP in `dispatch_assert_queue` at the first
    /// wakeup, before any test ran.
    nonisolated private static func makeRuntimeConfig() -> ghostty_runtime_config_s {
        ghostty_runtime_config_s(
            userdata: nil,
            supports_selection_clipboard: true,
            wakeup_cb: { _ in GhosttyApp.sharedCallbacks.wakeup() },
            action_cb: { _, target, action in GhosttyApp.sharedCallbacks.action(target: target, action: action) },
            read_clipboard_cb: { ud, _, state, mimes, mimesLen, list in
                GhosttyApp.sharedCallbacks.readClipboard(
                    ud: ud, state: state, mimes: mimes, mimesLen: mimesLen, list: list
                )
            },
            confirm_read_clipboard_cb: { ud, confirm, state, request in
                GhosttyApp.sharedCallbacks.confirmReadClipboard(ud: ud, confirm: confirm, state: state, request: request)
            },
            write_clipboard_cb: { _, loc, content, len, confirm in
                GhosttyApp.sharedCallbacks.writeClipboard(
                    content: content, len: UInt(len), location: loc, confirm: confirm
                )
            },
            close_surface_cb: { ud, _ in GhosttyApp.sharedCallbacks.closeSurface(ud: ud) }
        )
    }

    /// Read the chrome colors out of a libghostty config handle. `nonisolated`
    /// so the `GHOSTTY_ACTION_CONFIG_CHANGE` callback can snapshot synchronously
    /// while the handle is valid — libghostty owns it only for the duration of
    /// that call, so the values must be copied out before returning.
    nonisolated static func readColors(from cfg: ghostty_config_t) -> ResolvedColors {
        func color(_ key: String) -> ResolvedColors.RGB? {
            var c = ghostty_config_color_s()
            guard ghostty_config_get(cfg, &c, key, UInt(key.utf8.count)) else { return nil }
            return .init(r: c.r, g: c.g, b: c.b)
        }

        var palette = [ResolvedColors.RGB?](repeating: nil, count: 256)
        var raw = ghostty_config_palette_s()
        let key = "palette"
        if ghostty_config_get(cfg, &raw, key, UInt(key.utf8.count)) {
            withUnsafePointer(to: &raw.colors) {
                $0.withMemoryRebound(to: ghostty_config_color_s.self, capacity: 256) { ptr in
                    for i in 0 ..< 256 {
                        palette[i] = .init(r: ptr[i].r, g: ptr[i].g, b: ptr[i].b)
                    }
                }
            }
        }
        return ResolvedColors(background: color("background"), foreground: color("foreground"), palette: palette)
    }

    /// Adopt the colors libghostty resolved for a live surface (delivered via
    /// `GHOSTTY_ACTION_CONFIG_CHANGE`). Bumps `configVersion` and notifies the
    /// AppKit chrome so it re-reads `MactermTheme`, but only when the colors
    /// actually changed — config-change actions fire for many reasons.
    func adoptResolvedColors(_ colors: ResolvedColors) {
        guard resolvedColors != colors else { return }
        resolvedColors = colors
        configVersion += 1
        NotificationCenter.default.post(name: .mactermConfigDidChange, object: nil)
    }

    /// Update the temporary chrome tint without touching libghostty's config.
    /// The terminal renderer remains authoritative for its own pixels; this
    /// only brings the native window surfaces into visual alignment.
    func adoptAdaptiveBackgroundColor(_ color: NSColor?, for window: NSWindow?) {
        adaptiveBackgrounds.removeAll { $0.window == nil }
        let previous = window.flatMap { w in adaptiveBackgrounds.first { $0.window === w }?.color }
        if let previous, let color, previous.isVisuallyEqual(to: color) { return }
        guard previous != nil || color != nil else { return }
        if let window {
            adaptiveBackgrounds.removeAll { $0.window === window }
            if let color { adaptiveBackgrounds.append(WindowTint(window: window, color: color)) }
        }
        // Mirror for the window-agnostic consumers — a drag proxy, the split
        // lines. Not a pane preview: each pane has its own background there
        // (`PanePreviewCapture.background(of:)`). The key window's tint when
        // there is one, else the most recently sampled, since that is the
        // window the sampler was following.
        adaptiveBackgroundColor = effectiveKeyWindowTint() ?? adaptiveBackgrounds.last?.color
        NotificationCenter.default.post(name: .mactermConfigDidChange, object: nil)
    }

    private func effectiveKeyWindowTint() -> NSColor? {
        guard let key = NSApp.keyWindow else { return nil }
        return adaptiveBackgrounds.first { $0.window === key }?.color
    }

    /// Drop a closed window's tint.
    func forgetAdaptiveBackgroundColor(for window: NSWindow) {
        adaptiveBackgrounds.removeAll { $0.window == nil || $0.window === window }
    }

    private func nsColor(_ rgb: ResolvedColors.RGB) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb.r) / 255, green: CGFloat(rgb.g) / 255, blue: CGFloat(rgb.b) / 255, alpha: 1)
    }
}
