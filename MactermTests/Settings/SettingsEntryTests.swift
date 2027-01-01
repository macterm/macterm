import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// Each row of a Settings pane has an entry or says that it is not a
/// setting, and each entry has a row, so that the search finds all that the
/// panes show and no more. SwiftUI itself lists the rows: the test sets a
/// form style that gets the content of the real panes.
@MainActor
@Suite(.serialized)
struct SettingsEntryTests {
    @available(macOS 15.0, *)
    @Test(arguments: SettingsPane.visible)
    func each_row_has_an_entry_and_each_entry_has_a_row(pane: SettingsPane) async throws {
        let rows = try await rows(of: SettingsPaneView(pane: pane))
        #expect(!rows.isEmpty)
        #expect(!rows.contains(nil), "A row has no settingsRow, settingsPart or settingsNotice")
        let entries: [SettingsEntry.ID] = rows.compactMap { row in
            if case let .entry(id) = row { id } else { nil }
        }
        // In the same order, so that the list of entries reads as the pane.
        #expect(entries == pane.sections.flatMap(\.entries).filter { $0.isShown() }.map(\.id))
        let parts = rows.compactMap { row in
            if case let .part(id) = row { id } else { nil }
        }
        #expect(Set(parts).isSubset(of: pane.sections.map(\.id)))
        #expect(pane.sections.filter(\.entries.isEmpty).allSatisfy { parts.contains($0.id) })
    }

    /// The test above sees a row that says nothing.
    @available(macOS 15.0, *)
    @Test
    func a_row_without_an_entry_is_seen() async throws {
        let rows = try await rows(of: SettingsForm(.general) {
            Section(GeneralEntries.panes) {
                Toggle("A new setting", isOn: .constant(true))
                Text(verbatim: "A list").settingsPart(of: GeneralEntries.panes)
            }
        })
        #expect(rows == [nil, .part(of: GeneralEntries.panes.id)])
    }

    /// The rows of a form, as SwiftUI lists them.
    @available(macOS 15.0, *)
    private func rows(of form: some View) async throws -> [SettingsRow?] {
        let state = TestModel.appState()
        let recorder = Recorder()
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 500, height: 600),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.keepOffTiling()
        window.alphaValue = 0
        defer { window.close() }
        window.contentView = NSHostingView(
            rootView: form
                .formStyle(RowRecorder(recorder: recorder))
                .environment(state)
                .environment(TestModel.projectStore(state))
        )
        window.orderFrontRegardless()
        for _ in 0 ..< 100 where recorder.rows.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        // The rows that come after the first frame.
        try await Task.sleep(for: .milliseconds(150))
        return recorder.rows
    }

    @Test
    func each_entry_is_in_one_section() {
        let sections = SettingsPane.allCases.flatMap(\.sections)
        let ids = sections.map(\.id) + sections.flatMap(\.entries).map(\.id)
        #expect(Set(ids).count == ids.count)
    }
}

@MainActor
private final class Recorder {
    var rows: [SettingsRow?] = []
}

@available(macOS 15.0, *)
private struct RowRecorder: FormStyle {
    let recorder: Recorder

    func makeBody(configuration: Configuration) -> some View {
        Group(sections: configuration.content) { record($0) }
    }

    private func record(_ sections: SectionCollection) -> some View {
        recorder.rows = sections.flatMap { $0.content.map { $0.containerValues.tag(for: SettingsRow.self) } }
        return Color.clear
    }
}
