import Foundation

extension Preferences {
    /// Each preference that is a key of `settings.yaml`. A preference that is
    /// not here is in UserDefaults: `PreferencesInFileTests` has the list of
    /// those, with the reason, and fails for a preference in neither.
    @MainActor
    enum InFile {
        static let autoTiling = FilePreference("general.auto-tile", \.autoTilingEnabled, old: Keys.autoTiling)
        static let tabIconSymbol = FilePreference("general.sidebar-tab-icon", \.tabIconSymbol, old: Keys.tabIconSymbol)
        static let sidebarIconSize = FilePreference("general.sidebar-icon-size", \.sidebarIconSize, old: Keys.sidebarIconSize)
        static let showSidebarTabPreview = FilePreference(
            "general.sidebar-tab-preview",
            \.showSidebarTabPreview,
            old: Keys.showSidebarTabPreview
        )
        static let peekSidebarWhenHidden = FilePreference("general.sidebar-peek", \.peekSidebarWhenHidden, old: Keys.peekSidebarWhenHidden)
        static let sidebarPeekStyle = FilePreference("general.sidebar-peek-style", \.sidebarPeekStyle, old: Keys.sidebarPeekStyle)
        static let scratchTabLifetime = FilePreference("general.scratch-tab-lifetime", \.scratchTabLifetime, old: Keys.scratchTabLifetime)
        static let confirmCloseSurface = FilePreference("general.confirm-close", \.confirmCloseSurface, old: Keys.confirmCloseSurface)
        static let textFilePlacement = FilePreference("general.open-text-files", \.textFilePlacement, old: Keys.textFilePlacement)
        static let previewMarkdownFiles = FilePreference("general.preview-markdown", \.previewMarkdownFiles, old: Keys.previewMarkdownFiles)
        static let defaultProjectColor = FilePreference(
            "general.default-project-color",
            \.defaultProjectColor,
            old: Keys.defaultProjectColor
        )
        static let reconnectRemotePanes = FilePreference(
            "general.reconnect-remote-panes",
            \.reconnectRemotePanes,
            old: Keys.reconnectRemotePanes
        )
        static let copyModeKeymap = FilePreference("general.copy-mode-keys", \.copyModeKeymap, old: Keys.copyModeKeymap)
        static let windowOpacity = FilePreference("appearance.window-opacity", \.windowOpacity, old: Keys.windowOpacity)
        static let windowBlurRadius = FilePreference("appearance.blur", \.windowBlurRadius, old: Keys.windowBlurRadius)
        static let windowGlassEnabled = FilePreference("appearance.glass", \.windowGlassEnabled, old: Keys.windowGlassEnabled)
        static let windowGlassStyle = FilePreference("appearance.glass-style", \.windowGlassStyle, old: Keys.windowGlassStyle)
        static let adaptiveTerminalChromeEnabled = FilePreference(
            "appearance.adaptive-background",
            \.adaptiveTerminalChromeEnabled,
            old: Keys.adaptiveTerminalChromeEnabled
        )
        static let hideTitleBar = FilePreference("appearance.hide-title-bar", \.hideTitleBar, old: Keys.hideTitleBar)
        static let appIconTheme = FilePreference("appearance.app-icon", \.appIconTheme, old: Keys.appIconTheme)
        static let tabSwitcherVisibility = FilePreference(
            "appearance.tab-switcher",
            \.tabSwitcherVisibility,
            old: Keys.tabSwitcherVisibility
        )
        static let tabSwitcherPosition = FilePreference(
            "appearance.tab-switcher-position",
            \.tabSwitcherPosition,
            old: Keys.tabSwitcherPosition
        )
        static let showTabSwitcherOverlay = FilePreference(
            "appearance.recent-tab-overlay",
            \.showTabSwitcherOverlay,
            old: Keys.showTabSwitcherOverlay
        )
        static let recentTabCandidates = FilePreference(
            "appearance.recent-tab-count", \.recentTabCandidates, old: Keys.recentTabCandidates,
            decode: {
                switch $0 {
                case let .integer(count): count
                case .text: Preferences.unlimitedRecentTabCandidates
                default: nil
                }
            },
            encode: { count, _ in count == Preferences.unlimitedRecentTabCandidates ? .text("all") : .integer(count) }
        )
        static let showProjectInsightsButton = FilePreference(
            "appearance.project-insights-button",
            \.showProjectInsightsButton,
            old: Keys.showProjectInsightsButton
        )
        static let terminalLightTheme = FilePreference("terminal.light-theme", \.terminalLightTheme, old: Keys.terminalLightTheme)
        static let terminalDarkTheme = FilePreference("terminal.dark-theme", \.terminalDarkTheme, old: Keys.terminalDarkTheme)
        static let terminalFontFamily = FilePreference(
            "terminal.font-family", \.terminalFontFamily, old: Keys.terminalFontFamily,
            decode: { if case let .list(names) = $0 { names.first ?? "" } else { nil } },
            encode: { name, current in
                guard case let .list(names) = current, !name.isEmpty else { return .list([]) }
                return .list([name] + names.dropFirst().filter { $0 != name })
            }
        )
        static let terminalFontSize = FilePreference("terminal.font-size", \.terminalFontSize, old: Keys.terminalFontSize)
        static let terminalPaddingX = FilePreference("terminal.padding-x", \.terminalPaddingX, old: Keys.terminalPaddingX)
        static let terminalPaddingY = FilePreference("terminal.padding-y", \.terminalPaddingY, old: Keys.terminalPaddingY)
        static let terminalCursorShape = FilePreference("terminal.cursor-shape", \.terminalCursorShape, old: Keys.terminalCursorShape)
        static let terminalCursorBlink = FilePreference(
            "terminal.cursor-blink", \.terminalCursorBlink, old: Keys.terminalCursorBlink,
            decode: {
                switch $0 {
                case let .bool(blinks): blinks ? .on : .off
                case .text: .default
                default: nil
                }
            },
            encode: { blink, _ in blink == .default ? nil : .bool(blink == .on) }
        )
        static let terminalOptionAsAlt = FilePreference("terminal.option-as-alt", \.terminalOptionAsAlt, old: Keys.terminalOptionAsAlt)
        static let terminalBellAttention = FilePreference(
            "terminal.bell",
            word: "attention",
            \.terminalBellAttention,
            old: Keys.terminalBellAttention
        )
        static let terminalBellSound = FilePreference("terminal.bell", word: "sound", \.terminalBellSound, old: Keys.terminalBellSound)
        static let terminalDimsUnfocusedSplits = FilePreference(
            "terminal.dim-unfocused-splits",
            \.terminalDimsUnfocusedSplits,
            old: Keys.terminalDimsUnfocusedSplits
        )
        static let terminalNewTabFolder = FilePreference("terminal.new-tab-folder", \.terminalNewTabFolder, old: Keys.terminalNewTabFolder)
        static let terminalNewSplitFolder = FilePreference(
            "terminal.new-split-folder",
            \.terminalNewSplitFolder,
            old: Keys.terminalNewSplitFolder
        )
        static let terminalCopiesOnSelect = FilePreference(
            "terminal.copy-on-select",
            \.terminalCopiesOnSelect,
            old: Keys.terminalCopiesOnSelect
        )
        static let terminalTrackpadScrollSpeed = FilePreference(
            "terminal.trackpad-speed",
            \.terminalTrackpadScrollSpeed,
            old: Keys.terminalTrackpadScrollSpeed
        )
        static let terminalWheelScrollSpeed = FilePreference(
            "terminal.mouse-wheel-speed",
            \.terminalWheelScrollSpeed,
            old: Keys.terminalWheelScrollSpeed
        )
        static let terminalLineHeight = FilePreference("terminal.line-height", \.terminalLineHeight, old: Keys.terminalLineHeight)
        static let terminalFontLigatures = FilePreference(
            "terminal.font-ligatures",
            \.terminalFontLigatures,
            old: Keys.terminalFontLigatures
        )
        static let terminalFocusFollowsMouse = FilePreference(
            "terminal.focus-follows-mouse",
            \.terminalFocusFollowsMouse,
            old: Keys.terminalFocusFollowsMouse
        )
        static let terminalDisplayP3Colors = FilePreference(
            "terminal.display-p3-colors",
            \.terminalDisplayP3Colors,
            old: Keys.terminalDisplayP3Colors
        )
        static let smoothScrolling = FilePreference("animations.smooth-scrolling", \.smoothScrolling, old: Keys.smoothScrolling)
        static let snapScrollToRow = FilePreference("animations.whole-rows", \.snapScrollToRow, old: Keys.snapScrollToRow)
        static let smoothCursor = FilePreference("animations.smooth-cursor", \.smoothCursor, old: Keys.smoothCursor)
        static let cursorMorph = FilePreference("animations.cursor-morph", \.cursorMorph, old: Keys.cursorMorph)
        static let cursorTrail = FilePreference("animations.cursor-trail", \.cursorTrail, old: Keys.cursorTrail)
        static let animatedSplits = FilePreference("animations.splits", \.animatedSplits, old: Keys.animatedSplits)
        static let quickTerminalWidth = FilePreference("quick-terminal.width", \.quickTerminalWidthFraction, old: Keys.quickTerminalWidth)
        static let quickTerminalHeight = FilePreference(
            "quick-terminal.height",
            \.quickTerminalHeightFraction,
            old: Keys.quickTerminalHeight
        )
        static let quickTerminalSizeMode = FilePreference(
            "quick-terminal.size-mode",
            \.quickTerminalSizeMode,
            old: Keys.quickTerminalSizeMode
        )
        static let quickTerminalPositionMode = FilePreference(
            "quick-terminal.position-mode",
            \.quickTerminalPositionMode,
            old: Keys.quickTerminalPositionMode
        )
        static let quickTerminalFixedX = FilePreference("quick-terminal.x", \.quickTerminalFixedX, old: Keys.quickTerminalFixedX)
        static let quickTerminalFixedY = FilePreference(
            "quick-terminal.y", \.quickTerminalFixedY, old: Keys.quickTerminalFixedY,
            decode: { if case let .number(value) = $0 { fromOtherEnd(value) } else { nil } },
            encode: { value, _ in .number(fromOtherEnd(value)) }
        )
        static let projectMemory = FilePreference("intelligence.project-insights", \.projectMemory, old: Keys.projectMemory)
        static let passwordManagerEnabled = FilePreference(
            "passwords.offer-to-save",
            \.passwordManagerEnabled,
            old: Keys.passwordManagerEnabled
        )

        static let passthroughPrograms = FilePreference(
            "keys.passthrough-programs",
            \.passthroughPrograms,
            old: Keys.passthroughPrograms,
            decode: { if case let .list(names) = $0 { names.joined(separator: ", ") } else { nil } },
            encode: { text, _ in .list(KeybindPassthrough.typedNames(in: text)) }
        )

        static let all: [AnyFilePreference] = [
            AnyFilePreference(autoTiling),
            AnyFilePreference(tabIconSymbol),
            AnyFilePreference(sidebarIconSize),
            AnyFilePreference(showSidebarTabPreview),
            AnyFilePreference(peekSidebarWhenHidden),
            AnyFilePreference(sidebarPeekStyle),
            AnyFilePreference(scratchTabLifetime),
            AnyFilePreference(confirmCloseSurface),
            AnyFilePreference(textFilePlacement),
            AnyFilePreference(previewMarkdownFiles),
            AnyFilePreference(defaultProjectColor),
            AnyFilePreference(reconnectRemotePanes),
            AnyFilePreference(copyModeKeymap),
            AnyFilePreference(windowOpacity),
            AnyFilePreference(windowBlurRadius),
            AnyFilePreference(windowGlassEnabled),
            AnyFilePreference(windowGlassStyle),
            AnyFilePreference(adaptiveTerminalChromeEnabled),
            AnyFilePreference(hideTitleBar),
            AnyFilePreference(appIconTheme),
            AnyFilePreference(tabSwitcherVisibility),
            AnyFilePreference(tabSwitcherPosition),
            AnyFilePreference(showTabSwitcherOverlay),
            AnyFilePreference(recentTabCandidates),
            AnyFilePreference(showProjectInsightsButton),
            AnyFilePreference(terminalLightTheme),
            AnyFilePreference(terminalDarkTheme),
            AnyFilePreference(terminalFontFamily),
            AnyFilePreference(terminalFontSize),
            AnyFilePreference(terminalPaddingX),
            AnyFilePreference(terminalPaddingY),
            AnyFilePreference(terminalCursorShape),
            AnyFilePreference(terminalCursorBlink),
            AnyFilePreference(terminalOptionAsAlt),
            AnyFilePreference(terminalBellAttention),
            AnyFilePreference(terminalBellSound),
            AnyFilePreference(terminalDimsUnfocusedSplits),
            AnyFilePreference(terminalNewTabFolder),
            AnyFilePreference(terminalNewSplitFolder),
            AnyFilePreference(terminalCopiesOnSelect),
            AnyFilePreference(terminalTrackpadScrollSpeed),
            AnyFilePreference(terminalWheelScrollSpeed),
            AnyFilePreference(terminalLineHeight),
            AnyFilePreference(terminalFontLigatures),
            AnyFilePreference(terminalFocusFollowsMouse),
            AnyFilePreference(terminalDisplayP3Colors),
            AnyFilePreference(smoothScrolling),
            AnyFilePreference(snapScrollToRow),
            AnyFilePreference(smoothCursor),
            AnyFilePreference(cursorMorph),
            AnyFilePreference(cursorTrail),
            AnyFilePreference(animatedSplits),
            AnyFilePreference(quickTerminalWidth),
            AnyFilePreference(quickTerminalHeight),
            AnyFilePreference(quickTerminalSizeMode),
            AnyFilePreference(quickTerminalPositionMode),
            AnyFilePreference(quickTerminalFixedX),
            AnyFilePreference(quickTerminalFixedY),
            AnyFilePreference(projectMemory),
            AnyFilePreference(passwordManagerEnabled),
            AnyFilePreference(passthroughPrograms),
        ]

        /// The font names and the paddings that the properties do not hold
        /// (`TerminalSettings.OnlyInFile`).
        static let fallbackFonts = key("terminal.font-family")
        static let styleFonts = ["bold", "italic", "bold-italic"].map { key("terminal.font-family-\($0)") }
        static let paddingX = key("terminal.padding-x")
        static let paddingY = key("terminal.padding-y")

        private static func key(_ path: String) -> SettingsKey {
            guard let key = SettingsKey.all.first(where: { $0.path == path }) else {
                preconditionFailure("\(path) is not in SettingsKey.all")
            }
            return key
        }

        /// The file has 0 at the top, as Settings shows it, and the property
        /// has 0 at the bottom.
        private static func fromOtherEnd(_ value: Double) -> Double {
            ((1 - value) * 10000).rounded() / 10000
        }
    }
}

// The words of the choices. A word is in the files of users: never rename
// one.

extension SidebarIconSize: SettingsWord {}
extension TextFilePlacement: SettingsWord {}
extension CopyModeKeymap: SettingsWord {}
extension DefaultProjectColor: SettingsWord {}
extension WindowGlassStyle: SettingsWord {}
extension TabSwitcherPosition: SettingsWord {}
extension QuickTerminalAdjustMode: SettingsWord {}
extension OptionAsAlt: SettingsWord {
    /// The raw value is ghostty's.
    var settingsWord: String? {
        switch self {
        case .both: "both"
        case .left: "left"
        case .right: "right"
        case .off: "off"
        }
    }
}

extension WorkingFolder: SettingsWord {}

extension CursorShape: SettingsWord {
    var settingsWord: String? { self == .default ? nil : rawValue }
}

extension SidebarPeekStyle: SettingsWord {
    var settingsWord: String? {
        switch self {
        case .resizeTerminal: "resize-terminal"
        case .overlayTerminal: "overlay-terminal"
        }
    }
}

extension ScratchTabLifetime: SettingsWord {
    var settingsWord: String? { self == .off ? "off" : "\(rawValue)h" }
}

extension ConfirmCloseSurface: SettingsWord {
    var settingsWord: String? {
        switch self {
        case .false: "never"
        case .true: "when-running"
        case .always: "always"
        }
    }
}

extension AppIconTheme: SettingsWord {
    var settingsWord: String? { self == .fromYourTheme ? "from-your-theme" : rawValue }
}

extension TabSwitcherVisibility: SettingsWord {
    var settingsWord: String? { self == .whenMultiple ? "when-multiple" : rawValue }
}
