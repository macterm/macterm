import AppKit
import Foundation
@testable import Macterm
import Testing

@MainActor
struct TabCyclerTests {
    @Test
    func a_cycle_walks_its_order_and_finishes_on_the_pick() {
        let cycler = TabCycler()
        let ids = [UUID(), UUID(), UUID()]
        cycler.startIfNeeded(recency: ids, tabs: [], aspect: nil) { [] }
        #expect(cycler.isCycling)
        #expect(cycler.selectedTabID == ids[0])
        #expect(cycler.advance())
        #expect(cycler.selectedTabID == ids[1])
        // A second start while one is in flight keeps the cycle.
        cycler.startIfNeeded(recency: [UUID()], tabs: [], aspect: nil) { [] }
        #expect(cycler.order == ids)
        cycler.focus(at: 2)
        cycler.focus(at: 7)
        #expect(cycler.finish() == ids[2])
        #expect(!cycler.isCycling)
        #expect(cycler.finish() == nil)
    }

    /// A new list of videos on the same picture is a new preview: the card
    /// takes away a video that the pane no longer plays (issue 1309).
    @Test
    func a_new_list_of_videos_on_the_same_picture_is_stored() {
        let cycler = TabCycler()
        let pane = UUID()
        let image = NSImage(size: NSSize(width: 4, height: 4))
        let video = MarkdownVideoPlayer(
            url: URL(filePath: "/nonexistent/clip.mp4"), loops: false, autoplays: false, reduceMotion: false
        )
        var playing = PanePreview(image: image, background: .black, aspectRatio: 1)
        playing.videos = [PanePreviewVideo(
            video: video,
            frame: CGRect(x: 0, y: 0, width: 1, height: 1),
            clip: CGRect(x: 0, y: 0, width: 1, height: 1),
            cornerRadius: 0
        )]
        cycler.store(playing, for: pane)
        #expect(cycler.panePreviews[pane]?.videos.count == 1)
        cycler.store(PanePreview(image: image, background: .black, aspectRatio: 1), for: pane)
        #expect(cycler.panePreviews[pane]?.videos.isEmpty == true)
    }

    @Test
    func a_cycle_of_one_tab_does_not_advance() {
        let cycler = TabCycler()
        cycler.startIfNeeded(recency: [UUID()], tabs: [], aspect: nil) { [] }
        #expect(!cycler.advance())
        _ = cycler.finish()
    }
}
