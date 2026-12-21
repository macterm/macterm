import Foundation
@testable import Macterm
import Testing

/// The video rules of design 019 §5. The clips come from
/// `MarkdownMediaTests.makeClip`.
@MainActor
struct MarkdownVideoPlayerTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)

    @Test
    func a_video_with_autoplay_plays_muted_in_a_loop_only_while_it_is_on_screen() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let clip = try await MarkdownMediaTests.makeClip(at: folder.appending(path: "clip.mp4"), size: CGSize(width: 64, height: 40))

        let video = MarkdownVideoPlayer(url: clip, loops: true, autoplays: true, reduceMotion: false)
        #expect(video.player.isMuted)
        #expect(!video.showsControls)
        // The looper puts copies of the clip in the queue.
        #expect(try await MarkdownMediaTests.poll { !video.player.items().isEmpty })
        #expect(!video.isPlaying)
        video.setOnScreen(true)
        #expect(video.isPlaying)
        video.setOnScreen(false)
        #expect(!video.isPlaying)
        video.setOnScreen(true)
        #expect(video.isPlaying)

        // A click on a video with no controls stops it, also after it comes
        // back on screen, and a second click plays it.
        video.click()
        #expect(!video.isPlaying)
        video.setOnScreen(false)
        video.setOnScreen(true)
        #expect(!video.isPlaying)
        video.click()
        #expect(video.isPlaying)
    }

    @Test
    func a_video_without_autoplay_has_controls_and_waits() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let clip = try await MarkdownMediaTests.makeClip(at: folder.appending(path: "clip.mp4"), size: CGSize(width: 32, height: 32))

        for loops in [false, true] {
            let video = MarkdownVideoPlayer(url: clip, loops: loops, autoplays: false, reduceMotion: false)
            #expect(video.player.isMuted)
            #expect(video.showsControls)
            video.setOnScreen(true)
            #expect(!video.isPlaying)
            // A click goes to the controls, not to the player.
            video.click()
            #expect(!video.isPlaying)
            // The controls play it. Off screen it pauses, and it plays again
            // when it comes back.
            video.player.play()
            video.setOnScreen(false)
            #expect(!video.isPlaying)
            video.setOnScreen(true)
            #expect(video.isPlaying)
        }
        let once = MarkdownVideoPlayer(url: clip, loops: false, autoplays: true, reduceMotion: false)
        #expect(once.showsControls)
        once.setOnScreen(true)
        #expect(once.isPlaying)
    }

    @Test
    func with_reduce_motion_nothing_plays_by_itself() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let clip = try await MarkdownMediaTests.makeClip(at: folder.appending(path: "clip.mp4"), size: CGSize(width: 32, height: 32))

        let video = MarkdownVideoPlayer(url: clip, loops: true, autoplays: true, reduceMotion: true)
        video.setOnScreen(true)
        #expect(!video.isPlaying)
        // A click plays it, and a second click stops it.
        video.click()
        #expect(video.isPlaying)
        video.click()
        #expect(!video.isPlaying)

        // Reduce Motion turned off plays it; turned on stops it.
        video.setReduceMotion(false)
        #expect(video.isPlaying)
        video.setReduceMotion(true)
        #expect(!video.isPlaying)
        video.setOnScreen(false)
        video.setOnScreen(true)
        #expect(!video.isPlaying)
    }
}
