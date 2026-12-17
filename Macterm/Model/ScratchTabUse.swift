import Foundation

/// How long each scratch tab has been unused: the pure rules of Settings →
/// General → Close unused tabs. `ScratchTabCloser` reads the tabs, asks this
/// type which of them passed the time, and closes them.
///
/// **A record is the time when a tab became unused.** A tab in use has none.
/// A change that nobody saw (a program that ended while the app was quit)
/// can only start a tab's time later, never earlier.
///
/// A tab is in use while a window shows it or a program runs in it. An
/// action on a tab that no window shows (a new title, a split, a move in the
/// list, text from the CLI) starts its time again. Output alone does not:
/// a program that prints is a program that runs, and the output of a
/// background job is no sign that the user wants the tab.
struct ScratchTabUse: Equatable {
    /// What runs in a tab.
    enum Activity: Equatable {
        /// Each pane has its own shell in front.
        case idle
        /// A program runs in a pane.
        case running
        /// A pane did not report. The tab's time goes on, but the tab does
        /// not close.
        case unknown
    }

    /// The parts of a tab that only an action on it changes.
    struct Content: Equatable {
        var title: String?
        var panes: [UUID]
        var ratios: [Double]
        var focusedPane: UUID?
        var zoomedPane: UUID?
    }

    struct Tab: Equatable {
        var id: UUID
        var isShown: Bool
        var activity: Activity
        var content: Content
    }

    /// When each unused tab became unused, by tab id.
    private(set) var unusedSince: [UUID: Date]
    /// The tabs of the last `observe`, in order.
    private var last: [Tab] = []

    init(unusedSince: [UUID: Date] = [:]) {
        self.unusedSince = unusedSince
    }

    /// Takes the scratch tabs as they are now. A tab that left Scratch Tabs
    /// loses its record. A tab with no record starts its time now.
    mutating func observe(_ tabs: [Tab], now: Date) {
        let before = Dictionary(last.map { ($0.id, $0.content) }, uniquingKeysWith: { first, _ in first })
        let moved = Self.moved(from: last.map(\.id), to: tabs.map(\.id))
        var records: [UUID: Date] = [:]
        for tab in tabs where !tab.isShown && tab.activity != .running {
            let isChanged = before[tab.id].map { $0 != tab.content } ?? false
            let since = isChanged || moved.contains(tab.id) ? now : unusedSince[tab.id] ?? now
            // A clock that went back must not make the time longer.
            records[tab.id] = min(since, now)
        }
        unusedSince = records
        last = tabs
    }

    /// Someone acted on an unused tab: its time starts again.
    mutating func restart(_ id: UUID, now: Date) {
        guard unusedSince[id] != nil else { return }
        unusedSince[id] = now
    }

    /// The tabs that have been unused for `time`.
    func expired(after time: TimeInterval, now: Date) -> Set<UUID> {
        Set(unusedSince.filter { $0.value.addingTimeInterval(time) <= now }.keys)
    }

    /// When the next tab that is not expired expires.
    func nextExpiry(after time: TimeInterval, now: Date) -> Date? {
        unusedSince.values.map { $0.addingTimeInterval(time) }.filter { $0 > now }.min()
    }

    /// The tabs that a reorder moved: each tab whose removal makes the two
    /// orders equal. A swap of two neighbors gives both. A change that no
    /// single move explains gives every tab. A tab that came or went moves
    /// no other tab.
    static func moved(from old: [UUID], to new: [UUID]) -> Set<UUID> {
        let common = Set(old).intersection(new)
        let old = old.filter(common.contains)
        let new = new.filter(common.contains)
        guard old != new else { return [] }
        let candidates = old.filter { id in old.filter { $0 != id } == new.filter { $0 != id } }
        return Set(candidates.isEmpty ? old : candidates)
    }
}
