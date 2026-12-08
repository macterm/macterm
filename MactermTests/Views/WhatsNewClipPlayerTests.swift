import AVFoundation
import CoreVideo
import Foundation
@testable import Macterm
import Testing

@MainActor
struct WhatsNewClipPlayerTests {
    @Test
    func a_clip_that_the_bundle_has_is_found_and_a_missing_clip_is_nil() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("05-program-status.mp4")
        try Data([0]).write(to: file)

        #expect(WhatsNewClip.programStatus.url(in: folder)?.lastPathComponent == file.lastPathComponent)
        #expect(WhatsNewClip.nestedProjects.url(in: folder) == nil)
        #expect(WhatsNewClip.programStatus.url(in: nil) == nil)
    }

    @Test
    func the_clip_plays_muted_and_in_a_loop() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let clip = try await Self.makeClip(in: folder, size: CGSize(width: 64, height: 40))

        let player = WhatsNewClipPlayer(url: clip, reduceMotion: false)
        #expect(player.player.isMuted)
        #expect(player.isPlaying)
        // The looper puts copies of the clip in the queue.
        #expect(try await Self.poll { !player.player.items().isEmpty })
        #expect(try await Self.poll { player.aspectRatio == 64.0 / 40.0 })

        // Without Reduce Motion a click does not stop the clip.
        player.click()
        #expect(player.isPlaying)
        player.stop()
        #expect(!player.isPlaying)
    }

    @Test
    func reduce_motion_shows_the_first_frame_and_a_click_plays() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let clip = try await Self.makeClip(in: folder, size: CGSize(width: 32, height: 32))

        let player = WhatsNewClipPlayer(url: clip, reduceMotion: true)
        #expect(!player.isPlaying)
        player.click()
        #expect(player.isPlaying)
        player.click()
        #expect(!player.isPlaying)

        // Reduce Motion turned off plays the clip; turned on stops it.
        player.setReduceMotion(false)
        #expect(player.isPlaying)
        player.setReduceMotion(true)
        #expect(!player.isPlaying)
    }

    private static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("WhatsNewClipPlayerTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Polls until `condition` holds, for at most 5 s. It sleeps between
    /// reads, so the player's loading can run.
    private static func poll(_ condition: () -> Bool) async throws -> Bool {
        for _ in 0 ..< 100 {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    /// A clip of 10 gray frames at 10 fps, H.264, with no audio track: the
    /// format of the bundled clips, at a small size.
    private static func makeClip(in folder: URL, size: CGSize) async throws -> URL {
        let url = folder.appendingPathComponent("clip.mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width),
            kCVPixelBufferHeightKey as String: Int(size.height),
        ])
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0 ..< 10 {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA, nil, &buffer)
            let pixels = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            if let base = CVPixelBufferGetBaseAddress(pixels) {
                memset(base, Int32(frame * 20), CVPixelBufferGetDataSize(pixels))
            }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
        return url
    }
}
