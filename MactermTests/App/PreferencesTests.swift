import Foundation
@testable import Macterm
import Testing

/// Regression guard: the test suite runs hosted inside the debug app, so
/// `UserDefaults.standard` here is the developer's real
/// `com.thdxg.macterm.debug` domain. `Preferences.shared` must be backed by
/// an ephemeral side suite under test — if it ever falls back to `.standard`,
/// every test that touches a preference (even indirectly) would overwrite the
/// developer's live app state.
@MainActor
struct PreferencesTests {
    /// Unlimited by default, so introducing the limit changes nothing about
    /// how far Recent Tab reaches on an existing install.
    @Test
    func recent_tab_candidates_default_to_unlimited_and_round_trip() {
        let prior = Preferences.shared.recentTabCandidates
        defer { Preferences.shared.recentTabCandidates = prior }

        #expect(Preferences.shared.recentTabCandidates == Preferences.unlimitedRecentTabCandidates)
        Preferences.shared.recentTabCandidates = 8
        #expect(Preferences.defaults.object(forKey: Preferences.Keys.recentTabCandidates.name) as? Int == 8)
        Preferences.shared.recentTabCandidates = Preferences.unlimitedRecentTabCandidates
        #expect(
            Preferences.defaults.object(forKey: Preferences.Keys.recentTabCandidates.name) as? Int
                == Preferences.unlimitedRecentTabCandidates
        )
    }

    @Test
    func scratch_tab_lifetime_is_off_by_default_and_round_trips() {
        let prior = Preferences.shared.scratchTabLifetime
        defer { Preferences.shared.scratchTabLifetime = prior }

        #expect(Preferences.Keys.scratchTabLifetime.defaultValue == .off)
        #expect(ScratchTabLifetime.off.duration == nil)
        #expect(ScratchTabLifetime.allCases.compactMap(\.duration) == [3, 6, 12, 24].map { $0 * 3600 })
        Preferences.shared.scratchTabLifetime = .twelveHours
        #expect(Preferences.defaults.object(forKey: Preferences.Keys.scratchTabLifetime.name) as? Int == 12)
        #expect(Preferences.Keys.scratchTabLifetime.read(Preferences.defaults) == .twelveHours)
    }

    @Test
    func sidebar_peek_style_round_trips() {
        let prior = Preferences.shared.sidebarPeekStyle
        defer { Preferences.shared.sidebarPeekStyle = prior }

        Preferences.shared.sidebarPeekStyle = .overlayTerminal
        #expect(Preferences.defaults.string(forKey: Preferences.Keys.sidebarPeekStyle.name) == "overlay_on_hover")

        Preferences.shared.sidebarPeekStyle = .resizeTerminal
        #expect(Preferences.defaults.string(forKey: Preferences.Keys.sidebarPeekStyle.name) == "resize_content")
    }

    @Test
    func reconnect_remote_panes_defaults_on_and_round_trips() {
        let prior = Preferences.shared.reconnectRemotePanes
        defer { Preferences.shared.reconnectRemotePanes = prior }

        // Fresh (wiped) test suite → the default is on.
        #expect(Preferences.shared.reconnectRemotePanes)

        Preferences.shared.reconnectRemotePanes = false
        #expect(Preferences.defaults.object(forKey: Preferences.Keys.reconnectRemotePanes.name) as? Bool == false)
    }

    @Test
    func sidebar_tab_preview_defaults_on_and_round_trips() {
        let prior = Preferences.shared.showSidebarTabPreview
        defer { Preferences.shared.showSidebarTabPreview = prior }

        // Fresh (wiped) test suite → the preview is on.
        #expect(Preferences.shared.showSidebarTabPreview)

        Preferences.shared.showSidebarTabPreview = false
        #expect(Preferences.defaults.object(forKey: Preferences.Keys.showSidebarTabPreview.name) as? Bool == false)
    }

    @Test
    func project_insights_button_defaults_on_and_round_trips() {
        let prior = Preferences.shared.showProjectInsightsButton
        defer { Preferences.shared.showProjectInsightsButton = prior }

        // Fresh (wiped) test suite → the toolbar shows the button.
        #expect(Preferences.shared.showProjectInsightsButton)

        Preferences.shared.showProjectInsightsButton = false
        #expect(Preferences.defaults.object(forKey: Preferences.Keys.showProjectInsightsButton.name) as? Bool == false)
    }

    /// The toggles of the sidebar's plus button and of the New Tab button of
    /// a project row are gone (issue 1361). A launch removes what they stored.
    @Test
    func a_launch_removes_the_stored_values_of_the_sidebar_button_toggles() {
        let suite = IsolatedDefaults.make()
        let keys = ["macterm.sidebar.showNewProjectButton", "macterm.sidebar.showProjectNewTabButton"]
        for key in keys {
            suite.set(false, forKey: key)
        }

        Preferences.runOneTimeMigrations(defaults: suite)

        for key in keys {
            #expect(suite.object(forKey: key) == nil)
        }
    }

    @Test
    func preview_markdown_files_defaults_on_and_round_trips() {
        let prior = Preferences.shared.previewMarkdownFiles
        defer { Preferences.shared.previewMarkdownFiles = prior }

        // Fresh (wiped) test suite → a Markdown file opens in a Markdown pane.
        #expect(Preferences.shared.previewMarkdownFiles)

        Preferences.shared.previewMarkdownFiles = false
        #expect(Preferences.defaults.object(forKey: Preferences.Keys.previewMarkdownFiles.name) as? Bool == false)
    }

    @Test
    func shared_writes_do_not_reach_the_standard_defaults_domain() {
        let sentinel = UUID()
        let prior = Preferences.shared.activeProjectID
        defer { Preferences.shared.activeProjectID = prior }

        Preferences.shared.activeProjectID = sentinel

        let standardValue = UserDefaults.standard.string(forKey: Preferences.Keys.activeProjectID.name)
        #expect(standardValue != sentinel.uuidString)
    }

    /// The original leak: `AppState.selectProject` persists the active project
    /// ID through `Preferences.shared` and pushes it onto the project-recency
    /// list, so seeding a throwaway project in a test used to leave the
    /// developer's app pointing at a dangling UUID ("No project selected" on
    /// next launch) and flush their real recency stack with test UUIDs.
    @Test
    func selectProject_does_not_persist_to_the_standard_defaults_domain() {
        let prior = Preferences.shared.activeProjectID
        defer { Preferences.shared.activeProjectID = prior }

        // Every file of the test model is in a temp folder, so this never
        // reads or writes the developer's real files (tempdir-injection rule).
        let state = TestModel.appState()
        let project = TestModel.project(state, name: "throwaway")

        #expect(Preferences.shared.activeProjectID == project.id)
        let standardValue = UserDefaults.standard.string(forKey: Preferences.Keys.activeProjectID.name)
        #expect(standardValue != project.id.uuidString)
        let standardRecency = UserDefaults.standard.stringArray(forKey: "macterm.projectRecency") ?? []
        #expect(!standardRecency.contains(project.id.uuidString))
    }

    /// The persisted sidebar width is fed straight to
    /// `NSSplitView.setPosition` at launch, so it has to land inside the
    /// column's own bounds: an absent key (never dragged) and a stale value
    /// from a build with different bounds both fall back to the default.
    @Test
    func sidebar_width_is_clamped_to_the_column_bounds() {
        let range = Preferences.sidebarWidthRange
        #expect(Preferences.defaultSidebarWidth == 220)
        #expect(Preferences.clampSidebarWidth(nil) == Preferences.defaultSidebarWidth)
        #expect(Preferences.clampSidebarWidth(0) == Preferences.defaultSidebarWidth)
        #expect(Preferences.clampSidebarWidth(range.lowerBound - 40) == range.lowerBound)
        #expect(Preferences.clampSidebarWidth(range.upperBound + 40) == range.upperBound)
        #expect(Preferences.clampSidebarWidth(213.5) == 213.5)
    }

    @Test
    func ghostty_config_defaults_to_automatic_loading() {
        let defaults = IsolatedDefaults.make()

        #expect(Preferences.readGhosttyConfigSelection(from: defaults) == .automatic)
    }

    @Test
    func ghostty_config_reads_current_layered_preferences() {
        let defaults = IsolatedDefaults.make()
        defaults.set(false, forKey: Preferences.Keys.loadsDefaultGhosttyConfigFiles)
        defaults.set(["/one", "/two"], forKey: Preferences.Keys.customGhosttyConfigPaths)

        #expect(Preferences.readGhosttyConfigSelection(from: defaults) == GhosttyConfigSelection(
            loadsDefaultFiles: false,
            customPaths: ["/one", "/two"]
        ))
    }

    @Test(arguments: ["", "/legacy/config.ghostty"])
    func ghostty_config_migrates_legacy_custom_only_mode(path: String) {
        let defaults = IsolatedDefaults.make()
        defaults.set(path, forKey: Preferences.Keys.userGhosttyConfigPath)

        #expect(Preferences.readGhosttyConfigSelection(from: defaults) == GhosttyConfigSelection(
            loadsDefaultFiles: false,
            customPaths: path.isEmpty ? [] : [path]
        ))
    }

    /// A new user gets From Your Theme.
    @Test
    func app_icon_theme_defaults_to_from_your_theme() {
        let defaults = IsolatedDefaults.make()
        #expect(Preferences.readAppIconTheme(from: defaults) == .fromYourTheme)
    }

    /// The old Adaptive icon toggle maps once: off is Original, on is From
    /// Your Theme. The old key is gone after the read.
    @Test(arguments: [(false, AppIconTheme.original), (true, AppIconTheme.fromYourTheme)])
    func app_icon_theme_maps_the_old_toggle(adaptive: Bool, theme: AppIconTheme) {
        let defaults = IsolatedDefaults.make()
        defaults.set(adaptive, forKey: Preferences.Keys.legacyAdaptiveIcon.name)

        #expect(Preferences.readAppIconTheme(from: defaults) == theme)
        #expect(defaults.object(forKey: Preferences.Keys.legacyAdaptiveIcon.name) == nil)
        #expect(Preferences.readAppIconTheme(from: defaults) == theme)
    }

    /// A stored theme wins over the old toggle, and a name that this build
    /// does not know reads as From Your Theme.
    @Test
    func app_icon_theme_keeps_a_stored_name() {
        let defaults = IsolatedDefaults.make()
        defaults.set("black", forKey: Preferences.Keys.appIconTheme.name)
        defaults.set(false, forKey: Preferences.Keys.legacyAdaptiveIcon.name)
        #expect(Preferences.readAppIconTheme(from: defaults) == .black)

        defaults.set("midnight", forKey: Preferences.Keys.appIconTheme.name)
        #expect(Preferences.readAppIconTheme(from: defaults) == .fromYourTheme)

        // A name from a later build, and the old toggle off from before it.
        defaults.set(false, forKey: Preferences.Keys.legacyAdaptiveIcon.name)
        #expect(Preferences.readAppIconTheme(from: defaults) == .fromYourTheme)
    }

    /// The old Auto-assign project colors toggle maps once: on is Random,
    /// off is System. A stored choice wins over it.
    @Test
    func default_project_color_maps_the_old_toggle() {
        let key = Preferences.Keys.defaultProjectColor
        let legacy = Preferences.Keys.legacyAutoAssignProjectColors
        #expect(key.name == "macterm.projects.defaultColor")
        #expect(legacy.name == "macterm.projects.autoAssignColors")

        for (toggle, choice) in [(true, DefaultProjectColor.random), (false, .system)] {
            let defaults = IsolatedDefaults.make()
            defaults.set(toggle, forKey: legacy.name)
            #expect(Preferences.readDefaultProjectColor(from: defaults) == choice)
            #expect(defaults.object(forKey: legacy.name) == nil)
            #expect(Preferences.readDefaultProjectColor(from: defaults) == choice)
        }

        let defaults = IsolatedDefaults.make()
        #expect(Preferences.readDefaultProjectColor(from: defaults) == .system)
        defaults.set("green", forKey: key.name)
        defaults.set(true, forKey: legacy.name)
        #expect(Preferences.readDefaultProjectColor(from: defaults) == .green)
        defaults.set("cyan", forKey: key.name)
        #expect(Preferences.readDefaultProjectColor(from: defaults) == .system)
    }

    /// The keys are stored names: never rename one.
    @Test
    func app_icon_theme_keys_are_stable() {
        #expect(Preferences.Keys.appIconTheme.name == "macterm.window.appIconTheme")
        #expect(Preferences.Keys.legacyAdaptiveIcon.name == "macterm.window.adaptiveIcon")
    }

    /// Two runs at the same time must not share the test domain: the run
    /// holds the lock of its slot, and the domain has the slot in its name.
    @Test
    func domain_has_the_slot_that_this_run_holds() {
        #expect(Preferences.domainName == "\(appBundleID).tests.\(Preferences.testRunSlot)")

        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-tests-defaults-\(Preferences.testRunSlot).lock").path
        let descriptor = open(path, O_RDWR | O_CLOEXEC)
        #expect(descriptor >= 0)
        defer { close(descriptor) }
        #expect(flock(descriptor, LOCK_EX | LOCK_NB) != 0)
    }
}
