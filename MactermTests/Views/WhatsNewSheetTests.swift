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

    /// Presses Return until it no longer presses Continue, as a user who
    /// holds or hits Return fast does.
    private static func pressReturnRepeatedly(_ flow: inout WhatsNewFlow, times: Int) -> [WhatsNewFlow.Step] {
        var steps: [WhatsNewFlow.Step] = []
        for _ in 0 ..< times where flow.returnContinues {
            steps.append(flow.advance())
        }
        return steps
    }

    @Test
    func a_run_of_return_presses_stops_on_the_last_page_when_it_has_the_host_box() {
        var flow = WhatsNewFlow(pageCount: 6, hasHostBox: true)
        let steps = Self.pressReturnRepeatedly(&flow, times: 50)

        #expect(steps == Array(repeating: .nextPage, count: 5))
        #expect(flow.isLastPage)
        #expect(!flow.returnContinues)
        // A click on Continue closes it.
        #expect(flow.advance() == .finish)
    }

    @Test
    func with_no_host_box_return_goes_through_every_page_and_closes_the_sheet() {
        var flow = WhatsNewFlow(pageCount: 5, hasHostBox: false)
        let steps = Self.pressReturnRepeatedly(&flow, times: 5)

        #expect(steps == Array(repeating: .nextPage, count: 4) + [.finish])
    }

    @Test
    func return_continues_on_every_page_before_the_last() {
        var flow = WhatsNewFlow(pageCount: 6, hasHostBox: true)
        for _ in 0 ..< 5 {
            #expect(flow.returnContinues)
            #expect(flow.advance() == .nextPage)
        }
        #expect(!flow.returnContinues)
    }
}
