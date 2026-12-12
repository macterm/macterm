@testable import Macterm
import Testing

@MainActor
struct SidebarProjectActionTests {
    /// The new-tab action of a header shows only on a live row with the
    /// preference on and the pointer on the row.
    @Test
    func the_new_tab_action_shows_only_under_the_pointer() {
        #expect(SidebarProjectAction.isRevealed(isInteractive: true, isEnabled: true, isHovered: true))
        #expect(!SidebarProjectAction.isRevealed(isInteractive: true, isEnabled: true, isHovered: false))
        #expect(!SidebarProjectAction.isRevealed(isInteractive: true, isEnabled: false, isHovered: true))
        #expect(!SidebarProjectAction.isRevealed(isInteractive: false, isEnabled: true, isHovered: true))
    }
}
