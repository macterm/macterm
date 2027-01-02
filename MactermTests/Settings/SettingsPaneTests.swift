import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// What a pane builds when it opens (issues 1438 and 1568). The real
/// `SettingsView` runs in a window off the screen, because which rows a
/// form builds is a fact of SwiftUI.
@MainActor
@Suite(.serialized)
struct SettingsPaneTests {
    @Test
    func keymaps_builds_the_rows_in_view_and_the_others_at_a_scroll() async throws {
        let window = try await settings(at: .keymaps)
        defer { window.close() }
        _ = try #require(await wait { menus(in: window).isEmpty ? nil : true })
        try await Task.sleep(for: .milliseconds(200))

        // 600 points of window show about 15 rows of the 73.
        let first = menus(in: window)
        #expect(first.count < HotkeyAction.allCases.count / 2)

        let scroll = try #require(first.first?.enclosingScrollView)
        let document = try #require(scroll.documentView)
        // The table keeps the height of all of its rows.
        #expect(document.frame.height > CGFloat(HotkeyAction.allCases.count) * 30)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: document.frame.height / 2))
        scroll.reflectScrolledClipView(scroll.contentView)
        let shown = Set(first.map(ObjectIdentifier.init))
        #expect(await wait { menus(in: window).contains { !shown.contains(ObjectIdentifier($0)) } ? true : nil } == true)
    }

    /// Each preview has its terminal once the user scrolls to it, in the
    /// scroll view that SwiftUI makes for a form.
    @Test(arguments: [
        (SettingsPane.appearance, [PreviewSurfaceView.Kind.prompt, .program]),
        (.animations, [.scroll, .cursor]),
    ])
    func the_previews_of_a_pane_start_at_a_scroll(pane: SettingsPane, kinds: [PreviewSurfaceView.Kind]) async throws {
        let window = try await settings(at: pane)
        defer { window.close() }
        var started: Set<PreviewSurfaceView.Kind> = []
        func look() {
            started.formUnion(views(PreviewSurfaceView.self, in: window).filter { $0.surface != nil }.map(\.kind))
        }
        let scroll = try #require(await wait {
            views(NSScrollView.self, in: window).first { $0.frame.width > 300 && ($0.documentView?.frame.height ?? 0) > 600 }
        })
        var top: CGFloat = 0
        while started != Set(kinds), top < scroll.documentView?.frame.height ?? 0 {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: top))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await Task.sleep(for: .milliseconds(100))
            look()
            top += 200
        }
        #expect(started == Set(kinds))
    }

    /// Each pane is in one group of the sidebar, in the three groups and
    /// the order that Ethan gave (issue 1607).
    @Test
    func each_pane_is_in_one_group() {
        #expect(SettingsPane.groups.flatMap(\.self).sorted { $0.id < $1.id } == SettingsPane.allCases.sorted { $0.id < $1.id })
        #expect(SettingsPane.groups == [
            [.general, .appearance, .animations],
            [.intelligence, .quickTerminal, .widgets, .passwords],
            [.extensions, .keymaps, .updates],
        ])
        #expect(SettingsPane.visibleGroups[1].first == (ProjectMemory.isSupported ? .intelligence : .quickTerminal))
        #expect(SettingsPane.visibleGroups.allSatisfy { !$0.isEmpty })
        #expect(SettingsPane.visibleGroups.joined().contains(.intelligence) == ProjectMemory.isSupported)
    }

    /// The Settings window with the pane selected in its sidebar.
    private func settings(at pane: SettingsPane) async throws -> NSWindow {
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
        let sidebar = try #require(await wait { views(NSTableView.self, in: window).first { $0.numberOfRows > 0 } })
        try sidebar.selectRowIndexes([#require(sidebar.row(of: pane))], byExtendingSelection: false)
        return window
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

extension NSTableView {
    /// The row of `pane` in the sidebar of Settings. The list has a row with
    /// no height before each group: its header, which Macterm leaves empty.
    func row(of pane: SettingsPane) -> Int? {
        let rows = (0 ..< numberOfRows).filter { rect(ofRow: $0).height > 0 }
        guard let index = SettingsPane.visible.firstIndex(of: pane), rows.indices.contains(index) else { return nil }
        return rows[index]
    }
}
