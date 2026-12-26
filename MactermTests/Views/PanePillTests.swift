import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// Every badge in a pane's corner has the same height. This measures the
/// laid-out views, so a badge with its own chrome, font or icon fails.
@MainActor
struct PanePillTests {
    static func height(_ view: some View) -> CGFloat {
        NSHostingView(rootView: view).fittingSize.height
    }

    static var badges: [(String, CGFloat)] {
        [
            ("Read-Only", height(ModePill(title: "Read-Only", systemImage: "eye", help: "") {})),
            ("Copy Mode", height(ModePill(title: "Copy Mode", systemImage: "character.cursor.ibeam", help: "") {})),
            ("Outdated", height(ModePill(title: "Outdated", systemImage: "arrow.triangle.2.circlepath", help: "") {})),
            ("Zoomed", height(ZoomIndicator {})),
            ("Reconnecting", height(RemoteLinkPill(badge: .reconnecting))),
            ("Connection Lost", height(RemoteLinkPill(badge: .lost))),
            ("Secure Input", height(SecureInputBadge())),
            ("Program Running", height(ProgramStatusPill(badge: .working, status: nil))),
            ("Program Blocked", height(ProgramStatusPill(badge: .blocked(.question), status: nil))),
            ("Program Done", height(ProgramStatusPill(badge: .done, status: nil))),
        ]
    }

    @Test
    func every_badge_has_the_same_height() {
        let badges = Self.badges
        let heights = Set(badges.map(\.1))
        #expect(heights.count == 1, "\(badges)")
    }

    static func size(_ view: some View) -> CGSize {
        NSHostingView(rootView: view).fittingSize
    }

    static func label(_ systemImage: String, reveal: CGFloat) -> some View {
        PanePillLabel(title: "Connection Lost", reveal: reveal) { Image(systemName: systemImage) }
    }

    /// At rest a pill shows its icon only: the label is at least
    /// `iconSide` wide, and much narrower than its title.
    @Test
    func a_label_at_rest_is_its_icon_only() {
        let icons = ["eye", "character.cursor.ibeam", "lock.fill", "network.slash", "arrow.down.right.and.arrow.up.left"]
        for icon in icons {
            let width = Self.size(Self.label(icon, reveal: 0)).width
            #expect(width >= PanePill<EmptyView>.iconSide, "\(icon)")
            #expect(width < PanePill<EmptyView>.iconSide + 8, "\(icon)")
        }
    }

    /// The revealed title widens the label, step by step.
    @Test
    func the_revealed_title_widens_the_label() {
        let rest = Self.size(Self.label("network.slash", reveal: 0))
        let half = Self.size(Self.label("network.slash", reveal: 0.5))
        let shown = Self.size(Self.label("network.slash", reveal: 1))
        #expect(rest.width < half.width)
        #expect(half.width < shown.width)
        #expect(shown.width > rest.width + 40)
    }

    /// A long title ends in an ellipsis at `maxTitleWidth`.
    @Test
    func a_long_title_is_cut_to_its_width() {
        let long = String(repeating: "Building the release ", count: 15)
        let icon = Self.size(PanePillLabel(title: long, reveal: 0) { Image(systemName: "hammer") }).width
        let full = Self.size(PanePillLabel(title: long, reveal: 1) { Image(systemName: "hammer") }).width
        #expect(full <= icon + 4 + PanePill<EmptyView>.maxTitleWidth + 0.5, "\(full)")
        #expect(full > icon + 4 + PanePill<EmptyView>.maxTitleWidth - 1, "\(full)")
    }

    /// The program status pill shows its title at rest.
    @Test
    func the_program_status_pill_shows_its_title() {
        let program = Self.size(ProgramStatusPill(badge: .done, status: nil)).width
        let icon = Self.size(StatusPill(title: "Done") { Image(systemName: "checkmark.circle.fill") }).width
        #expect(program > icon + 20, "\(program) \(icon)")
    }

    /// An open pill is as wide as its own title, with no room for another
    /// title: the open `Reconnecting` pill is narrower than the open
    /// `Connection Lost` pill.
    @Test
    func an_open_pill_is_as_wide_as_its_own_title() {
        let widths = ["Reconnecting", "Connection Lost"].map { title in
            Self.size(PanePillLabel(title: title, reveal: 1) {
                Image(systemName: "network.slash")
            }).width
        }
        #expect(widths[0] < widths[1], "\(widths)")
        let icon = Self.size(PanePillLabel(title: "Reconnecting", reveal: 0) {
            Image(systemName: "network.slash")
        }).width
        let text = Self.size(Text("Reconnecting").fixedSize()).width
        // The icon, the gap of 4 pt and the title: nothing more.
        #expect(abs(widths[0] - (icon + 4 + text)) < 1, "\(widths[0]) \(icon) \(text)")
    }

    /// An open pill whose title gets shorter keeps the width of the earlier
    /// title, so it stays under the pointer. A longer title still widens it.
    @Test
    func an_open_pill_keeps_the_width_of_an_earlier_title() {
        func width(_ title: String, held: [String]) -> CGFloat {
            Self.size(PanePillLabel(title: title, heldTitles: held, reveal: 1) {
                Image(systemName: "character.cursor.ibeam")
            }).width
        }
        #expect(width("Visual", held: ["Visual Block"]) == width("Visual Block", held: []))
        #expect(width("Visual Block", held: ["Visual"]) == width("Visual Block", held: []))
        #expect(width("Visual", held: []) < width("Visual Block", held: []))
        /// At rest a held title adds no width.
        func rest(held: [String]) -> CGFloat {
            Self.size(PanePillLabel(title: "Visual", heldTitles: held, reveal: 0) {
                Image(systemName: "character.cursor.ibeam")
            }).width
        }
        #expect(rest(held: ["Visual Block"]) == rest(held: []))
    }

    /// Every whole badge at rest (chrome, padding and icon, the spinner too)
    /// is a circle of one size: as wide as it is high, whichever icon it
    /// shows (Ethan, issue 0879).
    @Test
    func every_badge_at_rest_is_a_circle_of_one_size() {
        let rest: [(String, CGSize)] = [
            ("Read-Only", Self.size(ModePill(title: "Read-Only", systemImage: "eye", help: "") {})),
            ("Copy Mode", Self.size(ModePill(title: "Copy Mode", systemImage: "character.cursor.ibeam", help: "") {})),
            ("Outdated", Self.size(ModePill(title: "Outdated", systemImage: "arrow.triangle.2.circlepath", help: "") {})),
            ("Zoomed", Self.size(ZoomIndicator {})),
            ("Reconnecting", Self.size(RemoteLinkPill(badge: .reconnecting))),
            ("Connection Lost", Self.size(RemoteLinkPill(badge: .lost))),
            ("Secure Input", Self.size(SecureInputBadge())),
        ]
        let side = PanePill<EmptyView>.iconSide + 2 * PanePill<EmptyView>.restInset
        for (name, size) in rest {
            #expect(size == CGSize(width: side, height: side), "\(name): \(size)")
        }
    }

    /// A badge that shows its title has `titleInset` at each end: the open
    /// pill is its label and two insets.
    @Test
    func an_open_badge_has_the_title_inset_at_each_end() {
        let pill = Self.size(ProgramStatusPill(badge: .done, status: nil)).width
        let label = Self.size(PanePillLabel(title: "Done", reveal: 1) {
            Image(systemName: "checkmark.circle.fill")
        }.font(PanePill<EmptyView>.font)).width
        #expect(abs(pill - (label + 2 * PanePill<EmptyView>.titleInset)) < 1, "\(pill) \(label)")
    }

    /// The arrow views in a hosted pill, after layout in a window that does
    /// not show.
    static func arrowViews(_ view: some View) -> [ArrowCursorArea.CursorView] {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 60),
            styleMask: [.borderless],
            backing: .buffered,
            defer: true
        )
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        return arrowViews(in: host)
    }

    static func arrowViews(in view: NSView) -> [ArrowCursorArea.CursorView] {
        (view as? ArrowCursorArea.CursorView).map { [$0] } ?? view.subviews.flatMap(arrowViews(in:))
    }

    /// The text of a Markdown pane in its scroll view, under a pill.
    struct TextUnderPill: NSViewRepresentable {
        let text: MarkdownTextView
        func makeNSView(context _: Context) -> NSScrollView {
            let scroll = NSScrollView()
            scroll.documentView = text
            return scroll
        }

        func updateNSView(_: NSScrollView, context _: Context) {}
    }

    /// The Markdown text sets no cursor in the arrow rects of a pill, on an
    /// entry, on each move and on a cursor update. So the arrow that the rects
    /// give at the entry stays. On the text, and at a corner of the pill's
    /// bounds (out of its capsule), the text sets its cursor.
    @Test
    func the_text_sets_no_cursor_in_the_arrow_rects_of_a_pill() throws {
        let text = MarkdownTextView.make()
        text.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        // One word, so that each line is full to its end.
        text.string = String(repeating: "x", count: 5000)
        let view = TextUnderPill(text: text)
            .overlay(alignment: .topTrailing) {
                ModePill(title: "Edit", systemImage: "pencil", help: "") {}.padding(.top, 8).padding(.trailing, 80)
            }
            .frame(width: 400, height: 300)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        // The margin of the text goes away from the pill.
        text.setFrameSize(NSSize(width: text.frame.width, height: 1000))
        text.scroll(NSPoint(x: 0, y: 100))

        let arrow = try #require(Self.arrowViews(in: host).first)
        let pill = arrow.convert(arrow.bounds, to: nil)
        let onText = NSPoint(x: 100, y: 100)
        func event(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
            switch type {
            case .mouseMoved:
                try #require(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
                ))
            default:
                try #require(NSEvent.enterExitEvent(
                    with: type, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
                ))
            }
        }

        // The text sets its cursor on the text, or this test proves nothing.
        NSCursor.arrow.set()
        try text.mouseEntered(with: event(.mouseEntered, at: onText))
        try text.mouseMoved(with: event(.mouseMoved, at: onText))
        #expect(NSCursor.current != NSCursor.arrow)

        // The rects give the arrow at the entry. Nothing in them changes it.
        NSCursor.arrow.set()
        let rects = ArrowCursorArea.CursorView.capsuleRects(in: arrow.bounds).map { arrow.convert($0, to: nil) }
        let points = [
            NSPoint(x: pill.midX, y: pill.midY),
            NSPoint(x: pill.minX + 2, y: pill.midY),
            NSPoint(x: pill.maxX - 2, y: pill.midY),
            NSPoint(x: pill.midX, y: pill.minY + 1),
            NSPoint(x: pill.midX, y: pill.maxY - 1),
        ]
        try text.mouseEntered(with: event(.mouseEntered, at: points[0]))
        for point in points {
            #expect(rects.contains { $0.contains(point) }, "\(point) has the arrow")
            try text.mouseMoved(with: event(.mouseMoved, at: point))
            try text.cursorUpdate(with: event(.cursorUpdate, at: point))
            #expect(NSCursor.current == NSCursor.arrow, "at \(point) in the pill \(pill)")
        }

        // A corner of the bounds is out of the capsule: no arrow, the text's cursor.
        let corner = NSPoint(x: pill.minX + 1, y: pill.maxY - 1)
        #expect(!rects.contains { $0.contains(corner) })
        #expect(text.cursor(at: text.convert(corner, from: nil)) == .iBeam, "at \(corner), visible \(text.visibleRect)")
        try text.cursorUpdate(with: event(.cursorUpdate, at: corner))
        #expect(NSCursor.current != NSCursor.arrow)
        NSCursor.arrow.set()

        // Back on the text, the text sets its cursor again.
        try text.mouseMoved(with: event(.mouseMoved, at: onText))
        try text.cursorUpdate(with: event(.cursorUpdate, at: onText))
        #expect(NSCursor.current != NSCursor.arrow)
    }

    /// A pill that takes clicks has the arrow over it, and the
    /// arrow takes no clicks. A status pill has none, so the pane's cursor
    /// stays.
    @Test
    func only_a_pill_that_takes_clicks_has_the_arrow() {
        let mode = Self.arrowViews(ModePill(title: "Edit", systemImage: "pencil", help: "") {})
        #expect(mode.count == 1)
        #expect(mode.first.map { $0.hitTest(NSPoint(x: 1, y: 1)) == nil } == true)
        #expect(Self.arrowViews(ZoomIndicator {}).count == 1)
        #expect(Self.arrowViews(RemoteLinkPill(badge: .lost)).isEmpty)
        #expect(Self.arrowViews(ProgramStatusPill(badge: .done, status: nil)).isEmpty)
    }
}
