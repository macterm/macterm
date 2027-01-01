import Foundation

/// What's New in Macterm v2 (design 019 §6): one Markdown file for each
/// language in the app (`WhatsNew/<language>/WhatsNew.md`), with the clips
/// that the files share (`WhatsNew/clips`). A pane shows it by the name
/// `Pane.whatsNewFile`, never by a path, so a model or a layout file does not
/// keep a path into one build of the app.
///
/// The file is the news of v2 for a user of v1 (Ethan, issue 1577). It opens
/// by itself one time only, at the update from v1. A later change of the
/// file never opens it again.
enum WhatsNew {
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
        /// Show the file, and record `seenMark`.
        case open
        /// Record `seenMark` and show nothing: a fresh install has no news.
        case record
        /// The user saw the file, or a fresh install skipped it.
        case nothing
    }

    /// The rule of a launch (design 019 §6, issue 1577). No record opens
    /// the file: the update from v1, or a v2 build from before What's New.
    /// A fresh install records `seenMark` and shows nothing. A record of an
    /// open that failed opens it. Every other record shows nothing. This
    /// includes the version number that a v2 build before issue 1577
    /// recorded. Thus the file never opens again by itself for a user who
    /// saw it.
    static func launchAction(seen: Int?, freshInstall: Bool) -> LaunchAction {
        guard let seen else { return freshInstall ? .record : .open }
        return seen == notShownMark ? .open : .nothing
    }

    /// The record of a launch that showed the file, of a fresh install, and
    /// of Help → What's New in Macterm v2. It is the value that v2 builds
    /// before issue 1577 recorded as their version.
    static let seenMark = 1

    /// The record of a launch that had to open the file and could not, so
    /// the next launch opens it.
    static let notShownMark = 0

    /// The values that What's New keeps across launches. A hermetic run
    /// (tests, the harnesses) keeps them in memory, so that it never writes
    /// the user's defaults and never opens the file by itself.
    @MainActor @Observable
    final class Store {
        var seen: Int?
        var endedHostSessions: Bool
        @ObservationIgnored private let save: (_ seen: Int?, _ ended: Bool) -> Void

        init(seen: Int?, endedHostSessions: Bool, save: @escaping (_ seen: Int?, _ ended: Bool) -> Void = { _, _ in }) {
            self.seen = seen
            self.endedHostSessions = endedHostSessions
            self.save = save
        }

        func recordSeen(_ mark: Int) {
            seen = mark
            save(seen, endedHostSessions)
        }

        func recordEndedHostSessions() {
            endedHostSessions = true
            save(seen, endedHostSessions)
        }

        /// The user's defaults, or memory in a hermetic run. A hermetic run
        /// counts as a launch that saw the file.
        static func live() -> Store {
            guard !PasswordVault.isHermetic, !BenchmarkControl.isEnabled else {
                return Store(seen: WhatsNew.seenMark, endedHostSessions: false)
            }
            let preferences = Preferences.shared
            return Store(seen: preferences.whatsNewSeenVersion, endedHostSessions: preferences.endedV1HostSessions) { seen, ended in
                preferences.whatsNewSeenVersion = seen
                preferences.endedV1HostSessions = ended
            }
        }
    }
}
