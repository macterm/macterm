import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The search of the Settings window: what it finds, and how a result opens.
@MainActor
@Suite(.serialized)
struct SettingsSearchTests {
    private let index = SettingsSearchIndex()

    private func titles(_ query: String) -> [String] {
        index.search(query).map(\.title)
    }

    // MARK: - What it finds

    @Test
    func a_pane_comes_first_for_its_name_and_brings_no_list_of_its_settings() {
        #expect(titles("keymaps").first == "Keymaps")
        #expect(titles("quick terminal") == ["Quick Terminal"])
        #expect(index.search("appearance").first?.anchor == nil)
    }

    @Test
    func a_setting_is_found_by_its_name_with_its_pane() throws {
        let result = try #require(index.search("opacity").first)
        #expect(result.title == "Background opacity")
        #expect(result.pane == .appearance)
        #expect(result.subtitle == "Appearance")
        #expect(result.rows == [.entry(AppearanceEntries.opacity.id)])
    }

    @Test
    func a_setting_is_found_by_a_word_of_its_description() {
        #expect(titles("clipboard").contains("Copy on select"))
        #expect(titles("touch id").contains("Require authentication"))
        // The other forms of a description that changes.
        #expect(titles("betas").contains("Update channel"))
    }

    @Test
    func a_section_is_found_and_marks_all_of_its_rows() throws {
        let result = try #require(index.search("tab switching").first)
        #expect(result.title == "Tab Switching")
        #expect(result.rows.contains(.entry(AppearanceEntries.tabPreviews.id)))
        #expect(result.rows.contains(.entry(AppearanceEntries.recentTabs.id)))
        #expect(titles("saved passwords").first == "Saved Passwords")
    }

    @Test
    func the_words_of_a_pane_or_a_section_narrow_a_search() throws {
        let result = try #require(index.search("quick width").first)
        #expect(result.title == "Width")
        #expect(index.search("cursor blink").first?.title == "Blink")
    }

    @Test
    func two_settings_with_one_name_show_their_sections() {
        let modes = index.search("mode").filter { $0.title == "Mode" }
        #expect(modes.map(\.subtitle) == ["Quick Terminal › Position", "Quick Terminal › Size"])
    }

    /// A section with the name of its one setting or of its pane would be
    /// the same result two times.
    @Test
    func no_result_is_there_two_times() {
        #expect(titles("language").count { $0 == "Language" } == 1)
        #expect(titles("widgets").count { $0 == "Widgets" } == 1)
    }

    @Test
    func a_row_that_this_mac_does_not_show_is_not_found() {
        #expect(titles("liquid glass").contains("Liquid Glass") == WindowAppearance.glassSupported)
        #expect(titles("show project insights button").contains("Show Project Insights button") == ProjectMemory.isEnabled)
        var isShown = false
        let index = SettingsSearchIndex(panes: [.general]) { _ in
            [SettingsSection("Group", [SettingsEntry("Zebra", isShown: { isShown })])]
        }
        #expect(index.search("zebra").isEmpty)
        #expect(index.search("group").isEmpty)
        isShown = true
        #expect(index.search("zebra").map(\.title) == ["Zebra"])
    }

    /// Chinese has no spaces, so a description is one word. Its letters must
    /// be together all the same.
    @Test
    func a_description_with_no_spaces_matches_only_letters_that_are_together() {
        let index = SettingsSearchIndex(panes: [.general]) { _ in
            [SettingsSection("Group", [SettingsEntry("Zebra", description: "将选中的文本复制到剪贴板。")])]
        }
        #expect(index.search("复制").map(\.title) == ["Zebra"])
        #expect(index.search("选板").isEmpty)
    }

    /// The folder of the layouts is below their list, which can be long.
    @Test
    func a_section_with_a_list_scrolls_to_the_list() throws {
        let result = try #require(index.search("layouts").first { $0.title == "Layouts" })
        #expect(result.anchor == .part(of: GeneralEntries.layouts.id))
    }

    @Test
    func letters_that_are_apart_find_nothing() {
        #expect(titles("zzzqqq").isEmpty)
        #expect(!titles("gasp").contains("Auto-tile panes"))
        #expect(!titles("gvsp").contains("Auto-tile panes"))
    }

    /// The words of the UI review of issue 1576, with the first result that
    /// a user expects. Nil: nothing.
    nonisolated static let expected: [(query: String, first: String?)] = [
        ("transparent", "Background opacity"), ("transparency", "Background opacity"),
        ("hotkey", "Keybinds"), ("keybinding", "Keybinds"), ("shortcut", "Shortcut"),
        ("selection", "Copy on select"), ("select", "Copy on select"),
        ("confirm", "Ask before closing"), ("close confirm", "Ask before closing"), ("quit", "Ask before closing"),
        ("hot keys", "Keybinds"), ("blinking cursor", "Blink"), ("automatic cursor", "Shape"),
        ("title bar", "Show toolbar"), ("hide toolbar", "Show toolbar"),
        ("curser", "Cursor"), ("opactiy", "Background opacity"),
        ("dark mode", "Dark theme"), ("light mode", "Light theme"),
        ("ssh", "Remote Projects"), ("paste", nil), ("link", nil), ("docker", nil),
        ("pad", "Vertical padding"), ("font", "Font"), ("copy on", "Copy on select"), ("icon", "App Icon"),
        ("plugin", "Extensions"), ("vim", "Keymap"), ("zzzz", nil),
    ]

    @Test(arguments: expected)
    func a_word_gives_the_expected_first_result(query: String, first: String?) {
        #expect(titles(query).first == first)
    }

    @Test
    func the_lists_of_common_words_have_no_other_rows() {
        #expect(Set(titles("pad")) == ["Horizontal padding", "Vertical padding"])
        #expect(Set(titles("font")) == ["Font", "Font size", "Font ligatures"])
        #expect(titles("copy on") == ["Copy on select"])
        #expect(titles("close").prefix(2) == ["Close unused tabs", "Ask before closing"])
        let hasIntelligence = SettingsPane.visible.contains(.intelligence)
        #expect(titles("ai").first == (hasIntelligence ? "Apple Intelligence" : nil))
        // The description of Project Insights names the Git branches.
        #expect(titles("git") == (hasIntelligence ? ["Enable Project Insights"] : []))
    }

    @Test
    func the_notification_permission_is_found_only_while_it_is_missing() {
        let status = NotificationStatus.shared
        let before = status.isBlocked
        defer { status.isBlocked = before }
        for query in ["notification", "bell"] {
            status.isBlocked = false
            #expect(!titles(query).contains("Macterm has no notification permission"))
            status.isBlocked = true
            #expect(titles(query).first == "Macterm has no notification permission")
        }
    }

    /// The queries are the start of each word, and a part of all others of
    /// three letters, because all of them take 16 seconds. A list of more than eight rows has the
    /// query at the start of a word of each row. The test reads the words
    /// itself and does not ask the engine.
    @Test
    func a_long_list_has_the_word_in_each_row() {
        var words: [String: Set<String>] = [:]
        func add(_ id: String, _ texts: [LocalizedStringResource?]) {
            for text in texts.compactMap(\.self) {
                let parts = String(localized: text).lowercased().split { !$0.isLetter && !$0.isNumber }
                words[id, default: []].formUnion(parts.map(String.init))
            }
        }
        for pane in SettingsPane.visible {
            add(pane.id, [pane.titleResource, pane.words])
            for section in pane.sections {
                add(section.id, [section.title, section.words])
                for entry in section.entries {
                    add(entry.id, [entry.title, entry.description, entry.words] + entry.otherDescriptions)
                }
            }
        }
        let letters = "abcdefghijklmnopqrstuvwxyz"
        let all = letters.flatMap { first in letters.flatMap { second in letters.map { "\(first)\(second)\($0)" } } }
        let starts = words.values.joined().filter { $0.count >= 3 }.map { String($0.prefix(3)) }
        for query in Set(starts + stride(from: 0, to: all.count, by: 11).map { all[$0] }) {
            let results = index.search(query)
            guard results.count > 8 else { continue }
            let strangers = results.filter { words[$0.id]?.contains { $0.hasPrefix(query) } != true }
            #expect(strangers.isEmpty, "\(query): \(strangers.map(\.title))")
        }
    }

    @Test
    func a_name_comes_before_a_search_word_and_that_before_a_description() {
        let index = SettingsSearchIndex(panes: [.general]) { _ in
            [SettingsSection("Group", [
                SettingsEntry("A", description: "Zebra."),
                SettingsEntry("B", words: "horse, zebra"),
                SettingsEntry("A long name with a zebra"),
            ])]
        }
        #expect(index.search("zebra").map(\.title) == ["A long name with a zebra", "B", "A"])
    }

    // MARK: - The state

    @Test
    func the_arrow_keys_move_through_the_results_and_stop_at_the_ends() {
        let navigation = SettingsNavigation()
        navigation.query = "cursor"
        #expect(navigation.results.count > 2)
        #expect(navigation.selected == navigation.results.first)
        navigation.moveSelection(by: -1)
        #expect(navigation.selected == navigation.results.first)
        navigation.moveSelection(by: 1)
        #expect(navigation.selected == navigation.results[1])
        for _ in navigation.results {
            navigation.moveSelection(by: 1)
        }
        #expect(navigation.selected == navigation.results.last)
        // A new query starts at its best result.
        navigation.query = "cursor trail"
        #expect(navigation.selected == navigation.results.first)
    }

    @Test
    func a_result_opens_its_pane_and_keeps_the_search() {
        let navigation = SettingsNavigation()
        navigation.query = "opacity"
        navigation.openSelected()
        #expect(navigation.pane == .appearance)
        #expect(navigation.opened?.result.title == "Background opacity")
        #expect(navigation.query == "opacity")
        // A click on a pane is a new choice: nothing scrolls there.
        navigation.select(.general)
        #expect(navigation.opened == nil)
    }

    @Test
    func a_blank_query_is_no_search() {
        let navigation = SettingsNavigation()
        navigation.query = "  "
        #expect(!navigation.isSearching)
        #expect(navigation.results.isEmpty)
    }

    // MARK: - The window

    /// A result at the end of a pane scrolls the pane and marks the row.
    /// Each choice opens another pane, or the same pane again.
    @Test
    func a_result_scrolls_to_its_row_and_marks_it() async {
        let navigation = SettingsNavigation()
        let window = window(navigation)
        defer { window.close() }
        for entry in [AppearanceEntries.tabSwitcherPosition, GeneralEntries.appLanguage, AppearanceEntries.opacity] {
            navigation.query = String(localized: entry.title)
            navigation.openSelected()
            #expect(await wait { navigation.marked == [.entry(entry.id)] })
            #expect(await wait { (scroll(in: window)?.contentView.bounds.minY ?? 0) > 100 })
        }
        // The mark goes away by itself.
        #expect(await wait { navigation.marked.isEmpty })
    }

    /// A form does not scroll to the header of a section, so a section scrolls
    /// to its first row: of an entry, or the part that is always there.
    @Test
    func a_section_scrolls_to_its_first_row() async throws {
        let navigation = SettingsNavigation()
        let window = window(navigation)
        defer { window.close() }
        for (section, pane) in [
            (AppearanceEntries.tabSwitching, SettingsPane.appearance), (KeymapEntries.keybinds, .keymaps), (
                GeneralEntries.layouts,
                .general
            ),
        ] {
            navigation.query = try String(localized: #require(section.title))
            let result = try #require(navigation.results.first { $0.id == section.id })
            navigation.open(result)
            #expect(await wait { navigation.pane == pane && navigation.marked == result.rows })
            #expect(await wait { (scroll(in: window)?.contentView.bounds.minY ?? 0) > 50 }, "\(result.title)")
        }
    }

    /// The mark is on the screen, not only in the state: a grouped form draws
    /// no `listRowBackground`.
    @Test
    func the_mark_is_drawn_and_goes_away() async {
        let navigation = SettingsNavigation()
        let window = window(navigation)
        defer { window.close() }
        navigation.query = "copy on select"
        navigation.openSelected()
        #expect(await wait { navigation.marked == [.entry(GeneralEntries.copyOnSelect.id)] })
        #expect(await wait { coloredPixels(in: window) > 2000 })
        #expect(await wait { coloredPixels(in: window) < 200 })
    }

    /// The notification banner of General comes some milliseconds after the
    /// pane. In the same frame as the scroll it sent the form to its top.
    @Test(arguments: [0, 1, 3, 8, 16, 60])
    func a_row_that_comes_late_keeps_the_result_in_view(milliseconds: Int) async throws {
        let navigation = SettingsNavigation()
        navigation.select(.updates)
        var isLate = false
        let window = window(showing: LateHost(navigation: navigation, delay: .milliseconds(milliseconds)) { isLate = true })
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(100))
        navigation.query = "copy on select"
        navigation.openSelected()
        #expect(await wait { isLate && (scroll(in: window)?.contentView.bounds.minY ?? 0) > 100 })
        // It stays there.
        try await Task.sleep(for: .milliseconds(200))
        #expect((scroll(in: window)?.contentView.bounds.minY ?? 0) > 100)
    }

    private struct LateHost: View {
        let navigation: SettingsNavigation
        let delay: Duration
        let onLate: () -> Void

        var body: some View {
            Group {
                if navigation.pane == .general {
                    LateForm(delay: delay, onLate: onLate)
                } else {
                    Form { Text(verbatim: "Other") }
                }
            }
            .formStyle(.grouped)
            .environment(navigation)
        }
    }

    private struct LateForm: View {
        let delay: Duration
        let onLate: () -> Void
        @State private var isLate = false

        var body: some View {
            SettingsForm(.general) {
                if isLate {
                    Section { SettingsInfoBlock(symbol: "star") { Text(verbatim: "Late") } }
                }
                ForEach(0 ..< 30, id: \.self) { number in Section { Text(verbatim: "\(number)") } }
                Section { Text(GeneralEntries.copyOnSelect.title).settingsRow(GeneralEntries.copyOnSelect) }
                ForEach(30 ..< 60, id: \.self) { number in Section { Text(verbatim: "\(number)") } }
            }
            .settingsLateRows(isLate)
            .task {
                try? await Task.sleep(for: delay)
                isLate = true
                onLate()
            }
        }
    }

    /// The pixels of the pane that have a clear color, such as the accent.
    private func coloredPixels(in window: NSWindow) -> Int {
        guard let view = window.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return 0 }
        view.cacheDisplay(in: view.bounds, to: image)
        var count = 0
        for x in stride(from: image.pixelsWide / 3, to: image.pixelsWide, by: 2) {
            for y in stride(from: 0, to: image.pixelsHigh, by: 2) {
                if let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.1,
                   color.saturationComponent > 0.12
                {
                    count += 1
                }
            }
        }
        return count
    }

    @Test
    func the_keys_of_the_field_move_open_clear_and_leave() async throws {
        let navigation = SettingsNavigation()
        let window = window(navigation)
        defer { window.close() }
        #expect(await wait { field(in: window) != nil })
        let field = try #require(field(in: window))
        // Settings opens with the focus where it was before the search.
        #expect(field.currentEditor() == nil)

        let find = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3
        ))
        #expect(window.performKeyEquivalent(with: find))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText("cursor", replacementRange: editor.selectedRange())
        #expect(navigation.query == "cursor")
        #expect(await wait { views(NSTableView.self, in: window).first?.numberOfRows == navigation.results.count })

        editor.doCommand(by: #selector(NSResponder.moveDown))
        #expect(navigation.selected == navigation.results[1])
        editor.doCommand(by: #selector(NSResponder.insertNewline))
        #expect(navigation.pane == navigation.results[1].pane)
        #expect(await wait { navigation.marked == navigation.results[1].rows })
        #expect(navigation.query == "cursor")

        editor.doCommand(by: #selector(NSResponder.cancelOperation))
        #expect(await wait { navigation.query.isEmpty })
        #expect(field.currentEditor() != nil)
        editor.doCommand(by: #selector(NSResponder.cancelOperation))
        #expect(await wait { field.currentEditor() == nil })
    }

    @Test
    func the_field_is_empty_after_the_window_closes() async throws {
        let navigation = SettingsNavigation()
        let window = window(navigation)
        #expect(await wait { field(in: window) != nil })
        let field = try #require(field(in: window))
        field.selectText(nil)
        #expect(field.currentEditor() != nil)
        navigation.query = "cursor"
        #expect(await wait { field.stringValue == "cursor" })
        window.close()
        #expect(navigation.query.isEmpty)
        #expect(await wait { field.stringValue.isEmpty })
        #expect(!(window.firstResponder is NSText))
    }

    private func window(_ navigation: SettingsNavigation) -> NSWindow {
        let state = TestModel.appState()
        return window(
            showing: SettingsView(navigation: navigation).environment(state).environment(TestModel.projectStore(state))
        )
    }

    private func window(showing content: some View) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 700, height: 600),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.keepOffTiling()
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: content)
        window.orderFrontRegardless()
        return window
    }

    private func field(in window: NSWindow) -> NSSearchField? {
        views(NSSearchField.self, in: window).first
    }

    /// The scroll view of the pane, which is wider than the sidebar.
    private func scroll(in window: NSWindow) -> NSScrollView? {
        views(NSScrollView.self, in: window).first { $0.frame.width > 300 && ($0.documentView?.frame.height ?? 0) > 600 }
    }

    private func views<View: NSView>(_: View.Type, in window: NSWindow) -> [View] {
        func all(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(all)
        }
        return window.contentView.map(all)?.compactMap { $0 as? View } ?? []
    }

    private func wait(for condition: () -> Bool) async -> Bool {
        for _ in 0 ..< 250 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }
}
