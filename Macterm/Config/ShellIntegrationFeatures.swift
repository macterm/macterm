import Foundation

/// The user's `shell-integration-features`, for the one-time move of the
/// Ghostty config (`GhosttyMove`). In Macterm the key has one value
/// (`MactermConfig.overridesBody`).
enum ShellIntegrationFeatures {
    /// The bool literals ghostty's `parseBool` accepts (`src/cli/args.zig`).
    private static let trueLiterals = GhosttyConfigText.trueLiterals
    private static let falseLiterals = GhosttyConfigText.falseLiterals

    /// The user's effective `shell-integration-features` value in raw ghostty
    /// config text. See `GhosttyConfigText.lastValue` for the semantics
    /// (last occurrence wins, empty resets to the default, comments skipped).
    static func userValue(inConfigText text: String) -> String? {
        GhosttyConfigText.lastValue(of: "shell-integration-features", inConfigText: text)
    }

    /// ghostty's own defaults for the features it knows, read off
    /// `ghostty +show-config --default` on the pinned build:
    /// `cursor,no-sudo,title,no-ssh-env,no-ssh-terminfo,path`. Needed because
    /// "the user didn't mention this flag" is not the same answer for every
    /// flag — notably `ssh-terminfo` is OFF unless asked for.
    private static let featureDefaults: [String: Bool] = [
        "cursor": true, "sudo": false, "title": true,
        "ssh-env": false, "ssh-terminfo": false, "path": true,
    ]

    /// Whether `feature` is on in the USER's ghostty config, falling back to
    /// ghostty's own default when they never mention it. Last mention wins and
    /// a `no-` prefix turns it off, matching libghostty's left-to-right
    /// per-flag application; a bool literal (valid only as the entire value)
    /// flips everything at once.
    static func isEnabled(_ feature: String, inConfigText text: String?) -> Bool {
        let fallback = featureDefaults[feature] ?? false
        guard let text, let value = userValue(inConfigText: text) else { return fallback }
        if trueLiterals.contains(value) { return true }
        if falseLiterals.contains(value) { return false }
        var enabled = fallback
        for part in value.split(separator: ",") {
            let flag = part.trimmingCharacters(in: .whitespaces)
            if flag == feature { enabled = true }
            if flag == "no-\(feature)" { enabled = false }
        }
        return enabled
    }
}
