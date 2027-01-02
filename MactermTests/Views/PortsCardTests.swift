import AppKit
@testable import Macterm
import SwiftUI
import Testing

@MainActor
struct PortsCardTests {
    private static let ports = (0 ..< 12).map { ListeningPort(number: UInt16(65500 + $0), process: "node") }

    @Test
    func a_port_opens_its_address_on_this_mac() {
        #expect(PortLink(ListeningPort(number: 5173, process: "node"), on: nil) == .open("http://localhost:5173"))
        // The loopback of this Mac opens.
        let local = ListeningPort(number: 80, process: "web", loopbackOnly: true)
        #expect(PortLink(local, on: nil) == .open("http://localhost:80"))
    }

    @Test
    func a_port_of_a_host_opens_at_the_address_of_the_host() {
        let port = ListeningPort(number: 3000, process: "node")
        #expect(PortLink(port, on: PortHost(name: "box", address: "10.0.0.5")) == .open("http://10.0.0.5:3000"))
        #expect(PortLink(port, on: PortHost(name: "box", address: "fe80::1")) == .open("http://[fe80::1]:3000"))
    }

    @Test
    func a_loopback_port_of_a_host_has_no_click_and_says_why() {
        let port = ListeningPort(number: 3000, process: "node", loopbackOnly: true)
        guard case let .closed(reason) = PortLink(port, on: PortHost(name: "box", address: "10.0.0.5")) else {
            Issue.record("it opens")
            return
        }
        #expect(reason.contains("3000") && reason.contains("box"))
    }

    @Test
    func the_label_lists_the_ports() {
        #expect(PortsCardContent.accessibilityLabel([]) == "Ports")
        let two = [ListeningPort(number: 3000, process: "node"), ListeningPort(number: 5173, process: "node")]
        #expect(PortsCardContent.accessibilityLabel(two) == "Ports: 3000 and 5173")
        // Not a port that no card shows.
        #expect(PortsCardContent.accessibilityLabel(Self.ports).contains("65509"))
        #expect(!PortsCardContent.accessibilityLabel(Self.ports).contains("65510"))
    }

    // MARK: - The hover

    /// The pointer on a row draws a fill behind it, and only there. A card
    /// that runs nothing (`StillCard`) draws none.
    @Test(arguments: [false, true])
    func the_row_under_the_pointer_has_a_fill(isStill: Bool) async throws {
        let size = CGSize(width: 104, height: 60)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: size),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = NSHostingView(rootView: PortRows(ports: Array(Self.ports.prefix(2)), showsProcess: false)
            .environment(\.isStillCard, isStill)
            .frame(width: size.width, height: size.height, alignment: .top)
            .background(Color.white))
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { window.close() }
        let host = try #require(window.contentView)

        func trackers(in view: NSView) -> [RowHoverTracker.TrackerView] {
            if let view = view as? RowHoverTracker.TrackerView { return [view] }
            return view.subviews.flatMap { trackers(in: $0) }
        }
        for _ in 0 ..< 100 where trackers(in: host).count < 2 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        let rows = trackers(in: host).map { ($0, $0.convert($0.bounds, to: host)) }
            .sorted { $0.1.midY < $1.1.midY }
        try #require(rows.count == 2)
        let first = rows[0].1
        #expect(first.width == size.width + 2 * PortRow.overhang, "the fill goes past the text")

        /// Whether the middle of a row, where no text is, is not white.
        func hasFill(_ row: NSRect) throws -> Bool {
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let scale = CGFloat(rep.pixelsWide) / host.bounds.width
            let color = try #require(rep.colorAt(x: Int(80 * scale), y: Int(row.midY * scale))?.usingColorSpace(.sRGB))
            return color.redComponent < 0.99
        }
        /// Waits for the fill of a row to come or go.
        func waitForFill(_ row: NSRect, _ wanted: Bool) async throws -> Bool {
            for _ in 0 ..< 100 where try hasFill(row) != wanted {
                try await Task.sleep(for: .milliseconds(20))
            }
            return try hasFill(row) == wanted
        }
        #expect(try !hasFill(rows[0].1))
        rows[0].0.onHoverChanged?(true)
        if isStill {
            // Time for a fill that must not come.
            try await Task.sleep(for: .milliseconds(200))
            #expect(try !hasFill(rows[0].1))
        } else {
            #expect(try await waitForFill(rows[0].1, true))
        }
        #expect(try !hasFill(rows[1].1))
        rows[0].0.onHoverChanged?(false)
        #expect(try await waitForFill(rows[0].1, false))
    }

    // MARK: - The size

    /// The inside of a card: its inset and the 5 pt of the `GroupBox` on
    /// each side.
    private static func body(_ size: CardSize) -> CGFloat {
        ProjectScreenGrid.length(size.span.columns) - 2 * (ExtensionCardMetrics.inset + 5)
    }

    @Test(arguments: [("No open ports", CardSize.small), ("No server", .small), ("Old server", .small)])
    func each_line_fits_its_card(line: String, size: CardSize) {
        let width = NSHostingView(rootView: CardReasonView(line: line, text: "").fixedSize()).fittingSize.width
        #expect(width <= Self.body(size), "\(line): \(width) pt of \(Self.body(size)) pt")
    }

    /// The rows that each size holds, with 4 pt of room: text can be a
    /// little taller on another Mac. One more row does not fit.
    @Test(arguments: [(CardSize.small, 3), (.medium, 3), (.large, 9)])
    func each_size_holds_its_rows(size: CardSize, count: Int) {
        func needed(_ count: Int) -> CGFloat {
            let card = CardBox(accessibilityLabel: "") {
                CardBoxTitle(name: "Ports", symbol: "cable.connector")
            } content: {
                PortRows(ports: Array(Self.ports.prefix(count)), showsProcess: size != .small)
                    .fixedSize(horizontal: false, vertical: true)
            }
            return NSHostingView(rootView: card.frame(width: ProjectScreenGrid.length(size.span.columns))).fittingSize.height
        }
        let height = ProjectScreenGrid.height(size.span.rows)
        #expect(needed(count) + 4 <= height, "\(size): \(needed(count)) pt of \(height) pt")
        #expect(needed(count + 1) > height, "\(size): \(needed(count + 1)) pt of \(height) pt")
    }
}
