import Foundation

/// What's New in Macterm (design 019 §6): one Markdown file for each
/// language in the app (`WhatsNew/<language>/WhatsNew.md`), with the clips
/// that the files share (`WhatsNew/clips`). A pane shows it by the name
/// `Pane.whatsNewFile`, never by a path, so a model or a layout file does not
/// keep a path into one build of the app.
///
/// The file is replaced when a later version has news. Then `version` goes
/// up, and the file opens one time at the next launch.
enum WhatsNew {
    /// The version of the content. Increase it when the file has news that
    /// opens at the next launch.
    static let version = 1

    /// The languages that have a file. English first: it is the fallback.
    static let languages = ["en", "ko", "zh-Hans"]

    /// The language of the file, as Foundation picks the language of the
    /// app: the first of the user's languages that has a file.
    static func language(preferences: [String]? = nil) -> String {
        Bundle.preferredLocalizations(from: languages, forPreferences: preferences).first ?? "en"
    }

    /// The file for `language` in `resources` (the app's resources).
    static func fileURL(language: String = language(), resources: URL? = Bundle.main.resourceURL) -> URL? {
        resources?.appending(path: "WhatsNew/\(language)/WhatsNew.md", directoryHint: .notDirectory)
    }

    /// A tab of one pane that shows What's New. A tab that the user split
    /// is the user's own tab.
    static func isWhatsNew(_ tab: LayoutTab) -> Bool {
        guard case let .pane(pane) = tab.layout else { return false }
        return pane.markdown == Pane.whatsNewFile
    }

    /// What a launch does with the file.
    enum LaunchAction: Equatable {
        /// Show the file, and record `version`.
        case open
        /// Record `version` and show nothing: a fresh install has no news.
        case record
        /// The user saw this version.
        case nothing
    }

    /// The rule of a launch. A recorded version that is older opens the
    /// file. With no recorded version, the file opens only at the launch
    /// that imported the files of v1, which is the update to v2. Any other
    /// launch with no recorded version is a fresh install: it records the
    /// version and shows nothing.
    static func launchAction(seen: Int?, importedV1: Bool, current: Int = version) -> LaunchAction {
        guard let seen else { return importedV1 ? .open : .record }
        return seen < current ? .open : .nothing
    }

    /// The values that What's New keeps across launches. A hermetic run
    /// (tests, the harnesses) keeps them in memory, so that it never writes
    /// the user's defaults and never opens the file by itself.
    @MainActor
    final class Store {
        var seenVersion: Int?
        var endedHostSessions: Bool
        private let save: (_ seen: Int?, _ ended: Bool) -> Void

        init(seenVersion: Int?, endedHostSessions: Bool, save: @escaping (_ seen: Int?, _ ended: Bool) -> Void = { _, _ in }) {
            self.seenVersion = seenVersion
            self.endedHostSessions = endedHostSessions
            self.save = save
        }

        func recordSeen(_ version: Int) {
            seenVersion = version
            save(seenVersion, endedHostSessions)
        }

        func recordEndedHostSessions() {
            endedHostSessions = true
            save(seenVersion, endedHostSessions)
        }

        /// The user's defaults, or memory in a hermetic run. A hermetic run
        /// counts as a launch that saw this version.
        static func live() -> Store {
            guard !PasswordVault.isHermetic, !BenchmarkControl.isEnabled else {
                return Store(seenVersion: WhatsNew.version, endedHostSessions: false)
            }
            let preferences = Preferences.shared
            return Store(seenVersion: preferences.whatsNewSeenVersion, endedHostSessions: preferences.endedV1HostSessions) { seen, ended in
                preferences.whatsNewSeenVersion = seen
                preferences.endedV1HostSessions = ended
            }
        }
    }
}
