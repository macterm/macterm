import AppKit
@testable import Macterm
import SwiftUI
import Testing

@MainActor
struct SidebarDropHighlightTests {
    /// The highlight goes on the row view of the row that holds the probe,
    /// and on no other row. It goes off with the flag.
    @Test
    func the_row_of_the_target_header_gets_the_drop_highlight() async throws {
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
            (0 ..< 3).filter {
                let row = outline.rowView(atRow: $0, makeIfNecessary: false)
                return row?.isSelected == true && row?.isEmphasized == true
            }
        }
        #expect(highlighted().isEmpty)

        target.name = "B"
        #expect(await poll { highlighted() == [1] ? true : nil } == true)
        target.name = "C"
        #expect(await poll { highlighted() == [2] ? true : nil } == true)
        target.name = nil
        #expect(await poll { highlighted().isEmpty ? true : nil } == true)
    }

    /// The highlight is the selection pill of the row: the same frame,
    /// inset and corners as a selected row, and nothing at the edges of the
    /// row. The outline's selection does not change, and a selected row
    /// stays selected after it.
    @Test
    func the_highlight_has_the_shape_of_a_selected_row() async throws {
        let target = TargetFlag()
        let selection = SelectionFlag()
        let content = List(selection: Binding(get: { selection.id }, set: { selection.id = $0 })) {
            ForEach(["A", "B", "C"], id: \.self) { name in
                Text("Project").tag(name).background {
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
            window.contentView.flatMap { Self.outlines(in: $0).first }.flatMap {
                $0.numberOfRows == 3 && $0.rowView(atRow: 0, makeIfNecessary: false)?.isSelected == true ? $0 : nil
            }
        })
        func row(_ index: Int) throws -> NSTableRowView {
            try #require(outline.rowView(atRow: index, makeIfNecessary: false))
        }
        let selected = try row(0)
        let plain = try Self.coverage(of: row(2))

        target.name = "C"
        #expect(await poll { (try? row(2))?.isSelected == true ? true : nil } == true)
        let highlighted = try row(2)
        #expect(!highlighted.isTargetForDropOperation)
        #expect(outline.selectedRowIndexes == IndexSet(integer: 0))
        // Each pixel that the pill covers in the selected row, it covers in
        // the highlighted row, and no other pixel: the label is the same.
        let pill = Self.coverage(of: selected)
        let drawn = Self.coverage(of: highlighted)
        #expect(pill.count > plain.count)
        #expect(drawn == pill)
        #expect(highlighted.subviews.map(\.frame) == selected.subviews.map(\.frame))

        target.name = nil
        #expect(await poll { (try? row(2))?.isSelected == false ? true : nil } == true)
        #expect(try Self.coverage(of: row(2)) == plain)

        // Why not the drop target property of the row view: it also draws a
        // bar across the full width, in the gap style of the sidebar too.
        outline.draggingDestinationFeedbackStyle = .gap
        let other = try row(1)
        other.isTargetForDropOperation = true
        let bar = Self.coverage(of: other)
        other.isTargetForDropOperation = false
        let width = Int(other.bounds.width * (window.backingScaleFactor))
        let middle = Int(other.bounds.height * window.backingScaleFactor) / 2
        #expect(bar.contains(middle * width) && bar.contains(middle * width + width - 1))
        #expect(!pill.contains(middle * width) && !pill.contains(middle * width + width - 1))

        // The selected row: the highlight goes on it and off it, and the row
        // stays selected.
        let emphasis = selected.isEmphasized
        target.name = "A"
        #expect(await poll { selected.isEmphasized ? true : nil } == true)
        target.name = nil
        #expect(await poll { selected.isEmphasized == emphasis ? true : nil } == true)
        #expect(selected.isSelected)
        #expect(outline.selectedRowIndexes == IndexSet(integer: 0))
    }

    /// The new-tab action of a header stays hidden while the header is the
    /// target of a drop, also with the pointer on it.
    @Test
    func the_new_tab_action_hides_on_a_drop_target() {
        #expect(SidebarProjectAction.isRevealed(isInteractive: true, isEnabled: true, isHovered: true, isDropTarget: false))
        #expect(!SidebarProjectAction.isRevealed(isInteractive: true, isEnabled: true, isHovered: true, isDropTarget: true))
        #expect(!SidebarProjectAction.isRevealed(isInteractive: true, isEnabled: true, isHovered: false, isDropTarget: false))
    }

    /// The pixels of `view` that are not clear, rendered offscreen.
    private static func coverage(of view: NSView) -> Set<Int> {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return [] }
        view.cacheDisplay(in: view.bounds, to: rep)
        var covered = Set<Int>()
        for y in 0 ..< rep.pixelsHigh {
            for x in 0 ..< rep.pixelsWide where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1 {
                covered.insert(y * rep.pixelsWide + x)
            }
        }
        return covered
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

@MainActor @Observable
private final class SelectionFlag {
    var id: String? = "A"
}
