import Foundation
@testable import Macterm
import Testing

/// Which hosts the bar of the project screen names. What Connect does is in
/// `RemoteHostTests` and `RemoteHostsTests`.
@MainActor
struct LostHostTests {
    private func pane(_ path: String, lost: Bool = false, reconnecting: Bool = false) -> Pane {
        let pane = Pane(projectPath: path, projectID: UUID())
        pane.setRemoteLink(lost: lost, reconnecting: reconnecting)
        return pane
    }

    @Test
    func each_host_of_a_lost_pane_has_one_row_in_the_order_of_the_panes() {
        let panes = [pane("me@box:/srv", lost: true), pane("other:/srv", lost: true), pane("me@box:/tmp", lost: true)]
        let hosts = LostHost.hosts(of: panes)
        #expect(hosts.map(\.name) == ["box", "other"])
        #expect(hosts.map(\.id) == ["me@box", "other"])
        #expect(hosts.map(\.panes.count) == [2, 1])
    }

    @Test
    func a_live_a_local_and_a_new_pane_give_no_row() {
        let new = Pane(projectPath: "box:/srv", projectID: UUID())
        // A slow first connect has lost nothing.
        let slow = pane("box:/srv", reconnecting: true)
        #expect(LostHost.hosts(of: [pane("box:/srv"), pane("/tmp", lost: true), new, slow]).isEmpty)
    }

    @Test
    func one_pane_that_tries_again_makes_the_row_reconnecting() {
        let lost = pane("tries:/srv", lost: true)
        #expect(LostHost.hosts(of: [lost]).first?.badge == .lost)
        let trying = pane("tries:/srv", lost: true, reconnecting: true)
        #expect(LostHost.hosts(of: [lost, trying]).first?.badge == .reconnecting)
    }
}
