/// ghostty's `confirm-close-surface`: `true` (ghostty's default) asks
/// before a close or a quit ends a running program, `false` (Macterm's
/// default) never asks, `always` asks at every close. Macterm's setting
/// (`Preferences.confirmCloseSurface`, Settings → General → Closing) writes
/// it in the overrides, so it wins over the ghostty config. Every close
/// guard reads the loaded config through
/// `ForegroundPolicy.needsConfirmClose` and `AppState.judgeClose`.
///
/// libghostty applies the key in `ghostty_surface_needs_confirm_quit`, and a
/// read-only surface always asks there. Macterm judges a pane itself only
/// for `true`, because the surface cannot see a remote program.
///
/// The raw values are ghostty's enum tag names.
enum ConfirmCloseSurface: String, CaseIterable, Identifiable {
    case `false`
    case `true`
    case always

    var id: String { rawValue }

    /// The choice in Settings, in the order of `allCases`.
    var displayName: String {
        switch self {
        case .false: String(localized: "Never", comment: "Ask before closing: never ask")
        case .true: String(localized: "When a program runs", comment: "Ask before closing: ask only when a program runs in the pane")
        case .always: String(localized: "Always")
        }
    }

    /// An enum key, so it arrives as a bare tag pointer (`.tag`).
    static let key = GhosttyConfigKey.tag("confirm-close-surface")

    /// A missing or unknown value means `true`, ghostty's default, so an
    /// unknown value never turns the warning off.
    static func resolve(configValue: String?) -> ConfirmCloseSurface {
        configValue.flatMap(ConfirmCloseSurface.init(rawValue:)) ?? .true
    }

    /// The value that keeps the user's question after Macterm's setting
    /// won: the last `confirm-close-surface` line of the root files of the
    /// user's ghostty config (`GhosttyConfigText`), nil when there is none
    /// or its value is not one of ghostty's. Macterm copies it one time
    /// (`Preferences.copyConfirmCloseSurfaceOnce`). A line in a
    /// `config-file` include is not seen, as for the font size.
    static func copied(userConfigText: String?) -> ConfirmCloseSurface? {
        guard let text = userConfigText else { return nil }
        return GhosttyConfigText.lastValue(of: "confirm-close-surface", inConfigText: text)
            .flatMap(ConfirmCloseSurface.init(rawValue:))
    }

    /// Whether the verdict depends on what runs in the pane, so that Macterm
    /// must judge a remote pane's state (and ask the host of a plain shell).
    /// For `false` and `always`, the surface's reading answers alone.
    var judgesPaneState: Bool {
        self == .true
    }
}

extension ConfirmCloseSurface: PreferenceValue {}
