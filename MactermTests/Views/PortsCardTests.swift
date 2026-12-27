import AppKit
@testable import Macterm
import SwiftUI
import Testing

@MainActor
struct PortsCardTests {
    private static let ports = (0 ..< 12).map { ListeningPort(number: UInt16(65500 + $0), process: "node") }

    @Test
    func a_port_opens_its_address_on_this_mac() {
        #expect(PortsCardContent.address(ListeningPort(number: 5173, process: "node")) == "http://localhost:5173")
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

    @Test
    func a_small_card_has_the_short_line_of_a_remote_project() {
        #expect(PortsCardContent.remoteLine(.small) == "Not available")
        #expect(PortsCardContent.remoteLine(.medium) == "Not available for a remote project")
    }

    // MARK: - The size

    /// The inside of a card: its inset and the 5 pt of the `GroupBox` on
    /// each side.
    private static func body(_ size: CardSize) -> CGFloat {
        ProjectScreenGrid.length(size.span.columns) - 2 * (ExtensionCardMetrics.inset + 5)
    }

    @Test(arguments: [("No open ports", CardSize.small), ("Not available", .small), ("Not available for a remote project", .medium)])
    func each_line_fits_its_card(line: String, size: CardSize) {
        let width = NSHostingView(rootView: CardReasonView(line: line, text: "").fixedSize()).fittingSize.width
        #expect(width <= Self.body(size), "\(line): \(width) pt of \(Self.body(size)) pt")
    }

    /// The rows that each size holds, with 4 pt of room: text can be a
    /// little taller on another Mac. One more row does not fit.
    @Test(arguments: [(CardSize.small, 3), (.medium, 3), (.large, 9)])
    func each_size_holds_its_rows(size: CardSize, count: Int) {
        let rows = PortRows(ports: Self.ports, showsProcess: size != .small)
        func needed(_ count: Int) -> CGFloat {
            let card = CardBox(accessibilityLabel: "") {
                CardBoxTitle(name: "Ports", symbol: "cable.connector")
            } content: {
                rows.list(count)
            }
            return NSHostingView(rootView: card.frame(width: ProjectScreenGrid.length(size.span.columns))).fittingSize.height
        }
        let height = ProjectScreenGrid.height(size.span.rows)
        #expect(needed(count) + 4 <= height, "\(size): \(needed(count)) pt of \(height) pt")
        #expect(needed(count + 1) > height, "\(size): \(needed(count + 1)) pt of \(height) pt")
    }
}
