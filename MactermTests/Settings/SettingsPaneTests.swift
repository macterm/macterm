import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// What the Keymaps pane builds when it opens (issue 1438). The real
/// `SettingsView` runs in a window off the screen, because which rows a
/// form builds is a fact of SwiftUI.
@MainActor
@Suite(.serialized)
struct SettingsPaneTests {
    @Test
    func keymaps_builds_the_rows_in_view_and_the_others_at_a_scroll() async throws {
        let state = TestModel.appState()
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 700, height: 600),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.keepOffTiling()
        window.alphaValue = 0
        window.contentView = NSHostingView(
            rootView: SettingsView().environment(state).environment(TestModel.projectStore(state))
        )
        window.orderFrontRegardless()
        defer { window.close() }

        let sidebar = try #require(await wait { views(NSTableView.self, in: window).first { $0.numberOfRows > 0 } })
        let row = try #require(SettingsPane.visible.firstIndex(of: .keymaps))
        sidebar.selectRowIndexes([row], byExtendingSelection: false)
        _ = try #require(await wait { menus(in: window).isEmpty ? nil : true })
        try await Task.sleep(for: .milliseconds(200))

        // 600 points of window show about 15 rows of the 73.
        let first = menus(in: window)
        #expect(first.count < HotkeyAction.allCases.count / 2)

        let scroll = try #require(first.first?.enclosingScrollView)
        let document = try #require(scroll.documentView)
        // The table keeps the height of all of its rows.
        #expect(document.frame.height > CGFloat(HotkeyAction.allCases.count) * 30)
        let recording = HotkeyCaptureState.shared
        defer { recording.recording = nil }
        recording.recording = try .action(#require(HotkeyAction.inCommandOrder.first))
        try await Task.sleep(for: .milliseconds(200))
        #expect(recording.recording != nil)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: document.frame.height / 2))
        scroll.reflectScrolledClipView(scroll.contentView)
        let shown = Set(first.map(ObjectIdentifier.init))
        #expect(await wait { menus(in: window).contains { !shown.contains(ObjectIdentifier($0)) } ? true : nil } == true)
        // A recording in a row that nobody sees would take the next keys.
        #expect(await wait { recording.recording == nil ? true : nil } == true)
    }

    /// The ⋯ menus: one for each keybind row that exists.
    private func menus(in window: NSWindow) -> [NSPopUpButton] {
        views(NSPopUpButton.self, in: window).filter { $0.toolTip == String(localized: "Keybind options") }
    }

    private func views<View: NSView>(_: View.Type, in window: NSWindow) -> [View] {
        func all(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(all)
        }
        return window.contentView.map(all)?.compactMap { $0 as? View } ?? []
    }

    private func wait<Value>(for value: () -> Value?) async -> Value? {
        for _ in 0 ..< 250 {
            if let value = value() { return value }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }
}
