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
    /// Chrome colors as libghostty resolved them for its app or a live surface —
    /// the active `theme = light:X,dark:Y` side already applied. Populated from
    /// `GHOSTTY_ACTION_CONFIG_CHANGE` (see `adoptResolvedColors`) and preferred
    /// over the app-global config getters, which always collapse a split to its
    /// light side. Nil until the first report. A test that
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
    /// Each window has its own samples (`AdaptiveTerminalChrome`), so a window
    /// at the back keeps its tint and follows its program.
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
        moveGhosttyConfigOnce()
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
        syncAppColorScheme()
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
            backgroundIsLight: (readColor(Keys.background) ?? Self.fallbackBackground).prefersDarkForeground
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

    /// The scheme that libghostty's app has. It starts light.
    @ObservationIgnored
    private var appScheme = ThemeResolver.Scheme.light

    /// Give libghostty's app the terminal's scheme. A new surface starts with
    /// the scheme of the app, so it has its colors at once. With no scheme on
    /// the app, each new surface starts light: on dark, its own scheme
    /// (`GhosttyTerminalNSView.syncColorScheme`) then asks for a soft reload,
    /// which derives the config again on the main thread.
    ///
    /// The app gets its config again in the same call, not at the soft reload
    /// that libghostty asks for (`GhosttyCallbacks` ignores that one). A
    /// surface made when the app has a new scheme and a config of the old one
    /// builds its config again, and loses its start command and environment.
    private func syncAppColorScheme() {
        let scheme = terminalScheme
        guard scheme != appScheme, let app else { return }
        appScheme = scheme
        ghostty_app_set_color_scheme(app, scheme == .dark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT)
        softReloadConfig()
    }

    /// Push a new scheme to the app and to every surface.
    private func resyncSurfaceScheme() {
        syncAppColorScheme()
        // A window held by preferredColorScheme never delivers
        // viewDidChangeEffectiveAppearance — push the scheme to surfaces
        // directly; each push re-emits CONFIG_CHANGE with the new side.
        for view in GhosttyTerminalNSView.allLiveViews() {
            view.syncColorScheme()
        }
        for view in PreviewSurfaceView.allLiveViews() {
            view.syncColorScheme()
        }
        // Stale until the reports of the app and the surfaces land — fall back
        // to the theme file meanwhile.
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

    func reloadConfig() {
        guard let app else { return }
        let loaded = loadConfig()
        let (newConfig, newDisabledCursor) = (loaded.config, loaded.disabledCursor)
        guard let newConfig else {
            if let newDisabledCursor { ghostty_config_free(newDisabledCursor) }
            return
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
    }

    /// Re-apply the *current* config object to the app and every live surface,
    /// without re-reading any file from disk: at a new scheme of the app
    /// (`syncAppColorScheme`) and at the end of a theme preview.
    private func softReloadConfig() {
        // During a theme preview, the preview's configs.
        guard let app, let config = themePreview?.config ?? config else { return }
        // This gives the config to every surface too.
        ghostty_app_update_config(app, config)
        for (surface, cursorDisabled) in liveSurfaces() where cursorDisabled {
            ghostty_surface_update_config(surface, self.config(disabledCursor: true) ?? config)
        }
    }

    /// Re-apply the *current* config object to one surface, which asked for it.
    ///
    /// libghostty emits a soft `GHOSTTY_ACTION_RELOAD_CONFIG` whenever a
    /// surface's conditional state changes — most importantly when we call
    /// `ghostty_surface_set_color_scheme`, which flips the `theme =
    /// light:X,dark:Y` split's resolved side. The surface mutates its
    /// conditional state but defers re-deriving its colors until the apprt
    /// hands the config back. If we ignore the action, the surface keeps
    /// rendering the side it resolved before, until something else reloads the
    /// config. Feeding the existing config back here re-derives the colors
    /// against the updated conditional state. Each
    /// `ghostty_surface_update_config` also makes the surface re-emit
    /// `GHOSTTY_ACTION_CONFIG_CHANGE` with its resolved config, which is how
    /// Macterm's chrome adopts the new split side (see `adoptResolvedColors`).
    /// (Companion to issue #38.)
    ///
    /// Only that surface gets the config. Each update derives the whole config
    /// on the main thread, so a reload of every surface for each one that asks
    /// grows with the square of their number. A surface that is gone gets
    /// nothing.
    func softReloadConfig(ofSurfaceAt address: UInt) {
        guard let (surface, cursorDisabled) = liveSurfaces().first(where: { UInt(bitPattern: $0.surface) == address }),
              let config = config(disabledCursor: cursorDisabled)
        else { return }
        ghostty_surface_update_config(surface, config)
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
            let file = TerminalThemeFiles.shared.pathOrDefault(of: theme)
            let layer = "theme = \(TerminalSettings.themeValue(light: file, dark: file))\n"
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

    /// The first launch of version 2 moves the user's Ghostty config into the
    /// settings, before the first config load (`GhosttyMoveRun`).
    private func moveGhosttyConfigOnce() {
        guard !MactermConfig.isHermetic else { return }
        GhosttyMoveRun.live.runOnce()
    }

    /// The config for a surface: the app's, or the one with the disabled
    /// cursor (built with it, `loadConfig`).
    func config(disabledCursor: Bool) -> ghostty_config_t? {
        if let themePreview {
            return disabledCursor ? themePreview.disabledCursor ?? themePreview.config : themePreview.config
        }
        return disabledCursor ? disabledCursorConfig ?? config : config
    }

    /// Every live surface: the panes, and the previews of Settings
    /// (`PreviewSurfaceView`), which take each config too. A pane whose
    /// connection is lost takes the disabled cursor
    /// (`GhosttyTerminalNSView.isCursorDisabled`).
    private func liveSurfaces() -> [(surface: ghostty_surface_t, cursorDisabled: Bool)] {
        GhosttyTerminalNSView.allLiveViews().compactMap { view in view.surface.map { ($0, view.isCursorDisabled) } }
            + PreviewSurfaceView.allLiveViews().compactMap { view in view.surface.map { ($0, false) } }
    }

    /// The background when no config gives one.
    private static let fallbackBackground = NSColor(srgbRed: 0.11, green: 0.11, blue: 0.14, alpha: 1)

    /// Color accessors prefer the colors libghostty resolved for a live surface
    /// (`resolvedColors`, fed by `GHOSTTY_ACTION_CONFIG_CHANGE`): that config has
    /// the active `theme = light:X,dark:Y` side applied, so it's correct for both
    /// plain and split themes — the same source Ghostty's own window chrome uses.
    /// The app's own config gives them too, when the app has the scheme of its
    /// surfaces (`syncAppColorScheme`).
    /// Before the first report (e.g. the launch window) they fall back
    /// to the side in use as libghostty merges it (`splitThemeColors`, issue
    /// #38), then to libghostty's app-global getters, which are correct only for
    /// a theme with one side. Each is in `programColorSpace`, so it is the color
    /// that the renderer draws.
    var backgroundColor: NSColor {
        if let rgb = resolvedColors?.background { return nsColor(rgb) }
        if let rgb = splitThemeColors(terminalScheme)?.background { return nsColor(rgb) }
        return readColor(Keys.background) ?? Self.fallbackBackground
    }

    /// The color space in which the renderer reads the colors of the theme
    /// and of programs (`window-colorspace`, the Display P3 colors setting,
    /// which the overrides write). An OSC 11 color is numbers in this space.
    /// The renderer draws them in Display P3, so a sampled pixel is not in
    /// this space: `RendererFrameColorSpace` reads it. libghostty gives no
    /// value for this enum, so Macterm reads its own setting.
    var programColorSpace: NSColorSpace {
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
        return readColor(Keys.foreground) ?? .white
    }

    func paletteColor(at index: Int) -> NSColor? {
        guard (0 ..< 256).contains(index) else { return nil }
        if let rgb = resolvedColors?.palette[index] { return nsColor(rgb) }
        if let rgb = splitThemeColors(terminalScheme)?.palette[index] { return nsColor(rgb) }
        return read(Keys.palette)?[index].withNumbers(in: programColorSpace)
    }

    /// The alpha of the overlay that dims an unfocused split pane, derived
    /// from the loaded `unfocused-split-opacity`. Macterm has no setting for
    /// it and writes no line: ghostty's default, 0.7, always applies (Ethan,
    /// issue 1575). Ghostty defines that key as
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
    /// dark themes alike. The fill is of the side in use, as the background
    /// is: a side that does not set it gets its own background. Before a
    /// surface reports, a side that does not read gets the values of the
    /// app's config, as the background does.
    var unfocusedSplitFill: NSColor {
        configuredSplitFill ?? backgroundColor
    }

    /// The color of the overlay on a pane whose program has a `background` of
    /// its own. With no `unfocused-split-fill`, the pane fades toward that
    /// background, so its background keeps its exact color and only the text
    /// dims.
    func unfocusedSplitFill(over background: NSColor?) -> NSColor {
        configuredSplitFill ?? background ?? backgroundColor
    }

    private var configuredSplitFill: NSColor? {
        if let colors = resolvedColors ?? splitThemeColors(terminalScheme) {
            return colors.unfocusedSplitFill.map(nsColor)
        }
        return readColor(Keys.unfocusedSplitFill)
    }

    // MARK: - Config keys

    /// The one reader for a key off the loaded config. Which C shape the key
    /// needs is the key's own business (`GhosttyConfigKey`); nil when no
    /// config has loaded, the getter fails or the value is unset.
    private func read<T>(_ key: GhosttyConfigKey<T>) -> T? {
        guard let config = themePreview?.config ?? config else { return nil }
        return key.read(from: config)
    }

    /// A color of the config, with its numbers read as the renderer reads them.
    private func readColor(_ key: GhosttyConfigKey<NSColor>) -> NSColor? {
        read(key)?.withNumbers(in: programColorSpace)
    }

    /// Keys read only here. Keys a Macterm type interprets live on that
    /// type (`WindowTheme.key`, `ConfirmCloseSurface.key`, `CommandFinishNotification.conditionKey`).
    private enum Keys {
        static let background = GhosttyConfigKey.color("background")
        static let foreground = GhosttyConfigKey.color("foreground")
        static let palette = GhosttyConfigKey.palette("palette")
        static let theme = GhosttyConfigKey.theme("theme")
        static let unfocusedSplitOpacity = GhosttyConfigKey.double("unfocused-split-opacity")
        static let unfocusedSplitFill = GhosttyConfigKey.color("unfocused-split-fill")
        static let autoSecureInput = GhosttyConfigKey.bool("macos-auto-secure-input")
        static let secureInputIndication = GhosttyConfigKey.bool("macos-secure-input-indication")
        static let backgroundOpacityCells = GhosttyConfigKey.bool("background-opacity-cells")
        static let tabInheritWorkingDirectory = GhosttyConfigKey.bool("tab-inherit-working-directory")
        static let splitInheritWorkingDirectory = GhosttyConfigKey.bool("split-inherit-working-directory")
        static let focusFollowsMouse = GhosttyConfigKey.bool("focus-follows-mouse")
        static let desktopNotifications = GhosttyConfigKey.bool("desktop-notifications")
    }

    // MARK: - Secure input config (read by GhosttyCallbacks)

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

    /// The color lines of the theme in use: of the preview, else of the side
    /// that the terminal shows. For the colors that the C API does not give.
    var themeColorLines: String? {
        let settings = Preferences.shared.terminalSettings.onThisMac()
        let name = themePreview?.theme ?? (terminalScheme == .light ? settings.lightTheme : settings.darkTheme)
        return TerminalThemeFiles.shared.colorLines(of: name)
    }

    /// `background-opacity-cells`: whether the renderer paints explicitly
    /// colored cell backgrounds at `background-opacity` rather than opaque.
    /// Read by the adaptive chrome, which has to know the alpha a TUI's paint
    /// arrives at — a reported OSC 11 color says nothing about it.
    var backgroundOpacityCells: Bool {
        read(Keys.backgroundOpacityCells) ?? false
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
    }

    private func loadConfig() -> Loaded {
        MactermConfig.shared.regenerate()
        guard let cfg = buildConfig() else { return Loaded() }
        let disabledCursor = buildConfig(last: MactermConfig.shared.disabledCursorURL.path)

        // Macterm writes each line, so a message is a mistake of Macterm or
        // a wrong color in a theme file.
        for i in 0 ..< ghostty_config_diagnostics_count(cfg) {
            logger.warning("config: \(String(cString: ghostty_config_get_diagnostic(cfg, i).message), privacy: .public)")
        }

        // A value that the C API cannot answer, with the config that it
        // belongs to.
        mouseScrollMultiplier = Preferences.shared.terminalBehavior.mouseScrollMultiplier

        return Loaded(config: cfg, disabledCursor: disabledCursor)
    }

    /// One finalized config from the files of `MactermConfig`. Never a config
    /// file of Ghostty: no `ghostty_config_load_default_files` (it also
    /// writes a template when there is no config) and no
    /// `ghostty_config_load_recursive_files`. `last`: one more file, after
    /// every other one.
    private func buildConfig(last: String? = nil) -> ghostty_config_t? {
        guard let cfg = ghostty_config_new() else { return nil }
        let files = [MactermConfig.shared.defaultsPath, MactermConfig.harnessConfigPath, MactermConfig.shared.overridesPath, last]
        for file in files.compactMap(\.self) {
            ghostty_config_load_file(cfg, file)
        }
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

    // MARK: - Theme split resolution (issue #38)

    /// The two sides of the `theme` value that libghostty merged, from the
    /// app's config.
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
        guard let baseline = buildConfig() else { return nil }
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
        return buildConfig(last: layer.path)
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
        guard let cfg = buildConfig(last: layer.path) else { return nil }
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
        /// Nil when the config does not set it.
        var unfocusedSplitFill: RGB?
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
            write_clipboard_cb: { ud, loc, content, len, confirm in
                GhosttyApp.sharedCallbacks.writeClipboard(
                    ud: ud, content: content, len: UInt(len), location: loc, confirm: confirm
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
        return ResolvedColors(
            background: color("background"),
            foreground: color("foreground"),
            unfocusedSplitFill: color("unfocused-split-fill"),
            palette: palette
        )
    }

    /// Adopt the colors libghostty resolved for its app or a surface (from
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
        // there is one, else the last tint that a terminal window took. A
        // widget gives its color only to itself.
        adaptiveBackgroundColor = effectiveKeyWindowTint() ?? adaptiveBackgrounds.last { !($0.window is NSPanel) }?.color
        NotificationCenter.default.post(name: .mactermConfigDidChange, object: nil)
    }

    private func effectiveKeyWindowTint() -> NSColor? {
        guard let key = NSApp.keyWindow, !(key is NSPanel) else { return nil }
        return adaptiveBackgrounds.first { $0.window === key }?.color
    }

    /// Drop a closed window's tint.
    func forgetAdaptiveBackgroundColor(for window: NSWindow) {
        adaptiveBackgrounds.removeAll { $0.window == nil || $0.window === window }
    }

    private func nsColor(_ rgb: ResolvedColors.RGB) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb.r) / 255, green: CGFloat(rgb.g) / 255, blue: CGFloat(rgb.b) / 255, alpha: 1)
            .withNumbers(in: programColorSpace)
    }
}
