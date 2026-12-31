import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The welcome view in pane areas of different widths, in a window that the
/// test does not show: which texts fit is a fact of the laid-out view.
@MainActor
struct WelcomeViewTests {
    private static let hints = ["New project", "New scratch tab", "Command palette", "Toggle sidebar"]

    private func elements(width: CGFloat, height: CGFloat = 400) throws -> [AccessibilityElement] {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: WelcomeView().environment(\.accessibilityEnabled, true))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(window.frame.size == NSSize(width: width, height: height))
        return try #require(window.contentView).accessibilityElements
    }

    /// 160 pt: a window of 560 pt with the widest sidebar.
    @Test(arguments: [160, 180, 260, 700] as [CGFloat])
    func each_hint_shows_with_its_keys(width: CGFloat) throws {
        let texts = try elements(width: width).map(\.text)
        #expect(texts.contains("No project selected"))
        #expect(texts.filter(Self.hints.contains) == Self.hints)
        #expect(texts.count == 2 + 2 * Self.hints.count, "\(texts)")
    }

    /// Only a pane area with no place for the large title gets the small one.
    @Test
    func the_title_is_small_only_in_a_narrow_pane_area() throws {
        func title(width: CGFloat) throws -> NSSize {
            try #require(elements(width: width).first { $0.text == appDisplayName }).frame.size
        }
        let large = try title(width: 700)
        #expect(try title(width: 260) == large)
        #expect(try title(width: 160).height < large.height)
    }

    /// The hints go as a whole where they do not fit.
    @Test(arguments: [(80, 400), (120, 400), (700, 90)] as [(CGFloat, CGFloat)])
    func a_small_pane_area_shows_the_heading_only(width: CGFloat, height: CGFloat) throws {
        #expect(try elements(width: width, height: height).map(\.text) == [appDisplayName, "No project selected"])
    }

    @Test
    func it_has_no_smallest_size() {
        let size = NSHostingController(rootView: WelcomeView()).sizeThatFits(in: NSSize(width: 1, height: 1))
        #expect(size.width <= 1)
        #expect(size.height <= 1)
    }
}
