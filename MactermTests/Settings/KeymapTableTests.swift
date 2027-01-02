import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The cost of a row of the Keymaps table (issue 1609): a scroll from the top
/// to the end and back reuses the cells, so the table makes the AppKit views
/// of a row for about one screen of rows, not for each row that comes into
/// view. The height of the table is known before a row shows, and a scroll
/// does not change it. The table runs in a grouped form in a window that is
/// not shown, because the rows that the table makes are a fact of the
/// laid-out view.
@MainActor
@Suite(.serialized)
struct KeymapTableTests {
    private struct Item: Identifiable {
        let id: Int
    }

    private typealias Table = KeymapTable<Item, AnyView>

    @MainActor
    private struct Harness {
        let window: NSWindow
        let scrollView: NSScrollView
        let table: Table.TableView

        init(count: Int) async throws {
            let items = (0 ..< count).map(Item.init)
            window = NSWindow(
                contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: CGSize(width: 600, height: 500)),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: Form {
                Section {
                    Text(verbatim: "Above the table")
                    Table(items, kind: { _ in "keybind" }, heightKey: { _ in 0 }, row: { item in
                        // The parts of a real Keymaps row that make AppKit views:
                        // the keybind button with its hover area, clear badge and
                        // help areas.
                        AnyView(VStack(spacing: 0) {
                            HStack {
                                Text(verbatim: "Action \(item.id)")
                                Spacer(minLength: 0)
                                KeybindButton(
                                    shortcut: "cmd+shift+k", isCapturing: false, isUnmapped: false,
                                    onRecord: {}, onClear: {}
                                )
                                .frame(width: 140)
                            }
                            .padding(.vertical, 10)
                            Divider()
                        })
                    })
                }
            }
            .formStyle(.grouped))
            window.alphaValue = 0
            window.orderFrontRegardless()
            try await Task.sleep(for: .milliseconds(300))
            window.contentView?.layoutSubtreeIfNeeded()
            let content = try #require(window.contentView)
            table = try #require(Self.find(Table.TableView.self, in: content))
            scrollView = try #require(table.enclosingScrollView)
        }

        private static func find<View: NSView>(_: View.Type, in view: NSView) -> View? {
            if let view = view as? View { return view }
            return view.subviews.lazy.compactMap { find(View.self, in: $0) }.first
        }

        var coordinator: Table.Coordinator? {
            table.delegate as? Table.Coordinator
        }

        /// Scrolls the form to `y` and lets the table load the rows in view.
        func scroll(to y: CGFloat) {
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }

        var documentHeight: CGFloat {
            scrollView.documentView?.frame.height ?? 0
        }

        func close() {
            window.orderOut(nil)
            window.close()
        }
    }

    @Test
    func a_scroll_reuses_the_cells_and_keeps_the_height() async throws {
        let harness = try await Harness(count: 150)
        defer { harness.close() }
        let coordinator = try #require(harness.coordinator)
        let height = harness.documentHeight
        let rowHeight = harness.table.rect(ofRow: 0).height
        try #require(rowHeight > 0)
        // The whole table has its height before a scroll: 150 rows of one height.
        #expect(abs(harness.table.frame.height - 150 * rowHeight) < 1)

        let shown = Int((harness.scrollView.contentView.bounds.height / rowHeight).rounded(.up))
        let end = max(0, height - harness.scrollView.contentView.bounds.height)
        var y: CGFloat = 0
        while y < end {
            harness.scroll(to: y)
            #expect(harness.documentHeight == height)
            y += rowHeight / 3
        }
        while y > 0 {
            y = max(0, y - rowHeight / 3)
            harness.scroll(to: y)
            #expect(harness.documentHeight == height)
        }

        // About one screen of rows, with room for the rows that AppKit keeps
        // ready above and below the view. A layout that makes a row for each
        // row that comes into view makes all 150.
        #expect(coordinator.cellsMade > 0)
        #expect(coordinator.cellsMade <= 2 * shown + 8, "made \(coordinator.cellsMade) cells for \(shown) rows in view")
    }
}
