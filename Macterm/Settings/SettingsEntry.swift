import SwiftUI

/// One setting, or one button, of a Settings pane: the texts that its row
/// shows and that the search of Settings finds. The row reads them from here
/// (`SettingsRowLabel`), so the two never differ. The entries of a pane stand
/// next to the pane (`GeneralEntries`), and each is in one section.
/// `SettingsEntryTests` fails when a row has no entry or an entry has no row.
struct SettingsEntry: Identifiable {
    /// The place of the entry in the source, which is enough for one run.
    let id: String
    let title: LocalizedStringResource
    let description: LocalizedStringResource?
    /// The other forms of a description that changes. The search finds them
    /// too.
    let otherDescriptions: [LocalizedStringResource]
    /// Other words that a user can type for the setting, with commas between
    /// them, the best first. No pane shows them. A word that the title has
    /// at the start of a word is not necessary here.
    let words: LocalizedStringResource?
    /// Whether the pane shows the row on this Mac now.
    let isShown: @MainActor @Sendable () -> Bool

    init(
        _ title: LocalizedStringResource,
        description: LocalizedStringResource? = nil,
        otherDescriptions: [LocalizedStringResource] = [],
        words: LocalizedStringResource? = nil,
        isShown: @escaping @MainActor @Sendable () -> Bool = { true },
        file: String = #fileID,
        line: Int = #line
    ) {
        id = "\(file):\(line)"
        self.title = title
        self.description = description
        self.otherDescriptions = otherDescriptions
        self.words = words
        self.isShown = isShown
    }
}

/// A section of a Settings pane: its header and its entries, in their order.
struct SettingsSection: Identifiable {
    let id: String
    /// Nil for a section with no header. The search does not show it.
    let title: LocalizedStringResource?
    let entries: [SettingsEntry]
    /// Whether a list is above the first entry. A result of the section then
    /// scrolls to the `settingsFirstPart` and not to the entry.
    let startsWithList: Bool
    /// See `SettingsEntry.words`.
    let words: LocalizedStringResource?

    init(
        _ title: LocalizedStringResource?,
        _ entries: [SettingsEntry] = [],
        words: LocalizedStringResource? = nil,
        startsWithList: Bool = false,
        file: String = #fileID,
        line: Int = #line
    ) {
        id = "\(file):\(line)"
        self.title = title
        self.entries = entries
        self.words = words
        self.startsWithList = startsWithList || entries.isEmpty
    }
}

extension SettingsPane {
    /// See `SettingsEntry.words`.
    var words: LocalizedStringResource? {
        switch self {
        case .extensions: "plugin, add-on, addon, integration, script"
        case .widgets: "desktop, dashboard"
        case .quickTerminal: "dropdown, drop-down, overlay, Quake"
        default: nil
        }
    }

    /// The sections of the pane that the search finds, in their order.
    var sections: [SettingsSection] {
        switch self {
        case .general: GeneralEntries.sections
        case .updates: UpdatesEntries.sections
        case .appearance: AppearanceEntries.sections
        case .animations: AnimationsEntries.sections
        case .quickTerminal: QuickTerminalEntries.sections
        case .widgets: WidgetsEntries.sections
        case .keymaps: KeymapEntries.sections
        case .passwords: PasswordsEntries.sections
        case .extensions: ExtensionsEntries.sections
        case .intelligence: IntelligenceEntries.sections
        }
    }
}

// MARK: - Rows

/// What a row of a Settings form is. Each row has one (`settingsRow`,
/// `settingsPart`, `settingsNotice`).
enum SettingsRow: Hashable {
    /// The row of an entry.
    case entry(SettingsEntry.ID)
    /// A row that is not a setting: an item of a list, a preview, a footnote.
    /// The search finds its section only.
    case part(of: SettingsSection.ID)
    /// The block at the top of a pane. The search does not find it. A banner
    /// about a permission is an entry.
    case notice
}

extension View {
    /// The row of `entry`: a search result scrolls to it and marks it.
    func settingsRow(_ entry: SettingsEntry) -> some View {
        modifier(SettingsRowMark(row: .entry(entry.id))).id(SettingsRow.entry(entry.id))
    }

    /// A row of `section` that is not a setting. A result of the section
    /// marks it.
    func settingsPart(of section: SettingsSection) -> some View {
        modifier(SettingsRowMark(row: .part(of: section.id)))
    }

    /// The first row of a `section` that `startsWithList`: a result of the
    /// section scrolls to it. A form does not scroll to the header of a
    /// section.
    func settingsFirstPart(of section: SettingsSection) -> some View {
        settingsPart(of: section).id(SettingsRow.part(of: section.id))
    }

    /// Says that rows of the pane come or go with `value` after the first
    /// frame. They can move the result out of view, and a new first row in
    /// the same frame as the scroll sends a grouped form back to its top.
    /// Thus the form scrolls to the result again.
    func settingsLateRows(_ value: some Equatable) -> some View {
        modifier(SettingsLateRows(value: value))
    }

    /// A row that the search does not find.
    func settingsNotice() -> some View {
        tag(SettingsRow.notice)
    }
}

private struct SettingsLateRows<Value: Equatable>: ViewModifier {
    let value: Value
    @Environment(SettingsNavigation.self) private var navigation: SettingsNavigation?

    func body(content: Content) -> some View {
        content.onChange(of: value) { navigation?.lateRowsChanged() }
    }
}

/// Draws the mark of a search result behind the row. It is a background of
/// the content that goes into the padding of the row, because a grouped form
/// of macOS does not draw a `listRowBackground`. The `tag` is how
/// `SettingsEntryTests` reads which row it is.
private struct SettingsRowMark: ViewModifier {
    let row: SettingsRow
    @Environment(SettingsNavigation.self) private var navigation: SettingsNavigation?

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.accentColor)
                    .opacity(navigation?.marked.contains(row) == true ? 0.25 : 0)
                    .padding(-6)
            }
            .tag(row)
    }
}

/// The title and the description of an entry, as the label of its control.
struct SettingsRowLabel: View {
    let entry: SettingsEntry
    /// Whether the title dims with a control that is off (`dimsWhenDisabled`).
    var dims = false

    init(_ entry: SettingsEntry, dims: Bool = false) {
        self.entry = entry
        self.dims = dims
    }

    var body: some View {
        if dims {
            Text(entry.title).dimsWhenDisabled()
        } else {
            Text(entry.title)
        }
        if let description = entry.description {
            Text(description).settingsDescription()
        }
    }
}

// MARK: - Sections and the form

/// The header of a section. A search result of the section scrolls to it.
struct SettingsSectionHeader<Accessory: View>: View {
    let section: SettingsSection
    let docs: DocsSection?
    let accessory: Accessory

    init(_ section: SettingsSection, docs: DocsSection? = nil, @ViewBuilder accessory: () -> Accessory) {
        self.section = section
        self.docs = docs
        self.accessory = accessory()
    }

    var body: some View {
        if let title = section.title {
            if let docs {
                DocsSectionHeader(title, docs: docs) { accessory }
            } else {
                HStack {
                    Text(title)
                    Spacer(minLength: 0)
                    accessory
                }
            }
        }
    }
}

extension SettingsSectionHeader where Accessory == EmptyView {
    init(_ section: SettingsSection, docs: DocsSection? = nil) {
        self.init(section, docs: docs) { EmptyView() }
    }
}

extension Section where Parent == SettingsSectionHeader<EmptyView>, Content: View, Footer == EmptyView {
    /// A section of a pane with its header.
    init(_ section: SettingsSection, docs: DocsSection? = nil, @ViewBuilder content: () -> Content) {
        self.init(content: content) { SettingsSectionHeader(section, docs: docs) }
    }
}

/// The form of a pane. It shows the search result that the user opened: it
/// scrolls to the row and marks it. `SettingsView` sets the style of the form.
struct SettingsForm<Content: View>: View {
    let pane: SettingsPane
    @ViewBuilder let content: Content
    @Environment(SettingsNavigation.self) private var navigation: SettingsNavigation?

    init(_ pane: SettingsPane, @ViewBuilder content: () -> Content) {
        self.pane = pane
        self.content = content()
    }

    var body: some View {
        ScrollViewReader { proxy in
            Form { content }
                .onChange(of: navigation?.opened, initial: true) { _, opened in
                    guard let opened, opened.result.pane == pane else { return }
                    // A new form has its rows at the end of this update.
                    DispatchQueue.main.async { navigation?.show(opened, in: proxy) }
                }
                .onChange(of: navigation?.lateRows) {
                    DispatchQueue.main.async { navigation?.scrollToMark(in: proxy) }
                }
        }
    }
}
