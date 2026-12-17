import GhosttyKit

/// Ghostty's `notify-on-command-finish` keys: when a finished command tells
/// the user, how, and after which run time. The rules are those of
/// Ghostty.app (`Ghostty.App.commandFinished`). `Pane` applies them to every
/// finished command, local and remote, because the session and not the
/// surface reports the end of a command.
///
/// The values of a new instance are ghostty's defaults. Macterm's own
/// defaults are lines of `MactermConfig.defaults`.
struct CommandFinishNotification: Equatable {
    /// The raw values are ghostty's enum tag names.
    enum Condition: String {
        case never
        case unfocused
        case always
    }

    /// The bit layout of ghostty's packed `NotifyOnCommandFinishAction`.
    struct Action: OptionSet {
        let rawValue: CUnsignedInt
        static let bell = Action(rawValue: 1 << 0)
        static let notify = Action(rawValue: 1 << 1)
    }

    var condition: Condition = .never
    var action: Action = .bell
    var after: Duration = .seconds(5)

    static let conditionKey = GhosttyConfigKey.tag("notify-on-command-finish")
    static let actionKey = GhosttyConfigKey.packed("notify-on-command-finish-action")
    static let afterKey = GhosttyConfigKey.duration("notify-on-command-finish-after")

    /// What the end of a command that ran for `duration` does. `isFocused`:
    /// the user looks at its pane. A command as long as `after` counts.
    func actions(duration: Duration, isFocused: Bool) -> Action {
        switch condition {
        case .never: return []
        case .unfocused: if isFocused { return [] }
        case .always: break
        }
        return duration >= after ? action : []
    }
}

extension CommandFinishNotification {
    /// The keys of a finalized config. A key that does not read keeps
    /// ghostty's default.
    init(config: ghostty_config_t) {
        self.init()
        if let value = Self.conditionKey.read(from: config).flatMap(Condition.init(rawValue:)) { condition = value }
        if let value = Self.actionKey.read(from: config) { action = Action(rawValue: value) }
        if let value = Self.afterKey.read(from: config) { after = value }
    }
}
