import AppKit
import Foundation
import Observation

/// Whether a new terminal starts in the project directory or the focused
/// pane's cwd — the two answers to ghostty's `tab-inherit-working-directory`
/// and `split-inherit-working-directory`, which `AppState` reads live off the
/// loaded config (`GhosttyApp.tabInheritsWorkingDirectory` and friends). In a
/// project-based terminal, ghostty's "default working directory" for the
/// `false` case is the project root.
enum NewTerminalWorkingDirectory: Equatable {
    case projectDirectory
    case activePaneDirectory

    /// The ghostty boolean's reading: `true` inherits the focused pane's cwd.
    init(inherits: Bool) {
        self = inherits ? .activePaneDirectory : .projectDirectory
    }

    /// The directory a new terminal must start in, or nil for "keep the
    /// caller's own inheritance". Nil is only ever "Active pane" with no
    /// usable LOCAL cwd — every remote pane, and any pane whose surface
    /// isn't up yet — and coercing that case to the project root would be
    /// wrong: `ModelWriter.paneSplit` inherits a remote pane's scp-style
    /// `projectPath` verbatim, so overriding it spawns a LOCAL shell at the
    /// project root instead of a remote sibling (and a pinned pane, whose
    /// own `projectPath` IS its cwd, would land at home). Callers with
    /// nothing to inherit from (a brand-new tab) coalesce to the project
    /// directory themselves.
    func resolveNewTerminalDirectory(projectDirectory: String, activePaneDirectory: String?) -> String? {
        guard self == .activePaneDirectory else { return projectDirectory }
        guard let activePaneDirectory, !activePaneDirectory.isEmpty else { return nil }
        return activePaneDirectory
    }
}

/// Where a text file opened with Macterm gets its editor
/// (`Preferences.textFilePlacement`). The raw values are persisted.
enum TextFilePlacement: String, CaseIterable, Identifiable {
    /// A split beside the clicked pane, or the project's focused pane, along
    /// its longer axis — the same choice as Split Automatically.
    case split
    case tab

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .split: String(localized: "New split", comment: "Opening text files: open the editor in a new split")
        case .tab: String(localized: "New tab", comment: "Opening text files: open the editor in a new tab")
        }
    }
}

/// When the numbered tab switcher in the title bar is shown.
enum TabSwitcherVisibility: String, CaseIterable, Identifiable {
    case always
    case whenMultiple = "when_multiple"
    case hidden

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .always: String(localized: "Always")
        case .whenMultiple: String(localized: "When multiple tabs")
        case .hidden: String(localized: "Hidden")
        }
    }
}

/// Which edge of the title bar the numbered tab switcher sits on (#186).
/// `leading` maps to the `.navigation` toolbar slot, which AppKit places
/// ahead of the inline window title — the switcher hugs the sidebar edge
/// and the title shifts right of it.
/// Which Sparkle appcast channel the updater draws from.
///
/// `stable` maps to Sparkle's default channel (items with no
/// `<sparkle:channel>`); `beta` and `tip` additionally allow items tagged with
/// the matching `<sparkle:channel>`. The raw values are persisted, so renaming a
/// case is a stored-preference migration — and every non-stable case's raw value
/// IS the channel name sent to Sparkle (see `betaUpdateChannel` /
/// `tipUpdateChannel`), so it is a wire-format migration too.
///
/// Sparkle always admits the default channel on top of whatever
/// `allowedChannels` returns, so a beta or tip follower still sees stable items.
/// That is harmless because the comparison versions can't collide: a beta sorts
/// below the stable release of the same `X.Y.Z`. A tip sorts above the release
/// it is built on and below the next release (see `macterm_tip_version` in
/// scripts/_lib.sh).
/// When Autofill asks the user to authenticate (Settings → Password Manager). The raw
/// values are persisted; the case order is the picker's.
enum PasswordAutofillAuthentication: String, CaseIterable, Identifiable {
    /// The default, "Once per app launch": the first Autofill asks, and the
    /// answer stands until Macterm quits, the Mac locks or sleeps, or the user
    /// switches away. The raw value predates the label; it is persisted.
    case untilLocked
    /// Every Autofill, like Safari.
    case everyTime

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .untilLocked: String(localized: "Once per app launch")
        case .everyTime: String(localized: "Every time")
        }
    }
}

enum UpdateChannel: String, CaseIterable, Identifiable {
    case stable
    case beta
    /// Every commit on main that passes CI, built and published by
    /// `.github/workflows/release-tip.yml`. Not release-tested.
    case tip

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .stable: String(localized: "Stable", comment: "Update channel")
        case .beta: String(localized: "Beta", comment: "Update channel")
        case .tip: String(localized: "Tip", comment: "Update channel: a build of every commit")
        }
    }

    /// What following the channel gets you, for the caption under Settings →
    /// Updates' picker. Stable releases reach every channel: Sparkle always
    /// admits the default channel beside `Updater.allowedChannels`.
    var summary: String {
        switch self {
        case .stable: String(localized: "Stable releases only.")
        case .beta: String(localized: "Betas of the next release and stable releases.")
        case .tip: String(localized: "A build of every commit that passes CI, and stable releases. Tip builds get no release tests.")
        }
    }

    /// The channel this BUILD was cut for, baked into `Info.plist` as
    /// `MactermUpdateChannel` by `scripts/build.sh`. Used as the default when
    /// the user has never chosen a channel.
    ///
    /// This exists for tip specifically. A tip DMG downloaded by hand from the
    /// rolling `tip` release would otherwise sit on `stable`. A tip outranks
    /// every stable release whose code it has, so Sparkle would report
    /// "You're up to date" until the next one: a silent dead end. A beta needs no
    /// such treatment (it sorts *below* its stable, so the stable release still
    /// reaches it), which is why `macterm_update_channel` in scripts/_lib.sh
    /// only ever stamps `tip` or `stable`.
    static var bundleDefault: UpdateChannel {
        (Bundle.main.object(forInfoDictionaryKey: "MactermUpdateChannel") as? String)
            .flatMap(UpdateChannel.init(rawValue:)) ?? .stable
    }
}

/// How large the leading glyph on a sidebar project/tab row draws, relative to
/// the row's text. `medium` is the system default: the SF Symbols take
/// whatever size the row's ambient font gives them, exactly as they did before
/// this preference existed, so it is the one case that applies no sizing at
/// all. The raw values are persisted.
enum SidebarIconSize: String, CaseIterable, Identifiable {
    case small
    case medium
    case large

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .small: String(localized: "Small", comment: "Sidebar icon size")
        case .medium: String(localized: "Medium", comment: "Sidebar icon size")
        case .large: String(localized: "Large", comment: "Sidebar icon size")
        }
    }

    /// Multiplier for the sidebar glyphs sized by hand rather than by SwiftUI's
    /// `imageScale` — the agent logo's frame, the plain-digit number glyph, the
    /// running spinner, the status badge. Taken from AppKit rather than
    /// guessed so those glyphs track the SF Symbols beside them instead of
    /// drifting: `NSImage.SymbolConfiguration` renders a 13pt symbol 12/14/18pt
    /// tall at small/medium/large.
    var glyphScale: CGFloat {
        switch self {
        case .small: 12.0 / 14.0
        case .medium: 1
        case .large: 18.0 / 14.0
        }
    }
}

/// Whether a quick-terminal geometry axis (position or size) comes from the
/// Settings sliders (`fixed`) or is remembered from the user's own
/// manipulation of the panel — dragging the grab handle, resizing from the
/// edges (`dynamic`). The raw values are persisted.
enum QuickTerminalAdjustMode: String, CaseIterable, Identifiable {
    case fixed
    case dynamic

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .fixed: String(localized: "Fixed", comment: "Quick terminal position or size: from the Settings sliders")
        case .dynamic: String(localized: "Dynamic", comment: "Quick terminal position or size: remembered from the panel")
        }
    }
}

/// How long a scratch tab can be unused before it closes
/// (`ScratchTabCloser`). The raw value is the number of hours; 0 is Off.
enum ScratchTabLifetime: Int, CaseIterable, Identifiable {
    case off = 0
    case threeHours = 3
    case sixHours = 6
    case twelveHours = 12
    case twentyFourHours = 24

    var id: Int { rawValue }

    /// nil for Off.
    var duration: TimeInterval? {
        self == .off ? nil : TimeInterval(rawValue) * 3600
    }

    var displayName: String {
        self == .off
            ? String(localized: "Off", comment: "Close unused tabs: scratch tabs never close by themselves")
            : String(localized: "\(rawValue) hours", comment: "Close unused tabs: after this number of hours (3, 6, 12 or 24)")
    }
}

enum TabSwitcherPosition: String, CaseIterable, Identifiable {
    case leading
    case trailing

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .leading: String(
                localized: "tabSwitcher.position.left",
                defaultValue: "Left",
                comment: "Tab switcher position: at the left of the toolbar"
            )
        case .trailing: String(
                localized: "tabSwitcher.position.right",
                defaultValue: "Right",
                comment: "Tab switcher position: at the right of the toolbar"
            )
        }
    }
}

/// Which `NSGlassEffectView.Style` the liquid-glass window background uses.
/// Maps to AppKit's `.regular` / `.clear` (see `WindowAppearance`).
enum WindowGlassStyle: String, CaseIterable, Identifiable {
    case regular
    case clear

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .regular: String(localized: "Regular", comment: "Liquid glass style")
        case .clear: String(localized: "Clear", comment: "Liquid glass style: transparent")
        }
    }
}

/// How a hidden sidebar appears while the pointer rests at the window's
/// leading edge. The normal pinned sidebar always remains a native split-view
/// column; this only controls the temporary hover peek.
enum SidebarPeekStyle: String, CaseIterable, Identifiable {
    case resizeTerminal = "resize_content"
    case overlayTerminal = "overlay_on_hover"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .resizeTerminal: String(localized: "Resize terminal")
        case .overlayTerminal: String(localized: "Overlay terminal")
        }
    }
}

/// Single observable source of truth for UserDefaults-backed preferences.
///
/// Macterm only stores app-shaped state here (window opacity/blur, quick
/// terminal, hotkeys, etc.). Anything that's a ghostty config setting lives
/// in the user's Ghostty config instead — see `MactermConfig` for the wrapper
/// files Macterm generates around it.
@MainActor @Observable
final class Preferences {
    static let shared = Preferences(defaults: defaults)

    /// The UserDefaults domain all Macterm state persists to — `.standard` in
    /// the app, a wiped side suite under test (see `resolveDefaults()`). Use
    /// this instead of `UserDefaults.standard` anywhere the app reads or
    /// writes defaults directly (project recency, hotkey overrides), so those
    /// writes get the same test isolation as `Preferences` properties.
    /// `nonisolated(unsafe)` because the SDK doesn't mark `UserDefaults`
    /// Sendable even though it's documented thread-safe.
    nonisolated(unsafe) static let defaults: UserDefaults = resolveDefaults()

    // MARK: - Layout / appearance

    var autoTilingEnabled: Bool {
        didSet {
            Keys.autoTiling.write(autoTilingEnabled, to: defaults)
            // Legacy notification — listeners predate Preferences.
            NotificationCenter.default.post(name: .autoTilingEnabledDidChange, object: nil)
        }
    }

    // MARK: - Animations (Settings → Animations)

    /// Pixel-precise trackpad scrolling through scrollback, on by default.
    /// Written to the overrides as the fork's `smooth-scroll` key
    /// (`MactermConfig.Animations`): libghostty already accumulates precise
    /// deltas in pixels, and with the key on it renders the sub-row remainder
    /// instead of dropping it. Every wheel event reaches libghostty untouched
    /// (#393), so the gate has to live on that side.
    var smoothScrolling: Bool {
        didSet {
            Keys.smoothScrolling.write(smoothScrolling, to: defaults)
            notifyConfigChanged()
        }
    }

    /// Smooth scrolling by whole rows: scrolling moves the viewport a row at
    /// a time and each move slides into place, so it never rests between
    /// rows. On by default and meaningful only under `smoothScrolling`. The
    /// fork's `smooth-scroll-rows` key, written through the overrides file
    /// (`MactermConfig.Animations`).
    var snapScrollToRow: Bool {
        didSet {
            Keys.snapScrollToRow.write(snapScrollToRow, to: defaults)
            notifyConfigChanged()
        }
    }

    /// The cursor glides between cells instead of jumping, and the text it
    /// covers on the way is cursor-colored exactly as far as it is covered.
    /// The fork's `smooth-cursor` key, written through the overrides file.
    /// See `MactermConfig.Animations`.
    var smoothCursor: Bool {
        didSet {
            Keys.smoothCursor.write(smoothCursor, to: defaults)
            notifyConfigChanged()
        }
    }

    /// A gliding block cursor becomes a comet, longer when it is faster, and
    /// lands as a block. Off by default and meaningful only under
    /// `smoothCursor`. The fork's `cursor-morph` key, written through the
    /// overrides file (`MactermConfig.Animations`).
    var cursorMorph: Bool {
        didSet {
            Keys.cursorMorph.write(cursorMorph, to: defaults)
            notifyConfigChanged()
        }
    }

    /// A fading streak follows the cursor across larger moves. The fork's
    /// `cursor-trail` key, written through the overrides file.
    var cursorTrail: Bool {
        didSet {
            Keys.cursorTrail.write(cursorTrail, to: defaults)
            notifyConfigChanged()
        }
    }

    /// Hyprland-style split animations (its `slide`), on by default: a new
    /// pane slides in from the nearest edge while its neighbours retile, a
    /// closing pane slides back out, and zoom grows the pane over the layout.
    /// Pure Macterm chrome — the tab's tree is rendered flat by
    /// `AnimatedSplitView` (one animatable frame per pane) instead of the
    /// recursive `SplitTreeView`, and nothing reaches libghostty beyond the
    /// per-frame surface resizes a divider drag already causes. Off: the
    /// recursive view.
    var animatedSplits: Bool {
        didSet { Keys.animatedSplits.write(animatedSplits, to: defaults) }
    }

    /// Presentation used by `peekSidebarWhenHidden`. The pinned sidebar is
    /// always the native split-view column.
    var sidebarPeekStyle: SidebarPeekStyle {
        didSet { Keys.sidebarPeekStyle.write(sidebarPeekStyle, to: defaults) }
    }

    // MARK: - Closing

    /// When a close, a quit or a session restart asks first: ghostty's
    /// `confirm-close-surface`. Macterm's setting wins over the ghostty
    /// config: it is a line of the overrides at every load
    /// (`MactermConfig.overridesBody`), so a line in the ghostty config does
    /// nothing. Every close guard reads the loaded config
    /// (`GhosttyApp.confirmCloseSurface`), which this line sets, because
    /// libghostty applies the same key to the surface's own reading. The
    /// default, `false`, never asks; ghostty's default is `true`.
    var confirmCloseSurface: ConfirmCloseSurface {
        didSet {
            Keys.confirmCloseSurface.write(confirmCloseSurface, to: defaults)
            terminalSettingDidChange()
        }
    }

    /// Copies the `confirm-close-surface` of the user's ghostty config into
    /// the setting, one time for this install, before the first config load
    /// (`GhosttyApp`). A user who set it to ask keeps the question. With no
    /// value, the setting keeps its default. Returns true when it copied.
    @discardableResult
    func copyConfirmCloseSurfaceOnce(_ copied: () -> ConfirmCloseSurface?) -> Bool {
        guard !defaults.bool(forKey: Keys.hasCopiedConfirmCloseSurface) else { return false }
        defaults.set(true, forKey: Keys.hasCopiedConfirmCloseSurface)
        guard let value = copied() else { return false }
        // Before the first load: no reload, as `copyTerminalSettingsOnce`.
        isCopyingTerminalSettings = true
        defer { isCopyingTerminalSettings = false }
        confirmCloseSurface = value
        return true
    }

    // MARK: - Scratch Tabs

    /// Close a scratch tab that nobody used for this time. Off by default.
    var scratchTabLifetime: ScratchTabLifetime {
        didSet { Keys.scratchTabLifetime.write(scratchTabLifetime, to: defaults) }
    }

    // MARK: - Sidebar icons

    var tabIconSymbol: String {
        didSet { Keys.tabIconSymbol.write(tabIconSymbol, to: defaults) }
    }

    /// How large the leading glyph on project and tab rows draws.
    var sidebarIconSize: SidebarIconSize {
        didSet { Keys.sidebarIconSize.write(sidebarIconSize, to: defaults) }
    }

    /// Show a transient tab switcher while the Recent Tab shortcut is held
    /// (#344): a glass strip of the recency-ordered tabs with a preview of
    /// each pane, so a several-tab project shows where the next Ctrl+Tab will
    /// land. On by default. Off keeps the plain direct-cycling behavior —
    /// where each press switches tabs for real rather than moving a selection
    /// — and skips the pane snapshots entirely, so it costs nothing there.
    var showTabSwitcherOverlay: Bool {
        didSet { Keys.showTabSwitcherOverlay.write(showTabSwitcherOverlay, to: defaults) }
    }

    /// Finite candidate counts offered in Settings and accepted from storage.
    nonisolated static let recentTabCandidateRange = 2 ... 12
    /// The stored value meaning "every tab". Also the default, so an upgrade
    /// changes nothing about how far the Recent Tab shortcut reaches.
    nonisolated static let unlimitedRecentTabCandidates = 0

    /// How many of the most recent tabs the Recent Tab shortcut cycles
    /// through, with or without the switcher showing —
    /// `unlimitedRecentTabCandidates` for every tab. A tab past the limit is
    /// unreachable by the gesture, so this bounds the cycle itself, not just
    /// the cards the switcher draws; the two are always the same list.
    var recentTabCandidates: Int {
        didSet { Keys.recentTabCandidates.write(recentTabCandidates, to: defaults) }
    }

    /// The color of the folder icon of each project with no color of its own.
    /// It applies at once to each of them, and changes no project's own color.
    /// `random` is read only when a project is made
    /// (`ProjectStore.assignsRandomColors`).
    var defaultProjectColor: DefaultProjectColor {
        didSet { Keys.defaultProjectColor.write(defaultProjectColor, to: defaults) }
    }

    /// The stored choice, and the one-time step from the old toggle
    /// "Auto-assign project colors": on becomes Random. The step removes the
    /// old key. A name that this build does not know reads as System.
    static func readDefaultProjectColor(from defaults: UserDefaults) -> DefaultProjectColor {
        let legacy = Keys.legacyAutoAssignProjectColors.readStored(defaults)
        Keys.legacyAutoAssignProjectColors.remove(from: defaults)
        guard defaults.object(forKey: Keys.defaultProjectColor.name) == nil else { return Keys.defaultProjectColor.read(defaults) }
        guard legacy == true else { return Keys.defaultProjectColor.defaultValue }
        Keys.defaultProjectColor.write(.random, to: defaults)
        return .random
    }

    /// Record the commands that finish in each project for the project
    /// memory panel (`ProjectMemory`, Settings → Intelligence). Off by
    /// default: a log of commands is the user's to start, never a surprise.
    /// macOS 26 and later only. It takes effect only while Apple Intelligence
    /// is on (`ProjectMemory.isEnabled`), and keeps its value while it is off.
    var projectMemory: Bool {
        didSet { Keys.projectMemory.write(projectMemory, to: defaults) }
    }

    /// The retired app-wide value of the Project Insights panel
    /// (`macterm.memory.panelVisible`). This call reads it and removes it.
    /// The panel's state is per window now
    /// (`WindowState.projectMemoryPanelVisible`).
    func takeLegacyProjectMemoryPanelVisible() -> Bool {
        let visible = Keys.legacyProjectMemoryPanelVisible.read(defaults)
        defaults.removeObject(forKey: Keys.legacyProjectMemoryPanelVisible.name)
        return visible
    }

    /// Show a preview of a tab while the pointer rests on its sidebar row
    /// (`SidebarTabPreview`, issue 0972). On by default.
    var showSidebarTabPreview: Bool {
        didSet { Keys.showSidebarTabPreview.write(showSidebarTabPreview, to: defaults) }
    }

    /// Reconnect a remote pane whose ssh connection died (#281): respawn the
    /// surface so it redials and reattaches the SAME zmx session (which
    /// replays scrollback), instead of leaving the pane on ghostty's
    /// abnormal-exit overlay until the app is relaunched. Trigger-driven —
    /// system wake, app activation, project selection — never a timer, so an
    /// unreachable host is retried a bounded number of times per return, not
    /// polled. Off exists for keys behind a Touch ID dialog (#272): a
    /// reconnect after the master died is a new login.
    var reconnectRemotePanes: Bool {
        didSet { Keys.reconnectRemotePanes.write(reconnectRemotePanes, to: defaults) }
    }

    /// Where a text file opened with Macterm gets its editor: a split beside
    /// the pane (or the project's focused pane), or a tab of its own.
    var textFilePlacement: TextFilePlacement {
        didSet { Keys.textFilePlacement.write(textFilePlacement, to: defaults) }
    }

    /// Whether a Markdown file that Finder or `open -a` opens with Macterm,
    /// that the Files palette or CLI `open` opens, or whose path the user
    /// ⌘-clicks in a local pane shows in a Markdown pane, not in the editor or the default
    /// app (Settings → General → Opening Text Files,
    /// `AppState.openPreviewedMarkdown`). On by default (Ethan, issue 1079).
    var previewMarkdownFiles: Bool {
        didSet { Keys.previewMarkdownFiles.write(previewMarkdownFiles, to: defaults) }
    }

    /// The language of Macterm (Settings → General → Language), as one of
    /// `AppLanguage.available`. nil follows the language of macOS.
    ///
    /// It is `AppleLanguages` in Macterm's own domain: the key that
    /// **System Settings → General → Language & Region → Applications**
    /// writes, so both places show one choice. Foundation reads it when the
    /// app starts, so a change applies at the next start.
    var appLanguage: String? {
        didSet {
            if let appLanguage {
                defaults.set([appLanguage], forKey: Keys.appleLanguages)
            } else {
                defaults.removeObject(forKey: Keys.appleLanguages)
            }
        }
    }

    /// The password manager (Settings → Password Manager): offering to save a
    /// password once it works, and autofilling a saved one. Off, the monitor
    /// captures, offers and fills nothing; prompt detection still drives
    /// `macos-auto-secure-input`. Saved passwords stay in the keychain.
    var passwordManagerEnabled: Bool {
        didSet { Keys.passwordManagerEnabled.write(passwordManagerEnabled, to: defaults) }
    }

    /// When Autofill asks for Touch ID or the login password.
    var passwordAutofillAuthentication: PasswordAutofillAuthentication {
        didSet { Keys.passwordAutofillAuthentication.write(passwordAutofillAuthentication, to: defaults) }
    }

    /// Whether the first-run seed (`FirstRunSeed`) has already had its say.
    /// Set on the first launch that can answer the question — whether or not
    /// it actually seeded — so an existing install is never examined twice
    /// and a user who removes every project doesn't get a Home project back.
    /// Nothing in the UI reads it, so it's a read-through rather than
    /// `@Observable` state.
    var hasSeededFirstRun: Bool {
        get { defaults.bool(forKey: Keys.hasSeededFirstRun) }
        set { defaults.set(newValue, forKey: Keys.hasSeededFirstRun) }
    }

    /// Set at the first v2 launch that leaves no v1 local zmx session of a
    /// restored pane (`AppState.endIdleV1Sessions`). A read-through,
    /// as `hasSeededFirstRun`.
    var endedV1Sessions: Bool {
        get { defaults.bool(forKey: Keys.endedV1Sessions) }
        set { defaults.set(newValue, forKey: Keys.endedV1Sessions) }
    }

    /// The version of What's New that the user saw (`WhatsNew.version`), or
    /// nil before the first launch that decided it (`WhatsNew.launchAction`).
    /// A read-through, as `hasSeededFirstRun`.
    var whatsNewSeenVersion: Int? {
        get { defaults.object(forKey: Keys.whatsNewSeenVersion) as? Int }
        set { defaults.set(newValue, forKey: Keys.whatsNewSeenVersion) }
    }

    /// Set when the user clicked End Old Sessions in What's New: the bar does
    /// not show again. The v1 files are never written, so the sessions that
    /// they name cannot tell it. This is for the sessions on remote hosts;
    /// `endedV1Sessions` is for the local zmx sessions.
    var endedV1HostSessions: Bool {
        get { defaults.bool(forKey: Keys.endedV1HostSessions) }
        set { defaults.set(newValue, forKey: Keys.endedV1HostSessions) }
    }

    /// The hosts where the user allowed the install of the Macterm server
    /// (design/006 §5): the ssh destination as `ssh -G` resolves it
    /// (`user@hostname:port`) → the host id that the install found or wrote.
    /// A read-through: nothing in the UI reads it.
    var remoteServerConsents: [String: String] {
        get { defaults.dictionary(forKey: Keys.remoteServerConsents) as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: Keys.remoteServerConsents) }
    }

    /// The ssh destinations where the user declined the install of the
    /// server (0057): their remote panes are plain ssh shells until
    /// Install Server on Host… of the sidebar menu installs it. `RemoteHosts.declined` mirrors it.
    var remoteServerDeclines: [String] {
        get { defaults.stringArray(forKey: Keys.remoteServerDeclines) ?? [] }
        set { defaults.set(newValue, forKey: Keys.remoteServerDeclines) }
    }

    /// Whether the roaming link (design/009) may be used. On by default: it is
    /// the normal path where UDP works, with ssh as the fallback. A host turns
    /// it off for itself with `MACTERM_LINK=off` in the environment of its
    /// server. Read-through: nothing in the UI observes it.
    var remoteRoamingLink: Bool {
        get { defaults.object(forKey: Keys.remoteRoamingLink) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.remoteRoamingLink) }
    }

    /// The `CFBundleShortVersionString` of the previous launch. `UpdateNotice`
    /// compares it with the running version to show the update toast. Like
    /// `hasSeededFirstRun`: nothing in the UI reads it, so it's a read-through.
    var lastLaunchedVersion: String? {
        get { defaults.string(forKey: Keys.lastLaunchedVersion) }
        set { defaults.set(newValue, forKey: Keys.lastLaunchedVersion) }
    }

    /// Slide the hidden sidebar out while the pointer sits at the window's
    /// leading edge, and back in when it leaves (`MainWindow`'s hover peek).
    var peekSidebarWhenHidden: Bool {
        didSet { Keys.peekSidebarWhenHidden.write(peekSidebarWhenHidden, to: defaults) }
    }

    /// Last width the user dragged the sidebar to, seeded into the column's
    /// `ideal` at launch. We persist it ourselves because SwiftUI's own
    /// autosave never survives a relaunch — see `MainWindow.sidebarWidth`.
    var sidebarWidth: Double {
        didSet { Keys.sidebarWidth.write(sidebarWidth, to: defaults) }
    }

    /// `sidebarWidth` as it stood at launch, frozen. What the restore must
    /// read: the column lays out (and `MainWindow`'s geometry callback writes
    /// its content-derived width over the stored one) *before* the window is
    /// styled, so by restore time the live property already says 144.
    private(set) var launchSidebarWidth: Double = defaultSidebarWidth

    /// Bounds of the sidebar column, shared by the persisted width's clamp and
    /// `MainWindow`'s `navigationSplitViewColumnWidth` so a stored value can
    /// never fall outside what the column accepts.
    nonisolated static let sidebarWidthRange: ClosedRange<Double> = 140 ... 400
    nonisolated static let defaultSidebarWidth: Double = 220

    /// Which appcast channel auto-updates come from. Read by `Updater`'s
    /// `allowedChannels(for:)`, so `.beta`/`.tip` make the matching prerelease
    /// items visible to both the scheduled check and "Check for Updates…".
    ///
    /// Defaults to `UpdateChannel.bundleDefault`, which is `.stable` for every
    /// build except a tip one — so a fresh install of a stable or beta DMG never
    /// sees anything but stable, while a hand-installed tip DMG follows tip
    /// instead of dead-ending (see `bundleDefault`).
    ///
    /// Sparkle reads `allowedChannels` fresh on every check, so changing this
    /// takes effect on the next check with no restart.
    var updateChannel: UpdateChannel {
        didSet { Keys.updateChannel.write(updateChannel, to: defaults) }
    }

    // MARK: - Hotkeys

    /// Bumped by `HotkeyRegistry.setShortcutString` on every rebind. Hotkey
    /// bindings live in raw UserDefaults keys (`macterm.hotkey.<action_id>`),
    /// not in a `Preferences` property, so SwiftUI has nothing to observe when
    /// one changes. Ordinary views that render a binding (the shortcut hints in
    /// `WelcomeView`/`EmptyProjectView`) read this to register a dependency and
    /// refresh on rebind.
    ///
    /// `AppCommandMenuItem` reads it too, so a menu bar item keeps a rebind
    /// at SwiftUI's next update of the menu (`HotkeyMenuSync` sets it before).
    private(set) var hotkeyVersion = 0

    /// Not persisted — the version only orders rebuilds within a launch.
    func bumpHotkeyVersion() {
        hotkeyVersion &+= 1
    }

    // MARK: - Toolbar

    var tabSwitcherVisibility: TabSwitcherVisibility {
        didSet { Keys.tabSwitcherVisibility.write(tabSwitcherVisibility, to: defaults) }
    }

    var tabSwitcherPosition: TabSwitcherPosition {
        didSet { Keys.tabSwitcherPosition.write(tabSwitcherPosition, to: defaults) }
    }

    /// Whether the toolbar shows the Project Insights button. It hides only
    /// the button: Toggle Project Insights (⌘I, the palette and the View menu)
    /// still shows and hides the panel.
    var showProjectInsightsButton: Bool {
        didSet { Keys.showProjectInsightsButton.write(showProjectInsightsButton, to: defaults) }
    }

    /// The keys of copy mode: Helix or Vim. `CopyModeController.enter` reads
    /// it, so a change applies to the next time the mode starts.
    var copyModeKeymap: CopyModeKeymap {
        didSet { Keys.copyModeKeymap.write(copyModeKeymap, to: defaults) }
    }

    /// Sentinel for "no icon" — tab rows skip the leading glyph when set.
    nonisolated static let noIcon = "none"
    /// Sentinels for "show 1-based top-down position" — sidebar rows render a number glyph.
    /// Each variant picks a different SF Symbols container (or plain text) around the digit.
    nonisolated static let numberIconCircleFill = "number.circle.fill"
    nonisolated static let numberIconCircle = "number.circle"
    nonisolated static let numberIconSquareFill = "number.square.fill"
    nonisolated static let numberIconSquare = "number.square"
    nonisolated static let numberIconPlain = "number.plain"

    static let numberIconChoices: Set<String> = [
        numberIconCircleFill,
        numberIconCircle,
        numberIconSquareFill,
        numberIconSquare,
        numberIconPlain,
    ]

    /// Curated SF Symbols offered in Settings — keeps users from typing invalid names.
    nonisolated static let tabIconChoices: [String] = [
        noIcon,
        numberIconCircleFill,
        numberIconCircle,
        numberIconSquareFill,
        numberIconSquare,
        numberIconPlain,
        "terminal",
        "chevron.right",
        "chevron.compact.right",
        "circle.fill",
        "circle",
        "command",
    ]

    // MARK: - Window

    /// Macterm-painted window background opacity (0–1). Macterm composites
    /// this translucency at the window level while `macterm-overrides.conf`
    /// sets `background-default-transparent` so ghostty never paints the
    /// default background — avoiding the double-paint problem when both
    /// layers tint. The value is also written into the overrides as
    /// `background-opacity`, which ghostty applies to TUI-painted cell
    /// backgrounds when the user's own `background-opacity-cells` flag is
    /// on — hence the debounced config reload alongside the instant window
    /// resync.
    var windowOpacity: Double {
        didSet {
            Keys.windowOpacity.write(windowOpacity, to: defaults)
            notifyWindowAppearanceChanged()
            scheduleGhosttyConfigReload()
        }
    }

    /// CGSSetWindowBackgroundBlurRadius value (0–100). 0 = no blur.
    var windowBlurRadius: Int {
        didSet {
            Keys.windowBlurRadius.write(windowBlurRadius, to: defaults)
            notifyWindowAppearanceChanged()
        }
    }

    /// Use the macOS 26 liquid-glass material (`NSGlassEffectView`) for the
    /// translucent window background instead of the legacy CGS Gaussian blur.
    /// Only has any effect when `windowOpacity < 1` — at full opacity the
    /// window is solid and neither blur nor glass is visible. When enabled the
    /// `windowBlurRadius` slider is ignored; the glass material defines its own
    /// look.
    var windowGlassEnabled: Bool {
        didSet {
            Keys.windowGlassEnabled.write(windowGlassEnabled, to: defaults)
            notifyWindowAppearanceChanged()
        }
    }

    /// Which liquid-glass material to use when `windowGlassEnabled` is on.
    /// `.regular` is frostier/more tinted; `.clear` is more transparent. No
    /// effect unless glass is enabled.
    var windowGlassStyle: WindowGlassStyle {
        didSet {
            Keys.windowGlassStyle.write(windowGlassStyle, to: defaults)
            notifyWindowAppearanceChanged()
        }
    }

    /// Match an opaque color painted across most of a terminal surface. A lone
    /// pane may tint the window; split panes are adapted independently. Off by
    /// default: the user's Ghostty theme remains the source of truth unless
    /// they explicitly opt in.
    var adaptiveTerminalChromeEnabled: Bool {
        didSet {
            Keys.adaptiveTerminalChromeEnabled.write(adaptiveTerminalChromeEnabled, to: defaults)
            if adaptiveTerminalChromeEnabled {
                AdaptiveTerminalChrome.shared.preferenceDidEnable()
            } else {
                AdaptiveTerminalChrome.shared.preferenceDidDisable()
            }
            notifyWindowAppearanceChanged()
        }
    }

    /// The color theme of the Dock icon (`AppIconTheme`, design 020). From
    /// Your Theme by default: the icon in the terminal theme's colors
    /// (`AdaptiveIcon`, `AdaptiveIconController`), on macOS 26 and later
    /// only. No theme has an effect while the system's icon style is Clear or
    /// Tinted.
    var appIconTheme: AppIconTheme {
        didSet {
            Keys.appIconTheme.write(appIconTheme, to: defaults)
            AdaptiveIconController.shared.refresh()
        }
    }

    /// The stored theme, and the one-time step from the old Adaptive icon
    /// toggle (`macterm.window.adaptiveIcon`): off becomes Original, the icon
    /// that the toggle showed. The step runs when the old key is there and no
    /// theme is stored, and it removes the old key. A name that this build
    /// does not know reads as From Your Theme.
    static func readAppIconTheme(from defaults: UserDefaults) -> AppIconTheme {
        let legacy = Keys.legacyAdaptiveIcon.readStored(defaults)
        Keys.legacyAdaptiveIcon.remove(from: defaults)
        guard defaults.object(forKey: Keys.appIconTheme.name) == nil else { return Keys.appIconTheme.read(defaults) }
        guard legacy == false else { return Keys.appIconTheme.defaultValue }
        Keys.appIconTheme.write(.original, to: defaults)
        return .original
    }

    /// Hide the window's title bar entirely: the toolbar (sidebar toggle, tab
    /// switcher, update button), the title text, and — a side effect of
    /// SwiftUI removing the window toolbar — the traffic lights. The sidebar
    /// and terminal surface extend to the window's top edge. Tab switching
    /// stays available via the sidebar and Cmd+digit; close/minimize/zoom stay
    /// available from the Window menu. The window cannot be dragged either
    /// (`WindowAppearance.syncTitleBarHidden`), so the way back is one chord:
    /// Toggle Toolbar (`AppCommand.toggleToolbar`, ⌥⌘T by default). No AppKit
    /// private API involved: the window keeps its normal style mask, so
    /// edge-resizing still works.
    var hideTitleBar: Bool {
        didSet {
            Keys.hideTitleBar.write(hideTitleBar, to: defaults)
        }
    }

    // MARK: - Terminal

    /// The theme in light mode (Settings → Appearance → Terminal). With the
    /// other terminal settings, it wins over the ghostty config
    /// (`TerminalSettings`).
    var terminalLightTheme: String {
        didSet {
            Keys.terminalLightTheme.write(terminalLightTheme, to: defaults)
            terminalSettingDidChange()
        }
    }

    /// The theme in dark mode.
    var terminalDarkTheme: String {
        didSet {
            Keys.terminalDarkTheme.write(terminalDarkTheme, to: defaults)
            terminalSettingDidChange()
        }
    }

    /// The font family of the panes. Empty is libghostty's built-in font.
    var terminalFontFamily: String {
        didSet {
            Keys.terminalFontFamily.write(terminalFontFamily, to: defaults)
            terminalSettingDidChange()
        }
    }

    /// The font size of the panes, in points.
    var terminalFontSize: Double {
        didSet {
            Keys.terminalFontSize.write(terminalFontSize, to: defaults)
            terminalSettingDidChange()
        }
    }

    /// The space between the text and the left and right edges of a pane.
    var terminalPaddingX: Int {
        didSet {
            Keys.terminalPaddingX.write(terminalPaddingX, to: defaults)
            terminalSettingDidChange()
        }
    }

    /// The space between the text and the top and bottom edges of a pane.
    var terminalPaddingY: Int {
        didSet {
            Keys.terminalPaddingY.write(terminalPaddingY, to: defaults)
            terminalSettingDidChange()
        }
    }

    /// The shape of the cursor. With the other values of `TerminalBehavior`,
    /// it wins over the ghostty config.
    var terminalCursorShape: CursorShape {
        didSet {
            Keys.terminalCursorShape.write(terminalCursorShape, to: defaults)
            terminalSettingDidChange()
        }
    }

    /// The blink of the cursor.
    var terminalCursorBlink: CursorBlink {
        didSet {
            Keys.terminalCursorBlink.write(terminalCursorBlink, to: defaults)
            terminalSettingDidChange()
        }
    }

    /// The Option keys that send Alt.
    var terminalOptionAsAlt: OptionAsAlt {
        didSet {
            Keys.terminalOptionAsAlt.write(terminalOptionAsAlt, to: defaults)
            terminalSettingDidChange()
        }
    }

    /// The bell bounces the Dock icon and shows the Dock badge.
    var terminalBellAttention: Bool {
        didSet {
            Keys.terminalBellAttention.write(terminalBellAttention, to: defaults)
            terminalSettingDidChange()
        }
    }

    /// The bell plays the alert sound of macOS.
    var terminalBellSound: Bool {
        didSet {
            Keys.terminalBellSound.write(terminalBellSound, to: defaults)
            terminalSettingDidChange()
        }
    }

    /// An unfocused split is dimmed.
    var terminalDimsUnfocusedSplits: Bool {
        didSet {
            Keys.terminalDimsUnfocusedSplits.write(terminalDimsUnfocusedSplits, to: defaults)
            terminalSettingDidChange()
        }
    }

    /// The folder of a new tab.
    var terminalNewTabFolder: WorkingFolder {
        didSet {
            Keys.terminalNewTabFolder.write(terminalNewTabFolder, to: defaults)
            terminalSettingDidChange()
        }
    }

    /// The folder of a new split.
    var terminalNewSplitFolder: WorkingFolder {
        didSet {
            Keys.terminalNewSplitFolder.write(terminalNewSplitFolder, to: defaults)
            terminalSettingDidChange()
        }
    }

    /// A selection goes to the clipboard.
    var terminalCopiesOnSelect: Bool {
        didSet {
            Keys.terminalCopiesOnSelect.write(terminalCopiesOnSelect, to: defaults)
            terminalSettingDidChange()
        }
    }

    /// The scroll speed of a trackpad.
    var terminalTrackpadScrollSpeed: Double {
        didSet {
            Keys.terminalTrackpadScrollSpeed.write(terminalTrackpadScrollSpeed, to: defaults)
            terminalSettingDidChange()
        }
    }

    /// The scroll speed of a mouse wheel, in lines for each click.
    var terminalWheelScrollSpeed: Double {
        didSet {
            Keys.terminalWheelScrollSpeed.write(terminalWheelScrollSpeed, to: defaults)
            terminalSettingDidChange()
        }
    }

    /// The line height, in percent of the font's height.
    var terminalLineHeight: Int {
        didSet {
            Keys.terminalLineHeight.write(terminalLineHeight, to: defaults)
            terminalSettingDidChange()
        }
    }

    /// The ligatures of the font.
    var terminalFontLigatures: Bool {
        didSet {
            Keys.terminalFontLigatures.write(terminalFontLigatures, to: defaults)
            terminalSettingDidChange()
        }
    }

    /// The pointer focuses the pane under it.
    var terminalFocusFollowsMouse: Bool {
        didSet {
            Keys.terminalFocusFollowsMouse.write(terminalFocusFollowsMouse, to: defaults)
            terminalSettingDidChange()
        }
    }

    /// Colors are in Display P3.
    var terminalDisplayP3Colors: Bool {
        didSet {
            Keys.terminalDisplayP3Colors.write(terminalDisplayP3Colors, to: defaults)
            terminalSettingDidChange()
            if terminalDisplayP3Colors != oldValue, !isCopyingTerminalSettings {
                AdaptiveTerminalChrome.shared.colorSpaceDidChange()
            }
        }
    }

    var terminalBehavior: TerminalBehavior {
        TerminalBehavior(
            cursorShape: terminalCursorShape,
            cursorBlink: terminalCursorBlink,
            optionAsAlt: terminalOptionAsAlt,
            bellAttention: terminalBellAttention,
            bellSound: terminalBellSound,
            dimsUnfocusedSplits: terminalDimsUnfocusedSplits,
            newTabFolder: terminalNewTabFolder,
            newSplitFolder: terminalNewSplitFolder,
            copiesOnSelect: terminalCopiesOnSelect,
            trackpadScrollSpeed: terminalTrackpadScrollSpeed,
            wheelScrollSpeed: terminalWheelScrollSpeed,
            lineHeight: terminalLineHeight,
            fontLigatures: terminalFontLigatures,
            focusFollowsMouse: terminalFocusFollowsMouse,
            displayP3Colors: terminalDisplayP3Colors
        )
    }

    /// Copies the values of `TerminalBehavior` from the user's ghostty config into the settings before the first config load
    /// (`GhosttyApp`). Each setting is copied one time for this install:
    /// the names of the copied settings are stored
    /// (`Keys.copiedTerminalBehaviorFields`), so a setting that a later
    /// version adds is copied at its first launch, and the others keep the
    /// user's choices. Returns true when it copied a setting.
    @discardableResult
    func copyTerminalBehaviorOnce(_ copied: () -> TerminalBehavior) -> Bool {
        let done = Set(defaults.stringArray(forKey: Keys.copiedTerminalBehaviorFields) ?? [])
        let names = TerminalBehavior.fields.map(\.name)
        guard !Set(names).isSubset(of: done) else { return false }
        defaults.set(Array(done.union(names)).sorted(), forKey: Keys.copiedTerminalBehaviorFields)
        let behavior = terminalBehavior.filling(from: copied(), except: done)
        isCopyingTerminalSettings = true
        defer { isCopyingTerminalSettings = false }
        terminalCursorShape = behavior.cursorShape
        terminalCursorBlink = behavior.cursorBlink
        terminalOptionAsAlt = behavior.optionAsAlt
        terminalBellAttention = behavior.bellAttention
        terminalBellSound = behavior.bellSound
        terminalDimsUnfocusedSplits = behavior.dimsUnfocusedSplits
        terminalNewTabFolder = behavior.newTabFolder
        terminalNewSplitFolder = behavior.newSplitFolder
        terminalCopiesOnSelect = behavior.copiesOnSelect
        terminalTrackpadScrollSpeed = behavior.trackpadScrollSpeed
        terminalWheelScrollSpeed = behavior.wheelScrollSpeed
        terminalLineHeight = behavior.lineHeight
        terminalFontLigatures = behavior.fontLigatures
        terminalFocusFollowsMouse = behavior.focusFollowsMouse
        terminalDisplayP3Colors = behavior.displayP3Colors
        return true
    }

    /// True while `copyTerminalSettingsOnce` sets the values, which happens
    /// before the first config load: no reload then.
    @ObservationIgnored private var isCopyingTerminalSettings = false

    private func terminalSettingDidChange() {
        guard !isCopyingTerminalSettings else { return }
        notifyConfigChanged()
    }

    var terminalSettings: TerminalSettings {
        TerminalSettings(
            lightTheme: terminalLightTheme,
            darkTheme: terminalDarkTheme,
            fontFamily: terminalFontFamily,
            fontSize: terminalFontSize,
            paddingX: terminalPaddingX,
            paddingY: terminalPaddingY
        )
    }

    /// Copies the theme, the font family, the font size and the padding of
    /// the user's ghostty config into the terminal settings, one time for
    /// this install, before the first config load (`GhosttyApp`). From then
    /// on, those lines of the ghostty config do nothing. Returns true when it
    /// copied.
    ///
    /// Only a setting that still has Macterm's default takes the copied
    /// value (`TerminalSettings.filling`). On a new install, that is every
    /// setting. On an install where the earlier copy ran (flag
    /// `macterm.terminal.copiedGhosttyConfig`), the copy adds the values that
    /// the earlier copy did not read: the font family and the values in
    /// includes. A value that the user changed in Settings stays. The
    /// earlier flag stays set, so an earlier build does not copy again.
    @discardableResult
    func copyTerminalSettingsOnce(_ copied: () -> TerminalSettings) -> Bool {
        guard !defaults.bool(forKey: Keys.hasCopiedTerminalSettings) else { return false }
        defaults.set(true, forKey: Keys.hasCopiedTerminalSettings)
        let settings = terminalSettings.filling(from: copied())
        isCopyingTerminalSettings = true
        defer { isCopyingTerminalSettings = false }
        terminalLightTheme = settings.lightTheme
        terminalDarkTheme = settings.darkTheme
        terminalFontFamily = settings.fontFamily
        terminalFontSize = settings.fontSize
        terminalPaddingX = settings.paddingX
        terminalPaddingY = settings.paddingY
        return true
    }

    // MARK: - Ghostty config

    /// The selected source for the user's Ghostty config.
    private(set) var ghosttyConfigSelection: GhosttyConfigSelection

    func setGhosttyConfig(loadsDefaultFiles: Bool, customPaths: [String]) {
        ghosttyConfigSelection = GhosttyConfigSelection(
            loadsDefaultFiles: loadsDefaultFiles,
            customPaths: customPaths
        )
        defaults.set(loadsDefaultFiles, forKey: Keys.loadsDefaultGhosttyConfigFiles)
        defaults.set(customPaths, forKey: Keys.customGhosttyConfigPaths)
        defaults.removeObject(forKey: Keys.userGhosttyConfigPath)
    }

    /// Appends `path` — `~/.config/macterm/config.ghostty`
    /// (`MactermConfigFile`) — to the custom config files, one time for this
    /// install, on the launch that seeds the file. From then on the row is
    /// the user's like any other: they can move it or remove it, and
    /// Macterm never puts it back on its own. A path already in the list
    /// is left where it is. Returns true when the list changed.
    @discardableResult
    func addMactermConfigFileOnce(_ path: String) -> Bool {
        guard !defaults.bool(forKey: Keys.hasAddedMactermConfigFile) else { return false }
        defaults.set(true, forKey: Keys.hasAddedMactermConfigFile)
        let selection = ghosttyConfigSelection.adding(customPath: path)
        guard selection != ghosttyConfigSelection else { return false }
        setGhosttyConfig(loadsDefaultFiles: selection.loadsDefaultFiles, customPaths: selection.customPaths)
        return true
    }

    /// Programs a passthrough-flagged keybind yields to, as the user typed them
    /// (`nvim, hx`). Stored raw so the Settings field round-trips their spacing
    /// verbatim; `KeybindPassthrough.programNames` does the parsing and is the
    /// only thing that should read this for matching.
    ///
    /// Empty by default: a name list is the user's to author, and until they
    /// name something a flagged keybind simply keeps firing its action.
    var passthroughPrograms: String {
        didSet {
            Keys.passthroughPrograms.write(passthroughPrograms, to: defaults)
        }
    }

    /// Window-level appearance + libghostty reload. Both happen on the same
    /// notification so the renderer and the window chrome stay in sync.
    private func notifyConfigChanged() {
        MactermConfig.shared.regenerate()
        GhosttyApp.shared.reloadConfig()
    }

    /// Notify observers that a WINDOW-APPEARANCE pref (opacity/blur/glass)
    /// changed, WITHOUT regenerating the ghostty config or reloading libghostty.
    /// `WindowAppearance.sync` reads these values straight from Preferences.
    /// Previously these setters ran the full `notifyConfigChanged()` (two file
    /// writes + a whole-config libghostty reload) purely to piggy-back on the
    /// `.mactermConfigDidChange` post it ends with — heavyweight, and fired
    /// continuously while dragging a slider.
    ///
    /// One value DOES also live in the regenerated overrides: `windowOpacity`
    /// is written as ghostty's `background-opacity` (so the user's
    /// `background-opacity-cells` makes painted cells translucent at the
    /// window opacity). That side is followed by `scheduleGhosttyConfigReload`
    /// below — debounced, so slider drags stay on this cheap path and the
    /// libghostty reload fires once after the value settles.
    private func notifyWindowAppearanceChanged() {
        NotificationCenter.default.post(name: .mactermConfigDidChange, object: nil)
    }

    /// The pending debounced reload for `windowOpacity`'s ghostty-side copy.
    @ObservationIgnored private var ghosttyOpacityReloadTask: Task<Void, Never>?

    /// Regenerate + reload the ghostty config shortly after the last call,
    /// so a slider drag costs one whole-config reload instead of dozens.
    private func scheduleGhosttyConfigReload() {
        ghosttyOpacityReloadTask?.cancel()
        ghosttyOpacityReloadTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.notifyConfigChanged()
        }
    }

    // MARK: - Quick terminal

    /// Fraction of screen width (0–1).
    var quickTerminalWidthFraction: Double {
        didSet { Keys.quickTerminalWidth.write(quickTerminalWidthFraction, to: defaults) }
    }

    /// Fraction of screen height (0–1).
    var quickTerminalHeightFraction: Double {
        didSet { Keys.quickTerminalHeight.write(quickTerminalHeightFraction, to: defaults) }
    }

    /// How the panel's position is decided at show time: `fixed` anchors it
    /// with the X/Y sliders below; `dynamic` shows a grab handle and reopens
    /// the panel where the user last dragged it. Defaults to `fixed` with
    /// centered sliders — the classic quick-terminal contract.
    var quickTerminalPositionMode: QuickTerminalAdjustMode {
        didSet { Keys.quickTerminalPositionMode.write(quickTerminalPositionMode, to: defaults) }
    }

    /// Fixed-position anchors, as the panel origin's place within the screen's
    /// spare room per axis (0…1). X: 0 = left, 1 = right. Y is in placement
    /// space — 0 = bottom, 1 = top; the Settings slider reads Top…Bottom and
    /// inverts. 0.5/0.5 = centered.
    var quickTerminalFixedX: Double {
        didSet { Keys.quickTerminalFixedX.write(quickTerminalFixedX, to: defaults) }
    }

    var quickTerminalFixedY: Double {
        didSet { Keys.quickTerminalFixedY.write(quickTerminalFixedY, to: defaults) }
    }

    /// How the panel's size is decided at show time: `fixed` uses the
    /// width/height sliders; `dynamic` makes the panel edge-resizable and
    /// reopens it at the size the user last resized it to.
    var quickTerminalSizeMode: QuickTerminalAdjustMode {
        didSet { Keys.quickTerminalSizeMode.write(quickTerminalSizeMode, to: defaults) }
    }

    /// The panel size the user last resized to, as fractions of the screen's
    /// visible frame; `nil` = never resized, the size sliders' values apply.
    var quickTerminalDynamicSize: CGSize? {
        didSet {
            if let size = quickTerminalDynamicSize {
                Keys.quickTerminalDynamicWidth.write(Double(size.width), to: defaults)
                Keys.quickTerminalDynamicHeight.write(Double(size.height), to: defaults)
            } else {
                Keys.quickTerminalDynamicWidth.remove(from: defaults)
                Keys.quickTerminalDynamicHeight.remove(from: defaults)
            }
        }
    }

    /// Where the user last dragged the panel: each axis is the panel origin's
    /// place within the screen's spare room on that axis (0.5 = centered;
    /// beyond 0…1 = the user left the panel overhanging a screen edge, which
    /// the restore honors down to a grabbable minimum). Stored as fractions
    /// rather than points so the position stays sensible across screen and
    /// size changes; `nil` = never dragged, panel centers.
    var quickTerminalPosition: CGPoint? {
        didSet {
            if let position = quickTerminalPosition {
                Keys.quickTerminalPositionX.write(Double(position.x), to: defaults)
                Keys.quickTerminalPositionY.write(Double(position.y), to: defaults)
            } else {
                Keys.quickTerminalPositionX.remove(from: defaults)
                Keys.quickTerminalPositionY.remove(from: defaults)
            }
        }
    }

    // MARK: - Session

    /// Persisted so the app re-opens to the last-used project on launch.
    var activeProjectID: UUID? {
        didSet {
            if let id = activeProjectID {
                Keys.activeProjectID.write(id.uuidString, to: defaults)
            } else {
                Keys.activeProjectID.remove(from: defaults)
            }
        }
    }

    // MARK: - Init

    /// The persistent domain that `defaults` writes: the app's own, or the
    /// side suite under test. The side suite has the run's `testRunSlot` in
    /// its name, so two runs at the same time do not wipe each other's domain.
    nonisolated static var domainName: String {
        isTestRun ? "\(appBundleID).tests.\(testRunSlot)" : appBundleID
    }

    /// The slot of this test run: the first slot that no other running test
    /// process holds. The run holds a lock on the slot file for its life. The
    /// kernel releases the lock when the process ends. The descriptor closes
    /// on exec, so a child that outlives the run (a session daemon) does not
    /// keep the slot.
    ///
    /// `removePersistentDomain` does not delete a plist file: cfprefsd writes
    /// the empty domain back to `~/Library/Preferences`. The slot repeats in
    /// each run, so the domains that have it in their name use the same files
    /// again. If no lock file opens, the process id is the slot. Each run then
    /// makes new files. `IsolatedDefaults` uses the same slot.
    nonisolated static let testRunSlot: Int = {
        let directory = FileManager.default.temporaryDirectory
        for slot in 0 ..< 64 {
            let path = directory.appendingPathComponent("macterm-tests-defaults-\(slot).lock").path
            let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { continue }
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return slot }
            close(descriptor)
        }
        return Int(getpid())
    }()

    /// The unit-test suite runs hosted inside the debug app, so
    /// `UserDefaults.standard` there is the developer's real
    /// `com.thdxg.macterm.debug` domain — a test mutating a preference (even
    /// indirectly, e.g. `AppState.activeProjectID`'s write-through) would
    /// corrupt the app they use day to day. Under a test run, back the app's
    /// defaults with a wiped side suite instead so writes never leave the run.
    nonisolated private static func resolveDefaults() -> UserDefaults {
        guard isTestRun else { return .standard }
        let suiteName = domainName
        guard let suite = UserDefaults(suiteName: suiteName) else { return .standard }
        // Wipe residue from previous runs so every test run starts clean.
        suite.removePersistentDomain(forName: suiteName)
        return suite
    }

    /// True when this process is an XCTest / Swift Testing host. Detected via
    /// the runner's environment (`XCTestConfigurationFilePath`,
    /// `XCTestSessionIdentifier`, … — the exact key varies by Xcode version)
    /// rather than a loaded-class check: the test bundle injects only after app
    /// launch, but the environment is set from process start, so this is
    /// correct however early `shared` is first touched.
    nonisolated static var isTestRun: Bool {
        ProcessInfo.processInfo.environment.keys.contains { $0.hasPrefix("XCTest") }
    }

    private let defaults: UserDefaults

    private init(defaults: UserDefaults) {
        self.defaults = defaults
        autoTilingEnabled = Keys.autoTiling.read(defaults)
        smoothScrolling = Keys.smoothScrolling.read(defaults)
        snapScrollToRow = Keys.snapScrollToRow.read(defaults)
        smoothCursor = Keys.smoothCursor.read(defaults)
        cursorMorph = Keys.cursorMorph.read(defaults)
        cursorTrail = Keys.cursorTrail.read(defaults)
        animatedSplits = Keys.animatedSplits.read(defaults)
        sidebarPeekStyle = Keys.sidebarPeekStyle.read(defaults)
        windowOpacity = Keys.windowOpacity.read(defaults)
        terminalLightTheme = Keys.terminalLightTheme.read(defaults)
        terminalDarkTheme = Keys.terminalDarkTheme.read(defaults)
        terminalFontFamily = Keys.terminalFontFamily.read(defaults)
        terminalFontSize = Keys.terminalFontSize.read(defaults)
        terminalPaddingX = Keys.terminalPaddingX.read(defaults)
        terminalPaddingY = Keys.terminalPaddingY.read(defaults)
        terminalCursorShape = Keys.terminalCursorShape.read(defaults)
        terminalCursorBlink = Keys.terminalCursorBlink.read(defaults)
        terminalOptionAsAlt = Keys.terminalOptionAsAlt.read(defaults)
        terminalBellAttention = Keys.terminalBellAttention.read(defaults)
        terminalBellSound = Keys.terminalBellSound.read(defaults)
        terminalDimsUnfocusedSplits = Keys.terminalDimsUnfocusedSplits.read(defaults)
        terminalNewTabFolder = Keys.terminalNewTabFolder.read(defaults)
        terminalNewSplitFolder = Keys.terminalNewSplitFolder.read(defaults)
        terminalCopiesOnSelect = Keys.terminalCopiesOnSelect.read(defaults)
        terminalTrackpadScrollSpeed = Keys.terminalTrackpadScrollSpeed.read(defaults)
        terminalWheelScrollSpeed = Keys.terminalWheelScrollSpeed.read(defaults)
        terminalLineHeight = Keys.terminalLineHeight.read(defaults)
        terminalFontLigatures = Keys.terminalFontLigatures.read(defaults)
        terminalFocusFollowsMouse = Keys.terminalFocusFollowsMouse.read(defaults)
        terminalDisplayP3Colors = Keys.terminalDisplayP3Colors.read(defaults)
        windowBlurRadius = Keys.windowBlurRadius.read(defaults)
        windowGlassEnabled = Keys.windowGlassEnabled.read(defaults)
        windowGlassStyle = Keys.windowGlassStyle.read(defaults)
        adaptiveTerminalChromeEnabled = Keys.adaptiveTerminalChromeEnabled.read(defaults)
        appIconTheme = Self.readAppIconTheme(from: defaults)
        hideTitleBar = Keys.hideTitleBar.read(defaults)
        ghosttyConfigSelection = Self.readGhosttyConfigSelection(from: defaults)
        passthroughPrograms = Keys.passthroughPrograms.read(defaults)
        quickTerminalWidthFraction = Keys.quickTerminalWidth.read(defaults)
        quickTerminalHeightFraction = Keys.quickTerminalHeight.read(defaults)
        quickTerminalPositionMode = Keys.quickTerminalPositionMode.read(defaults)
        quickTerminalFixedX = Keys.quickTerminalFixedX.read(defaults)
        quickTerminalFixedY = Keys.quickTerminalFixedY.read(defaults)
        quickTerminalSizeMode = Keys.quickTerminalSizeMode.read(defaults)
        if let w = Keys.quickTerminalDynamicWidth.readStored(defaults),
           let h = Keys.quickTerminalDynamicHeight.readStored(defaults)
        {
            quickTerminalDynamicSize = CGSize(
                width: Self.clampFraction(w, fallback: Keys.quickTerminalWidth.defaultValue),
                height: Self.clampFraction(h, fallback: Keys.quickTerminalHeight.defaultValue)
            )
        } else {
            quickTerminalDynamicSize = nil
        }
        if let x = Keys.quickTerminalPositionX.readStored(defaults),
           let y = Keys.quickTerminalPositionY.readStored(defaults)
        {
            // No clamp: out-of-0…1 values are legitimate (panel left
            // overhanging an edge). QuickTerminalPlacement.frame bounds the
            // restore, so a corrupt value can't strand the panel.
            quickTerminalPosition = CGPoint(x: x, y: y)
        } else {
            quickTerminalPosition = nil
        }
        activeProjectID = Keys.activeProjectID.readStored(defaults).flatMap(UUID.init)
        tabIconSymbol = Keys.tabIconSymbol.read(defaults)
        sidebarIconSize = Keys.sidebarIconSize.read(defaults)
        scratchTabLifetime = Keys.scratchTabLifetime.read(defaults)
        confirmCloseSurface = Keys.confirmCloseSurface.read(defaults)
        showTabSwitcherOverlay = Keys.showTabSwitcherOverlay.read(defaults)
        recentTabCandidates = Keys.recentTabCandidates.read(defaults)
        defaultProjectColor = Self.readDefaultProjectColor(from: defaults)
        projectMemory = Keys.projectMemory.read(defaults)
        showSidebarTabPreview = Keys.showSidebarTabPreview.read(defaults)
        reconnectRemotePanes = Keys.reconnectRemotePanes.read(defaults)
        textFilePlacement = Keys.textFilePlacement.read(defaults)
        previewMarkdownFiles = Keys.previewMarkdownFiles.read(defaults)
        // The domain of the app only: `defaults` also answers from the
        // global domain, where `AppleLanguages` is the list of macOS.
        let storedLanguages = defaults.persistentDomain(forName: Self.domainName)?[Keys.appleLanguages] as? [String]
        appLanguage = AppLanguage.match(storedLanguages?.first, in: AppLanguage.available)
        passwordManagerEnabled = Keys.passwordManagerEnabled.read(defaults)
        passwordAutofillAuthentication = Keys.passwordAutofillAuthentication.read(defaults)
        peekSidebarWhenHidden = Keys.peekSidebarWhenHidden.read(defaults)
        let storedSidebarWidth = Keys.sidebarWidth.read(defaults)
        sidebarWidth = storedSidebarWidth
        launchSidebarWidth = storedSidebarWidth
        updateChannel = Keys.updateChannel.read(defaults)
        tabSwitcherVisibility = Keys.tabSwitcherVisibility.read(defaults)
        tabSwitcherPosition = Keys.tabSwitcherPosition.read(defaults)
        showProjectInsightsButton = Keys.showProjectInsightsButton.read(defaults)
        copyModeKeymap = Keys.copyModeKeymap.read(defaults)
        Self.runOneTimeMigrations(defaults: defaults)
    }

    nonisolated private static func clampFraction(_ v: Double, fallback: Double) -> Double {
        guard v > 0 else { return fallback }
        return max(0.2, min(1.0, v))
    }

    /// Fixed-position anchors: an absent key means centered, and any stored
    /// value is bounded to the 0…1 anchor range.
    nonisolated private static func clampUnitFraction(_ v: Double) -> Double {
        max(0, min(1, v))
    }

    /// An absent key (never dragged) and an out-of-range one (a stale value
    /// from a build with different column bounds) both land on the default.
    nonisolated static func clampSidebarWidth(_ v: Double?) -> Double {
        guard let v, v > 0 else { return defaultSidebarWidth }
        return min(max(v, sidebarWidthRange.lowerBound), sidebarWidthRange.upperBound)
    }

    /// One candidate cannot switch tabs, so a stored `1` reads as the floor.
    nonisolated private static func clampRecentTabCandidates(_ v: Int) -> Int {
        guard v != unlimitedRecentTabCandidates else { return unlimitedRecentTabCandidates }
        return min(max(v, recentTabCandidateRange.lowerBound), recentTabCandidateRange.upperBound)
    }

    /// Pre-v2 builds stored theme/font/option-as-alt in UserDefaults. Those
    /// settings now live entirely in the user's Ghostty config, so the keys
    /// are dead. Drop them so `defaults read com.thdxg.macterm` is clean
    /// and there's no risk of resurrecting the old values if someone wires
    /// them back up later.
    static func runOneTimeMigrations(defaults: UserDefaults) {
        if !defaults.bool(forKey: Keys.migrationV2GhosttyConfigOwned) {
            defaults.removeObject(forKey: "macterm.appearance.theme")
            defaults.removeObject(forKey: "macterm.appearance.fontFamily")
            defaults.removeObject(forKey: "macterm.appearance.fontSize")
            defaults.removeObject(forKey: "macterm.input.optionAsAlt")
            defaults.set(true, forKey: Keys.migrationV2GhosttyConfigOwned)
        }
        // Eager tab start and session persistence are both unconditional now,
        // so their keys are dead. Drop the stored values rather than leave them
        // to silently take effect again if anything is ever wired back onto
        // those keys.
        if !defaults.bool(forKey: Keys.migrationRetiredToggleKeys) {
            defaults.removeObject(forKey: "macterm.eagerlyStartProjectTabs.enabled")
            defaults.removeObject(forKey: "macterm.session.terminateOnQuit")
            defaults.set(true, forKey: Keys.migrationRetiredToggleKeys)
        }
        // The old dim slider key is dead: the dim is the ghostty
        // `unfocused-split-opacity` and `unfocused-split-fill`.
        if !defaults.bool(forKey: Keys.migrationRetiredPaneDimKey) {
            defaults.removeObject(forKey: "macterm.pane.dimOpacity")
            defaults.set(true, forKey: Keys.migrationRetiredPaneDimKey)
        }
        // The old keys of the new tab and split folders, the scroll speed and
        // Shortcuts access are dead. The folders and the scroll speeds are
        // settings of `TerminalBehavior` now, with other keys, and Shortcuts
        // access is `macos-shortcuts`.
        if !defaults.bool(forKey: Keys.migrationRetiredGhosttyOwnedKeys) {
            defaults.removeObject(forKey: "macterm.terminal.scrollSpeed")
            defaults.removeObject(forKey: "macterm.tabs.newTabWorkingDirectory")
            defaults.removeObject(forKey: "macterm.panes.newSplitWorkingDirectory")
            defaults.removeObject(forKey: "macterm.intents.shortcutsAccess")
            defaults.set(true, forKey: Keys.migrationRetiredGhosttyOwnedKeys)
        }
        // Desktop widgets lost their size presets: a new one is always
        // `DesktopWidgetSpan.initial`, so Settings' default size is dead.
        if !defaults.bool(forKey: Keys.migrationRetiredWidgetDefaultSize) {
            defaults.removeObject(forKey: "macterm.desktopWidgets.defaultSize")
            defaults.set(true, forKey: Keys.migrationRetiredWidgetDefaultSize)
        }
        // Tabs are always named after the running program now; the toggle
        // that could pin the static shell / host name is gone, so its key
        // is dead.
        if !defaults.bool(forKey: Keys.migrationRetiredAutoNameTabs) {
            defaults.removeObject(forKey: "macterm.tabs.autoName")
            defaults.set(true, forKey: Keys.migrationRetiredAutoNameTabs)
        }
        // Project Insights needs Apple Intelligence as a whole now, so the
        // toggle of its summary is gone. The key `macterm.memory.summary` is
        // retired.
        if !defaults.bool(forKey: Keys.migrationRetiredMemorySummary) {
            defaults.removeObject(forKey: "macterm.memory.summary")
            defaults.set(true, forKey: Keys.migrationRetiredMemorySummary)
        }
        // A host's background reads go through its server over the host's
        // one connection, and make no login (0058). The Background SSH
        // connections switch is gone, so its key is dead. Removing it again
        // costs nothing, so no flag guards it.
        defaults.removeObject(forKey: "macterm.remote.backgroundSSHConnections")
        // The sidebar always shows its plus button and the New Tab button of
        // a project row (Ethan, issue 1361). The two toggles are gone, so
        // their keys are dead, with no flag for the same reason.
        defaults.removeObject(forKey: "macterm.sidebar.showNewProjectButton")
        defaults.removeObject(forKey: "macterm.sidebar.showProjectNewTabButton")
    }

    /// Reads the two-layer config preference. The single-path key came from the
    /// previous UI, where choosing a custom path replaced Ghostty's defaults.
    /// Keep that exact behavior when migrating it.
    static func readGhosttyConfigSelection(from defaults: UserDefaults) -> GhosttyConfigSelection {
        let hasCurrentValue = defaults.object(forKey: Keys.loadsDefaultGhosttyConfigFiles) != nil
            || defaults.object(forKey: Keys.customGhosttyConfigPaths) != nil
        if hasCurrentValue {
            return GhosttyConfigSelection(
                loadsDefaultFiles: defaults.object(forKey: Keys.loadsDefaultGhosttyConfigFiles) as? Bool ?? true,
                customPaths: defaults.stringArray(forKey: Keys.customGhosttyConfigPaths) ?? []
            )
        }
        guard let legacyPath = defaults.string(forKey: Keys.userGhosttyConfigPath) else {
            return .automatic
        }
        return GhosttyConfigSelection(
            loadsDefaultFiles: false,
            customPaths: legacyPath.isEmpty ? [] : [legacyPath]
        )
    }

    // MARK: - UserDefaults keys

    /// Every persisted setting, with its default and normalization. The
    /// plain strings at the bottom are keys nothing observes — read-through
    /// state and one-time migration flags — and stay raw.
    enum Keys {
        /// Foundation's key, not Macterm's: see `appLanguage`.
        static let appleLanguages = "AppleLanguages"
        static let autoTiling = PreferenceStorageKey("macterm.autoTiling.enabled", default: false)
        static let smoothScrolling = PreferenceStorageKey("macterm.terminal.smoothScrolling", default: true)
        static let snapScrollToRow = PreferenceStorageKey("macterm.terminal.snapScrollToRow", default: true)
        static let smoothCursor = PreferenceStorageKey("macterm.terminal.smoothCursor", default: false)
        static let cursorMorph = PreferenceStorageKey("macterm.terminal.cursorMorph", default: false)
        static let cursorTrail = PreferenceStorageKey("macterm.terminal.cursorTrail", default: false)
        static let animatedSplits = PreferenceStorageKey("macterm.terminal.animatedSplits", default: true)
        static let sidebarPeekStyle = PreferenceStorageKey("macterm.sidebar.presentation", default: SidebarPeekStyle.resizeTerminal)
        static let windowOpacity = PreferenceStorageKey("macterm.window.opacity", default: 0.8)
        static let terminalLightTheme = PreferenceStorageKey(
            "macterm.terminal.lightTheme", default: TerminalSettings.defaults.lightTheme, normalize: themeName(light: true)
        )
        static let terminalDarkTheme = PreferenceStorageKey(
            "macterm.terminal.darkTheme", default: TerminalSettings.defaults.darkTheme, normalize: themeName(light: false)
        )
        static let terminalFontFamily = PreferenceStorageKey(
            "macterm.terminal.fontFamily", default: TerminalSettings.defaults.fontFamily,
            normalize: TerminalSettings.normalized(fontFamily:)
        )

        static let terminalFontSize = PreferenceStorageKey("macterm.terminal.fontSize", default: TerminalSettings.defaults.fontSize) {
            min(max($0, TerminalSettings.fontSizeRange.lowerBound), TerminalSettings.fontSizeRange.upperBound)
        }

        static let terminalPaddingX = PreferenceStorageKey("macterm.terminal.paddingX", default: TerminalSettings.defaults.paddingX) {
            min(max($0, TerminalSettings.paddingRange.lowerBound), TerminalSettings.paddingRange.upperBound)
        }

        static let terminalPaddingY = PreferenceStorageKey("macterm.terminal.paddingY", default: TerminalSettings.defaults.paddingY) {
            min(max($0, TerminalSettings.paddingRange.lowerBound), TerminalSettings.paddingRange.upperBound)
        }

        static let terminalCursorShape = PreferenceStorageKey(
            "macterm.terminal.cursorShape", default: TerminalBehavior.defaults.cursorShape
        )
        static let terminalCursorBlink = PreferenceStorageKey(
            "macterm.terminal.cursorBlink", default: TerminalBehavior.defaults.cursorBlink
        )
        static let terminalOptionAsAlt = PreferenceStorageKey(
            "macterm.terminal.optionAsAlt", default: TerminalBehavior.defaults.optionAsAlt
        )
        static let terminalBellAttention = PreferenceStorageKey(
            "macterm.terminal.bellAttention", default: TerminalBehavior.defaults.bellAttention
        )
        static let terminalBellSound = PreferenceStorageKey("macterm.terminal.bellSound", default: TerminalBehavior.defaults.bellSound)
        static let terminalDimsUnfocusedSplits = PreferenceStorageKey(
            "macterm.terminal.dimsUnfocusedSplits", default: TerminalBehavior.defaults.dimsUnfocusedSplits
        )
        static let terminalNewTabFolder = PreferenceStorageKey(
            "macterm.terminal.newTabFolder", default: TerminalBehavior.defaults.newTabFolder
        )
        static let terminalNewSplitFolder = PreferenceStorageKey(
            "macterm.terminal.newSplitFolder", default: TerminalBehavior.defaults.newSplitFolder
        )
        static let terminalCopiesOnSelect = PreferenceStorageKey(
            "macterm.terminal.copiesOnSelect", default: TerminalBehavior.defaults.copiesOnSelect
        )
        static let terminalTrackpadScrollSpeed = PreferenceStorageKey(
            "macterm.terminal.trackpadScrollSpeed", default: TerminalBehavior.defaults.trackpadScrollSpeed
        ) {
            min(max($0, TerminalBehavior.trackpadScrollRange.lowerBound), TerminalBehavior.trackpadScrollRange.upperBound)
        }

        static let terminalWheelScrollSpeed = PreferenceStorageKey(
            "macterm.terminal.wheelScrollSpeed", default: TerminalBehavior.defaults.wheelScrollSpeed
        ) {
            min(max($0, TerminalBehavior.wheelScrollRange.lowerBound), TerminalBehavior.wheelScrollRange.upperBound)
        }

        static let terminalLineHeight = PreferenceStorageKey(
            "macterm.terminal.lineHeight", default: TerminalBehavior.defaults.lineHeight
        ) {
            min(max($0, TerminalBehavior.lineHeightRange.lowerBound), TerminalBehavior.lineHeightRange.upperBound)
        }

        static let terminalFontLigatures = PreferenceStorageKey(
            "macterm.terminal.fontLigatures", default: TerminalBehavior.defaults.fontLigatures
        )
        static let terminalFocusFollowsMouse = PreferenceStorageKey(
            "macterm.terminal.focusFollowsMouse", default: TerminalBehavior.defaults.focusFollowsMouse
        )
        static let terminalDisplayP3Colors = PreferenceStorageKey(
            "macterm.terminal.displayP3Colors", default: TerminalBehavior.defaults.displayP3Colors
        )
        static let hasCopiedTerminalSettings = "macterm.terminal.copiedWholeGhosttyConfig"
        static let copiedTerminalBehaviorFields = "macterm.terminal.copiedGhosttyConfigFields"
        static let hasCopiedConfirmCloseSurface = "macterm.closing.copiedGhosttyConfig"

        /// A stored theme name that is empty reads as the default, and a
        /// name that the bundle changed as the new name.
        private static func themeName(light: Bool) -> @Sendable (String) -> String {
            { name in
                guard name.trimmingCharacters(in: .whitespaces).isEmpty else {
                    return TerminalSettings.currentThemeName(name)
                }
                return light ? TerminalSettings.defaults.lightTheme : TerminalSettings.defaults.darkTheme
            }
        }

        static let windowBlurRadius = PreferenceStorageKey("macterm.window.blurRadius", default: 50)
        static let windowGlassEnabled = PreferenceStorageKey("macterm.window.glassEnabled", default: false)
        static let windowGlassStyle = PreferenceStorageKey("macterm.window.glassStyle", default: WindowGlassStyle.regular)
        static let adaptiveTerminalChromeEnabled = PreferenceStorageKey("macterm.window.adaptiveTerminalChromeEnabled", default: false)
        static let hideTitleBar = PreferenceStorageKey("macterm.window.hideTitleBar", default: false)
        static let appIconTheme = PreferenceStorageKey("macterm.window.appIconTheme", default: AppIconTheme.default)
        /// The retired Adaptive icon toggle (`readAppIconTheme`).
        static let legacyAdaptiveIcon = PreferenceStorageKey("macterm.window.adaptiveIcon", default: true)
        static let passthroughPrograms = PreferenceStorageKey("macterm.hotkey.passthroughPrograms", default: "")
        static let quickTerminalWidth = PreferenceStorageKey("macterm.quickTerminal.width", default: 0.6) {
            clampFraction($0, fallback: 0.6)
        }

        static let quickTerminalHeight = PreferenceStorageKey("macterm.quickTerminal.height", default: 0.5) {
            clampFraction($0, fallback: 0.5)
        }

        static let quickTerminalPositionMode = PreferenceStorageKey(
            "macterm.quickTerminal.positionMode", default: QuickTerminalAdjustMode.fixed
        )
        static let quickTerminalFixedX = PreferenceStorageKey("macterm.quickTerminal.fixedX", default: 0.5, normalize: clampUnitFraction)
        static let quickTerminalFixedY = PreferenceStorageKey("macterm.quickTerminal.fixedY", default: 0.5, normalize: clampUnitFraction)
        static let quickTerminalSizeMode = PreferenceStorageKey("macterm.quickTerminal.sizeMode", default: QuickTerminalAdjustMode.fixed)
        /// Halves of `quickTerminalDynamicSize` / `quickTerminalPosition`;
        /// read stored-only, since absence means "never resized / moved".
        static let quickTerminalDynamicWidth = PreferenceStorageKey("macterm.quickTerminal.dynamicWidth", default: 0.0)
        static let quickTerminalDynamicHeight = PreferenceStorageKey("macterm.quickTerminal.dynamicHeight", default: 0.0)
        static let quickTerminalPositionX = PreferenceStorageKey("macterm.quickTerminal.positionX", default: 0.0)
        static let quickTerminalPositionY = PreferenceStorageKey("macterm.quickTerminal.positionY", default: 0.0)
        /// Stored as the UUID string; absent means no selection.
        static let activeProjectID = PreferenceStorageKey("macterm.activeProjectID", default: "")
        static let tabIconSymbol = PreferenceStorageKey("macterm.sidebar.tabIcon", default: "terminal")
        static let scratchTabLifetime = PreferenceStorageKey("macterm.scratchTabs.closeAfterHours", default: ScratchTabLifetime.off)
        static let confirmCloseSurface = PreferenceStorageKey("macterm.closing.confirmCloseSurface", default: ConfirmCloseSurface.false)
        static let sidebarIconSize = PreferenceStorageKey("macterm.sidebar.iconSize", default: SidebarIconSize.medium)
        static let showTabSwitcherOverlay = PreferenceStorageKey("macterm.tabSwitcher.overlay", default: true)
        static let recentTabCandidates = PreferenceStorageKey(
            "macterm.tabs.recentTabCandidates", default: unlimitedRecentTabCandidates, normalize: clampRecentTabCandidates
        )
        static let defaultProjectColor = PreferenceStorageKey("macterm.projects.defaultColor", default: DefaultProjectColor.system)
        static let legacyAutoAssignProjectColors = PreferenceStorageKey("macterm.projects.autoAssignColors", default: false)
        static let projectMemory = PreferenceStorageKey("macterm.memory.enabled", default: false)
        static let legacyProjectMemoryPanelVisible = PreferenceStorageKey("macterm.memory.panelVisible", default: false)
        static let showSidebarTabPreview = PreferenceStorageKey("macterm.sidebar.tabPreview", default: true)
        static let reconnectRemotePanes = PreferenceStorageKey("macterm.remote.reconnectDroppedPanes", default: true)
        static let textFilePlacement = PreferenceStorageKey("macterm.textFiles.placement", default: TextFilePlacement.split)
        static let previewMarkdownFiles = PreferenceStorageKey("macterm.textFiles.previewMarkdown", default: true)
        /// The key of the "Offer to save passwords" toggle this replaced, so a
        /// user who switched that off finds the whole feature off, never on.
        static let passwordManagerEnabled = PreferenceStorageKey("macterm.passwords.offerToSave", default: true)
        static let passwordAutofillAuthentication = PreferenceStorageKey(
            "macterm.passwords.autofillAuthentication", default: PasswordAutofillAuthentication.untilLocked
        )
        static let peekSidebarWhenHidden = PreferenceStorageKey("macterm.sidebar.peekWhenHidden", default: false)
        static let sidebarWidth = PreferenceStorageKey("macterm.sidebar.width", default: defaultSidebarWidth) {
            clampSidebarWidth($0)
        }

        static let updateChannel = PreferenceStorageKey("macterm.updates.channel", default: UpdateChannel.bundleDefault)
        static let tabSwitcherVisibility = PreferenceStorageKey(
            "macterm.toolbar.tabSwitcherVisibility", default: TabSwitcherVisibility.whenMultiple
        )
        static let tabSwitcherPosition = PreferenceStorageKey("macterm.toolbar.tabSwitcherPosition", default: TabSwitcherPosition.trailing)
        static let showProjectInsightsButton = PreferenceStorageKey("macterm.toolbar.showProjectInsightsButton", default: true)
        static let copyModeKeymap = PreferenceStorageKey("macterm.copyMode.keymap", default: CopyModeKeymap.vim)

        static let loadsDefaultGhosttyConfigFiles = "macterm.ghostty.loadsDefaultConfigFiles"
        static let customGhosttyConfigPaths = "macterm.ghostty.customConfigPaths"
        /// Set once `addMactermConfigFileOnce` has run for this install.
        static let hasAddedMactermConfigFile = "macterm.ghostty.addedMactermConfigFile"
        /// Legacy single-path key. Read only for migration.
        static let userGhosttyConfigPath = "macterm.ghostty.userConfigPath"
        static let hasSeededFirstRun = "macterm.firstRun.seeded"
        static let endedV1Sessions = "macterm.v2.endedV1Sessions"
        static let whatsNewSeenVersion = "macterm.v2.whatsNewSeenVersion"
        static let endedV1HostSessions = "macterm.v2.endedV1HostSessions"
        static let remoteServerConsents = "macterm.remote.serverConsents"
        static let remoteServerDeclines = "macterm.remote.serverDeclines"
        static let remoteRoamingLink = "macterm.remote.roamingLink"
        static let lastLaunchedVersion = "macterm.lastLaunchedVersion"
        static let migrationV2GhosttyConfigOwned = "macterm.migration.v2_ghostty_config_owned"
        static let migrationRetiredToggleKeys = "macterm.migration.retired_toggle_keys"
        static let migrationRetiredPaneDimKey = "macterm.migration.retired_pane_dim_key"
        static let migrationRetiredGhosttyOwnedKeys = "macterm.migration.retired_ghostty_owned_keys"
        static let migrationRetiredWidgetDefaultSize = "macterm.migration.retired_widget_default_size"
        static let migrationRetiredAutoNameTabs = "macterm.migration.retired_auto_name_tabs"
        static let migrationRetiredMemorySummary = "macterm.migration.retired_memory_summary"
    }
}

// The enums `Preferences` persists by raw value. Declared here, beside the
// enums, because `PreferenceValue` is `Sendable` and a retroactive `Sendable`
// must live in the enum's own file.
extension SidebarPeekStyle: PreferenceValue {}
extension WindowGlassStyle: PreferenceValue {}
extension QuickTerminalAdjustMode: PreferenceValue {}
extension ScratchTabLifetime: PreferenceValue {}
extension SidebarIconSize: PreferenceValue {}
extension UpdateChannel: PreferenceValue {}
extension PasswordAutofillAuthentication: PreferenceValue {}
extension TabSwitcherVisibility: PreferenceValue {}
extension TabSwitcherPosition: PreferenceValue {}
extension TextFilePlacement: PreferenceValue {}
