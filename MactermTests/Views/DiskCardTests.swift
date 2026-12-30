import AppKit
@testable import Macterm
import SwiftUI
import Testing

@MainActor
struct DiskCardTests {
    typealias Place = DiskCardContent.Place

    private static let space = DiskReader.Space(available: 120_000_000_000, total: 500_000_000_000, volumeName: "Macintosh HD")
    private static let host = Place.host(destination: "me@box", host: "box", directory: "~/app")

    // MARK: - The place

    @Test
    func a_project_shows_its_own_volume_and_a_remote_project_its_hosts() {
        #expect(Place(path: "/tmp/app/", isPreview: false) == .local("/tmp/app"))
        #expect(Place(path: "me@box:~/app", isPreview: false) == Self.host)
        #expect(Place(path: "", isPreview: false) == .noFolder)
    }

    @Test
    func a_preview_reads_this_mac() {
        #expect(Place(path: "/tmp/app", isPreview: true) == .local("/tmp/app"))
        #expect(Place(path: "me@box:~/app", isPreview: true) == .local(ProjectPath.currentHome))
        #expect(Place(path: "", isPreview: true) == .local(ProjectPath.currentHome))
    }

    // MARK: - The state

    @Test
    func the_card_says_why_it_has_no_space() {
        #expect(DiskCardContent.state(.noFolder, readings: [], link: nil) == .unavailable(.noFolder))
        #expect(DiskCardContent.state(.local("/x"), readings: [], link: nil) == .reading)
        #expect(DiskCardContent.state(.local("/x"), readings: [.unreadable], link: nil) == .unavailable(.unreadable(host: nil)))
        #expect(DiskCardContent.state(Self.host, readings: [], link: .connected) == .reading)
        #expect(DiskCardContent.state(Self.host, readings: [.unreadable], link: .connected) == .unavailable(.unreadable(host: "box")))
        #expect(DiskCardContent
            .state(Self.host, readings: [.unreachable], link: .unreachable) == .unavailable(.host(.noConnection(host: "box"))))
        #expect(DiskCardContent.state(Self.host, readings: [.space(Self.space), .noServer], link: .noServer)
            == .unavailable(.host(.noServer(host: "box"))))
        // The user installed the server, and then the connection was lost.
        #expect(DiskCardContent.state(Self.host, readings: [.noServer, .unreachable], link: .unreachable)
            == .unavailable(.host(.noConnection(host: "box"))))
    }

    @Test
    func a_host_that_does_not_answer_keeps_the_last_space() {
        let old = DiskReader.Space(available: 1, total: 2, volumeName: "/")
        #expect(DiskCardContent
            .state(Self.host, readings: [.space(old), .space(Self.space), .unreachable], link: .unreachable) == .space(Self.space))
        // A folder that went away is a fact, not a flaky link.
        #expect(DiskCardContent.state(Self.host, readings: [.space(old), .unreadable, .unreachable], link: .unreachable)
            == .unavailable(.unreadable(host: "box")))
    }

    /// UI review 1487: the reason is the one of the host's link now, not the
    /// one of the last read.
    @Test
    func the_reason_follows_the_link_of_the_host() {
        let noServer = DiskCardContent.State.unavailable(.host(.noServer(host: "box")))
        let noConnection = DiskCardContent.State.unavailable(.host(.noConnection(host: "box")))
        func state(_ link: HostLink.Status, _ readings: [DiskReader.Reading]) -> DiskCardContent.State {
            DiskCardContent.state(Self.host, readings: readings, link: link)
        }
        // Before the first read.
        #expect(state(.unreachable, []) == noConnection)
        #expect(state(.noServer, []) == noServer)
        #expect(state(.connecting, []) == .reading)
        #expect(state(.connected, []) == .reading)
        // The user declined the server, or installed it.
        #expect(state(.noServer, [.space(Self.space)]) == noServer)
        #expect(state(.connected, [.noServer]) == .reading)
        // A lost host keeps its space for the time of the readings.
        #expect(state(.unreachable, [.space(Self.space)]) == .space(Self.space))
        #expect(state(.unreachable, [.unreadable]) == .unavailable(.unreadable(host: "box")))
        // A connect keeps what the card says.
        #expect(state(.connecting, [.noServer]) == noServer)
        #expect(state(.connecting, [.unreachable]) == noConnection)
        // The link is up, and the read got no answer.
        #expect(state(.connected, [.unreachable]) == noConnection)
    }

    // MARK: - The texts

    @Test
    func the_texts_have_the_values() {
        #expect(DiskCardContent.accessibilityLabel(.space(Self.space)) == "Disk, 120 GB free of 500 GB")
        #expect(DiskCardContent.accessibilityLabel(.reading) == "Disk, no value yet")
        #expect(DiskCardContent.accessibilityLabel(.unavailable(.noFolder)) == "Disk")
        #expect(DiskCardContent.freeOfTotal(500_000_000_000) == "free of 500 GB")
        // 3 digits, so that a small card shows it at the full type size.
        #expect(DiskCardContent.bytes(494_384_795_648) == "494 GB")
        // The number of the card keeps its zeros, so that it rolls (UI review 1488).
        #expect(DiskCardContent.number(12_000_000_000) == "12.0 GB")
        #expect(DiskCardContent.number(9_996_000_000) == "10.0 GB")
        #expect(DiskCardContent.number(99_960_000_000) == "100 GB")
        #expect(DiskCardContent.number(999_600_000_000) == "1.00 TB")
        #expect(DiskCardContent.number(3_000_000_000) == "3.00 GB")
        #expect(DiskCardContent.usedFraction(Self.space) == 0.76)
        #expect(DiskCardContent.usedFraction(.init(available: 3, total: 2, volumeName: nil)) == 0)
    }

    // MARK: - The size

    /// The inside of a small card: its inset and the 5 pt of the `GroupBox`
    /// on each side.
    private static let smallBody = ProjectScreenGrid.length(CardSize.small.span.columns) - 2 * (ExtensionCardMetrics.inset + 5)

    /// Also with a long host name, which is in the help text and not in the
    /// line (UI review 1172).
    @Test
    func each_reason_fits_one_line_of_a_small_card() {
        let host = "build-server-eu-west-1.internal.example.com"
        let ofHost: [HostUnavailable] = [.noServer(host: host), .noConnection(host: host), .tooOld(host: host)]
        for reason in [DiskCardContent.Unavailable.noFolder, .unreadable(host: host)] + ofHost.map({ .host($0) }) {
            let width = NSHostingView(rootView: CardReasonView(line: reason.line, text: reason.text).fixedSize()).fittingSize.width
            #expect(width <= Self.smallBody, "\(reason.line): \(width) pt of \(Self.smallBody) pt")
        }
        #expect(DiskCardContent.Unavailable.unreadable(host: host).text.contains(host))
        #expect(ofHost.allSatisfy { $0.text.contains(host) })
        #expect(ofHost.map(\.line) == ["No server", "No connection", "Old server"])
    }

    @Test
    func a_long_size_fits_a_small_card() {
        let number = NSHostingView(rootView: SystemCardNumber(text: "8.88 TB", value: 8.88e12).fixedSize()).fittingSize.width
        #expect(number <= Self.smallBody, "\(number) pt of \(Self.smallBody) pt")
        // The line under it, in each language of the catalog.
        for text in ["free of 8.88 TB", "8.88 TB 중 여유", "可用，共 8.88 TB"] {
            let line = NSHostingView(rootView: Text(verbatim: text).font(.callout).fixedSize()).fittingSize.width
            #expect(line <= Self.smallBody, "\(text): \(line) pt of \(Self.smallBody) pt")
        }
    }

    @Test(arguments: [CardSize.small, .medium])
    func the_card_fits_each_size(size: CardSize) {
        let width = ProjectScreenGrid.length(size.span.columns)
        let content = DiskCardContent(state: .space(Self.space), layout: SystemCardLayout(size: size, onLattice: true))
        let box = SystemCardBox(
            title: "Disk",
            symbol: "internaldrive",
            isRemote: true,
            layout: SystemCardLayout(size: size, onLattice: true),
            accessibilityLabel: ""
        ) { content }
        let needed = NSHostingView(rootView: box.frame(width: width)).fittingSize.height
        let card = ProjectScreenGrid.height(size.span.rows)
        // The room of the system cards: text can be taller on another Mac.
        #expect(needed + 4 <= card, "\(size): \(needed) pt of \(card) pt")
    }
}
