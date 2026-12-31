import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The welcome view in pane areas of different widths, in a window that the
/// test does not show: which texts fit is a fact of the laid-out view.
@MainActor
struct WelcomeViewTests {
    private static let hints = ["New project", "New scratch tab", "Command palette", "Toggle sidebar"]

    private func texts(width: CGFloat, height: CGFloat = 400) throws -> [String] {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        // SwiftUI makes the elements only while an assistive app runs, which
        // this value says for the one view.
        window.contentView = NSHostingView(rootView: WelcomeView().environment(\.accessibilityEnabled, true))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(window.frame.size == NSSize(width: width, height: height))
        /// SwiftUI's elements answer the selectors, but do not have the
        /// protocol of AppKit.
        func get(_ name: String, of element: NSObject) -> Any? {
            let selector = Selector(name)
            return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() : nil
        }
        func texts(in element: NSObject) -> [String] {
            (get("accessibilityChildren", of: element) as? [NSObject] ?? []).flatMap { child in
                [get("accessibilityLabel", of: child) ?? get("accessibilityValue", of: child)]
                    .compactMap { $0 as? String } + texts(in: child)
            }
        }
        return try texts(in: #require(window.contentView))
    }

    /// 160 pt: a window of 560 pt with the widest sidebar.
    @Test(arguments: [160, 180, 260, 700] as [CGFloat])
    func each_hint_shows_with_its_keys(width: CGFloat) throws {
        let texts = try texts(width: width)
        #expect(texts.contains("No project selected"))
        #expect(texts.filter(Self.hints.contains) == Self.hints)
        #expect(texts.count == 2 + 2 * Self.hints.count, "\(texts)")
    }

    /// The hints go as a whole where they do not fit.
    @Test(arguments: [(80, 400), (120, 400), (700, 90)] as [(CGFloat, CGFloat)])
    func a_small_pane_area_shows_the_heading_only(width: CGFloat, height: CGFloat) throws {
        #expect(try texts(width: width, height: height) == [appDisplayName, "No project selected"])
    }

    @Test
    func it_has_no_smallest_size() {
        let size = NSHostingController(rootView: WelcomeView()).sizeThatFits(in: NSSize(width: 1, height: 1))
        #expect(size.width <= 1)
        #expect(size.height <= 1)
    }
}
