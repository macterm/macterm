import SwiftUI

/// What a search in Settings finds: a pane, a section or a setting.
struct SettingsResult: Identifiable, Equatable {
    let id: String
    let pane: SettingsPane
    let title: String
    /// The pane of a section or of a setting, with the section when two
    /// settings of the pane have the same name.
    let subtitle: String?
    /// The row to scroll to. Nil for a pane.
    let anchor: SettingsRow?
    /// The rows that get the mark.
    let rows: Set<SettingsRow>
}

/// The index of the search in Settings. It reads the lists of entries and
/// makes no pane, so the first key in the field is as fast as the others.
@MainActor
struct SettingsSearchIndex {
    private struct Record {
        let result: SettingsResult
        /// How many of its first fields are its own, and not of its section
        /// or its pane. At least one word of the query must be in them: the
        /// name of a pane finds the pane and not each setting in it.
        let ownFields: Int
        let isShown: @MainActor () -> Bool
    }

    /// The tiers of the fields: a match in a name comes before one in the
    /// search words, and that one before one in a description.
    private enum Tier {
        static let name: Int32 = 0
        static let words: Int32 = 1
        static let description: Int32 = 2
    }

    private let records: [Record]
    private let index: SearchIndex

    init(panes: [SettingsPane] = SettingsPane.visible, sections: (SettingsPane) -> [SettingsSection] = { $0.sections }) {
        var records: [Record] = []
        var fields: [[SearchText]] = []
        func add(
            _ result: SettingsResult,
            names: [String],
            words: LocalizedStringResource?,
            descriptions: [LocalizedStringResource] = [],
            context: [String] = [],
            isShown: @escaping @MainActor () -> Bool
        ) {
            let words = words.map(Self.names)?.flatMap { $0.components(separatedBy: ", ") } ?? []
            let own = names.map { SearchText($0).inTier(Tier.name) }
                + words.map { SearchText($0).inTier(Tier.words) }
                + descriptions.flatMap(Self.names).map { SearchText($0).inTier(Tier.description) }
            records.append(Record(result: result, ownFields: own.count, isShown: isShown))
            fields.append(own + context.map { SearchText($0).inTier(Tier.words) })
        }
        for pane in panes {
            let paneNames = Self.names(pane.titleResource)
            add(
                SettingsResult(id: pane.id, pane: pane, title: pane.title, subtitle: nil, anchor: nil, rows: []),
                names: paneNames, words: pane.words, isShown: { true }
            )
            let sections = sections(pane)
            let titles = sections.flatMap(\.entries).map { String(localized: $0.title) }
            for section in sections {
                let sectionNames = section.title.map(Self.names) ?? []
                let entryTitles = section.entries.map { String(localized: $0.title) }
                // A section with the name of its pane or of its one setting
                // would be the same result two times.
                if let name = sectionNames.first, name != pane.title, !entryTitles.contains(name) {
                    add(
                        SettingsResult(
                            id: section.id, pane: pane, title: name, subtitle: pane.title,
                            anchor: section.startsWithList ? .part(of: section.id) : section.entries.first { $0.isShown() }
                                .map { .entry($0.id) },
                            rows: Set(section.entries.map { .entry($0.id) } + [.part(of: section.id)])
                        ),
                        names: sectionNames, words: section.words, context: paneNames,
                        isShown: { section.entries.isEmpty || section.entries.contains { $0.isShown() } }
                    )
                }
                for (entry, title) in zip(section.entries, entryTitles) {
                    let isRepeated = titles.count(of: title) > 1
                    let subtitle = if isRepeated, let name = sectionNames.first { "\(pane.title) › \(name)" } else { pane.title }
                    add(
                        SettingsResult(
                            id: entry.id, pane: pane, title: title, subtitle: subtitle,
                            anchor: .entry(entry.id), rows: [.entry(entry.id)]
                        ),
                        names: Self.names(entry.title), words: entry.words,
                        descriptions: [entry.description].compactMap(\.self) + entry.otherDescriptions,
                        context: sectionNames + paneNames,
                        isShown: entry.isShown
                    )
                }
            }
        }
        self.records = records
        index = SearchIndex(prepared: fields)
    }

    /// The results for `text` that this Mac shows now, best first. A word
    /// with one wrong letter counts only when nothing else matches.
    func search(_ text: String) -> [SettingsResult] {
        let query = SearchQuery(text)
        guard !query.isEmpty else { return [] }
        let results = search(query, matching: .wordStarts)
        return results.isEmpty ? search(query, matching: .misspelled) : results
    }

    private func search(_ query: SearchQuery, matching: SearchMatching) -> [SettingsResult] {
        let scratch = SearchScratch()
        return index.search(query, matching: matching).compactMap { match in
            let record = records[match.index]
            let own = index.records[match.index].prefix(record.ownFields)
            let hasOwnWord = query.terms.contains { term in
                own.contains { SearchScoring.score(term, in: $0, matching: matching, scratch: scratch) != nil }
            }
            return hasOwnWord && record.isShown() ? record.result : nil
        }
    }

    /// The text, and its English form under another language, as the palette
    /// matches a command (`AppCommand.searchAliases`).
    private static func names(_ text: LocalizedStringResource) -> [String] {
        let shown = String(localized: text)
        let english = String(english: text)
        return shown == english ? [shown] : [shown, english]
    }
}

private extension [String] {
    func count(of element: String) -> Int {
        reduce(0) { $0 + ($1 == element ? 1 : 0) }
    }
}

/// The state of the Settings window: the pane, the search, and the result
/// that the user opened last.
@MainActor @Observable
final class SettingsNavigation {
    private(set) var pane: SettingsPane = .general

    /// The text in the search field.
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            results = isSearching ? index.search(query) : []
            selected = results.first
        }
    }

    var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }
    private(set) var results: [SettingsResult] = []
    /// The result that Return opens: the best one, until an arrow key moves.
    private(set) var selected: SettingsResult?

    /// A result that the user opened. The serial number makes the same
    /// result new at a second click.
    struct Opened: Equatable {
        let result: SettingsResult
        let serial: Int
    }

    private(set) var opened: Opened?
    /// The rows with the mark of the last result.
    private(set) var marked: Set<SettingsRow> = []

    /// Made at the first key in the field, so Settings opens as fast as
    /// without it.
    @ObservationIgnored private lazy var index = SettingsSearchIndex()
    @ObservationIgnored private var markEnd: Task<Void, Never>?
    /// Where the marked rows are, for `scrollToMark`.
    @ObservationIgnored private var markAnchor: SettingsRow?

    /// How long the mark stays before it fades.
    static let markTime = Duration.seconds(1.2)

    func select(_ pane: SettingsPane) {
        if pane != self.pane { SettingsPaneTimer.paneChosen(pane.rawValue) }
        opened = nil
        clearMark()
        self.pane = pane
    }

    /// Moves the selection in the results. At an end it stays.
    func moveSelection(by step: Int) {
        guard let selected, let index = results.firstIndex(of: selected), results.indices.contains(index + step) else { return }
        self.selected = results[index + step]
    }

    func open(_ result: SettingsResult) {
        let serial = (opened?.serial ?? 0) + 1
        select(result.pane)
        selected = result
        opened = Opened(result: result, serial: serial)
    }

    func openSelected() {
        if let selected { open(selected) }
    }

    /// Scrolls the pane to the result and marks its rows.
    func show(_ opened: Opened, in proxy: ScrollViewProxy) {
        // A newer choice came before the pane was there.
        guard opened == self.opened, let anchor = opened.result.anchor else { return }
        self.opened = nil
        markAnchor = anchor
        marked = opened.result.rows
        scrollToMark(in: proxy)
        markEnd = Task {
            try? await Task.sleep(for: Self.markTime)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.4)) { self.marked = [] }
        }
    }

    /// Changes when rows come or go after the first frame (`settingsLateRows`).
    private(set) var lateRows = 0

    func lateRowsChanged() {
        lateRows += 1
    }

    /// Scrolls to the marked rows. Does nothing when the mark is gone.
    func scrollToMark(in proxy: ScrollViewProxy) {
        guard let markAnchor, !marked.isEmpty else { return }
        proxy.scrollTo(markAnchor, anchor: .center)
    }

    private func clearMark() {
        markEnd?.cancel()
        marked = []
    }
}

/// The sidebar of Settings: the search field, and under it the panes or the
/// results.
///
/// The field is an `NSSearchField` and not `.searchable`, which gives no
/// arrow keys to the results, cannot take Command-F on macOS 14, and blanked
/// the icons of the unselected rows for about 100 ms at each open (#585).
/// The list starts below the field. Thus it is not under the titlebar, whose
/// soft scroll-edge band darkened a selected first row.
struct SettingsSidebar: View {
    @Bindable var navigation: SettingsNavigation

    private enum Item: Hashable {
        case pane(SettingsPane)
        case result(SettingsResult.ID)
    }

    @FocusState private var listHasFocus: Bool

    var body: some View {
        VStack(spacing: 0) {
            SettingsSearchField(text: $navigation.query, prompt: "Search", keys: SearchFieldKeys(
                move: move,
                submit: navigation.openSelected,
                leave: { listHasFocus = true },
                windowClosed: { navigation.query = "" }
            ))
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
            list
        }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            List(selection: selection) {
                if navigation.isSearching {
                    ForEach(navigation.results) { result in
                        ResultRow(result: result) { navigation.open(result) }
                            .tag(Item.result(result.id))
                    }
                } else {
                    ForEach(SettingsPane.visibleGroups, id: \.first) { group in
                        Section {
                            ForEach(group) { pane in
                                Label(pane.title, systemImage: pane.symbol).tag(Item.pane(pane))
                            }
                        }
                    }
                }
            }
            .focused($listHasFocus)
            // The list reports only a new selection, and the best result is
            // selected already.
            .onKeyPress(.return) {
                guard navigation.isSearching else { return .ignored }
                navigation.openSelected()
                return .handled
            }
            .overlay {
                if navigation.isSearching, navigation.results.isEmpty {
                    ContentUnavailableView.search(text: navigation.query)
                }
            }
            .onChange(of: navigation.selected?.id) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }

    private var selection: Binding<Item?> {
        Binding(
            get: {
                navigation.isSearching ? navigation.selected.map { .result($0.id) } : .pane(navigation.pane)
            },
            set: { item in
                switch item {
                case let .pane(pane): navigation.select(pane)
                case let .result(id):
                    if let result = navigation.results.first(where: { $0.id == id }) { navigation.open(result) }
                case nil: break
                }
            }
        )
    }

    private func move(by step: Int) {
        navigation.moveSelection(by: step)
        // The focus stays in the field, so VoiceOver does not read the row.
        guard let selected = navigation.selected else { return }
        AccessibilityNotification.Announcement([selected.title, selected.subtitle].compactMap(\.self).joined(separator: ", ")).post()
    }

    private struct ResultRow: View {
        let result: SettingsResult
        let open: () -> Void

        var body: some View {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    // The sidebar makes the selected row bold after it sets
                    // the height, and a long name then lost its end.
                    Text(verbatim: result.title).fontWeight(.regular).lineLimit(nil)
                    if let subtitle = result.subtitle {
                        Text(verbatim: subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } icon: {
                Image(systemName: result.pane.symbol)
            }
            .contentShape(Rectangle())
            // The list reports a click only when it changes the selection,
            // and the best result is selected before the click.
            .simultaneousGesture(TapGesture().onEnded(open))
            .accessibilityAction(.default, open)
        }
    }
}
