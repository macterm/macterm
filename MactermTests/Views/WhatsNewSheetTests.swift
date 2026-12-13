import AppKit
@testable import Macterm
import SwiftUI
import Testing

@MainActor
struct WhatsNewSheetTests {
    @Test
    func each_feature_with_a_demo_has_one_page_in_order() {
        let pages = WhatsNewPage.pages(insightsSupported: true)
        #expect(pages.map(\.clip) == [.nestedProjects, .remoteHost, .projectInsights, .programStatus])
        #expect(Set(pages.map(\.text)).count == pages.count)
    }

    @Test
    func the_project_insights_page_shows_only_where_it_can_run() {
        let pages = WhatsNewPage.pages(insightsSupported: false)
        #expect(pages.map(\.clip) == [.nestedProjects, .remoteHost, .programStatus])
    }

    @Test
    func every_clip_of_the_bundle_has_a_page() {
        let clips = Set(WhatsNewPage.pages(insightsSupported: true).map(\.clip))
        #expect(clips == Set(WhatsNewClip.allCases))
    }

    @Test
    func there_are_four_changes() {
        #expect(WhatsNewPage.changes.count == 4)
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
        var flow = WhatsNewFlow(pageCount: 4, hasHostBox: true)
        let steps = Self.pressReturnRepeatedly(&flow, times: 50)

        #expect(steps == Array(repeating: .nextPage, count: 3))
        #expect(flow.isLastPage)
        #expect(!flow.returnContinues)
        // A click on Continue closes it.
        #expect(flow.advance() == .finish)
    }

    @Test
    func with_no_host_box_return_goes_through_every_page_and_closes_the_sheet() {
        var flow = WhatsNewFlow(pageCount: 3, hasHostBox: false)
        let steps = Self.pressReturnRepeatedly(&flow, times: 3)

        #expect(steps == Array(repeating: .nextPage, count: 2) + [.finish])
    }

    @Test
    func return_continues_on_every_page_before_the_last() {
        var flow = WhatsNewFlow(pageCount: 4, hasHostBox: true)
        for _ in 0 ..< 3 {
            #expect(flow.returnContinues)
            #expect(flow.advance() == .nextPage)
        }
        #expect(!flow.returnContinues)
    }

    /// The tallest sheet that fits above the Dock in a window that fills a
    /// 1440 × 900 screen (review 0976): the screen less the menu bar (24 pt),
    /// a Dock of the default size (about 75 pt), and the window's title bar
    /// and toolbar (52 pt), where the sheet starts.
    private static let tallestSheet: CGFloat = 900 - 24 - 75 - 52

    private static func sheetHeight(pageIndex: Int, hostBox: Bool) -> CGFloat {
        let hosts = hostBox ? [V1HostSessions.Host(destination: "dev@host", zmxPath: nil, names: ["macterm-1"])] : []
        let sheet = WhatsNewSheet(request: WhatsNewRequest(hostSessions: hosts), pageIndex: pageIndex) { _ in }
        return NSHostingView(rootView: sheet).fittingSize.height
    }

    @Test
    func every_page_fits_above_the_dock_at_1440_by_900() {
        let count = WhatsNewPage.pages().count
        for index in 0 ..< count {
            #expect(Self.sheetHeight(pageIndex: index, hostBox: true) <= Self.tallestSheet)
        }
    }

    @Test
    func the_pages_before_the_last_have_one_height_and_the_last_is_taller_by_its_changes() {
        let count = WhatsNewPage.pages().count
        let first = Self.sheetHeight(pageIndex: 0, hostBox: true)
        for index in 1 ..< count - 1 {
            #expect(Self.sheetHeight(pageIndex: index, hostBox: true) == first)
        }
        #expect(Self.sheetHeight(pageIndex: count - 1, hostBox: true) > first)
    }
}
