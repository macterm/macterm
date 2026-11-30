import AppKit
@testable import Macterm
import SwiftUI
import Testing

@MainActor
struct SidebarDropHighlightTests {
    /// The highlight goes on the row view of the row that holds the probe,
    /// and on no other row. It goes off with the flag.
    @Test
    func the_row_of_the_target_header_gets_the_system_drop_highlight() async throws {
        let target = TargetFlag()
        let content = List {
            ForEach(["A", "B", "C"], id: \.self) { name in
                Text(name).background {
                    SidebarRowDropHighlight(isOn: target.name == name)
                }
            }
        }
        .listStyle(.sidebar)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: content)
        window.layoutIfNeeded()

        let outline = try #require(await poll {
            window.contentView.flatMap { Self.outlines(in: $0).first }.flatMap { $0.numberOfRows == 3 ? $0 : nil }
        })
        func highlighted() -> [Int] {
            (0 ..< 3).filter { outline.rowView(atRow: $0, makeIfNecessary: false)?.isTargetForDropOperation == true }
        }
        #expect(highlighted().isEmpty)

        target.name = "B"
        #expect(await poll { highlighted() == [1] ? true : nil } == true)
        target.name = "C"
        #expect(await poll { highlighted() == [2] ? true : nil } == true)
        target.name = nil
        #expect(await poll { highlighted().isEmpty ? true : nil } == true)
    }

    private static func outlines(in view: NSView) -> [NSOutlineView] {
        (view as? NSOutlineView).map { [$0] } ?? view.subviews.flatMap { outlines(in: $0) }
    }

    /// Polls until `read` gives a value, sleeping between tries, for up to
    /// two seconds.
    private func poll<Value>(_ read: () -> Value?) async -> Value? {
        for _ in 0 ..< 100 {
            if let value = read() { return value }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }
}

@MainActor @Observable
private final class TargetFlag {
    var name: String?
}
