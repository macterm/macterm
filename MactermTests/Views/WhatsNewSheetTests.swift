@testable import Macterm
import Testing

@MainActor
struct WhatsNewSheetTests {
    @Test
    func each_feature_has_one_page_in_order_with_its_clip() {
        let pages = WhatsNewPage.pages(insightsSupported: true)
        #expect(pages.map(\.clip) == [.nestedProjects, .remoteHost, nil, .projectInsights, .programStatus, nil])
        #expect(Set(pages.map(\.text)).count == pages.count)
    }

    @Test
    func the_project_insights_page_shows_only_where_it_can_run() {
        let pages = WhatsNewPage.pages(insightsSupported: false)
        #expect(pages.count == 5)
        #expect(!pages.contains { $0.clip == .projectInsights })
    }

    @Test
    func every_clip_of_the_bundle_has_a_page() {
        let clips = Set(WhatsNewPage.pages(insightsSupported: true).compactMap(\.clip))
        #expect(clips == Set(WhatsNewClip.allCases))
    }

    @Test
    func the_changes_go_on_a_last_page_that_has_no_clip() {
        #expect(WhatsNewPage.changes.count == 4)
        #expect(WhatsNewPage.pages(insightsSupported: true).last?.clip == nil)
        #expect(WhatsNewPage.pages(insightsSupported: false).last?.clip == nil)
    }
}
