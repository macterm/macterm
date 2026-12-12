import AppKit
import AVFoundation
import AVKit
import os
import SwiftUI

private let logger = Logger(subsystem: appBundleID, category: "WhatsNewClipPlayer")

/// The recording of one line of the What's New sheet (design/012 section 4).
/// A clip is `Macterm/Resources/whatsnew/<id>.mp4` in the source tree and
/// `<id>.mp4` in the app's Resources. A line whose clip is not in the bundle
/// shows its text only, so the sheet takes each clip when its recording
/// issue lands. `scripts/check-whatsnew-clips.py` keeps the clips in the
/// budget: 400 KB for one clip, 5 MB for all.
enum WhatsNewClip: String, CaseIterable {
    case nestedProjects = "01-nested-projects"
    case remoteHost = "02-remote-host"
    case projectInsights = "04-project-insights"
    case programStatus = "05-program-status"

    /// The clip's file in `directory` (the app's Resources by default), or
    /// nil when the bundle does not have it.
    func url(in directory: URL? = Bundle.main.resourceURL) -> URL? {
        guard let directory else { return nil }
        let url = directory.appendingPathComponent("\(rawValue).mp4")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

/// The player of one clip: muted, looped with no gap (`AVPlayerLooper` over an
/// `AVQueuePlayer`), and with no controls. With Reduce Motion on it shows the
/// first frame and plays only after a click (TASTE.md: motion respects Reduce
/// Motion); a second click stops it again.
@MainActor @Observable
final class WhatsNewClipPlayer {
    let player: AVQueuePlayer
    /// Width over height of the clip, once the clip's track has loaded.
    private(set) var aspectRatio: CGFloat?

    @ObservationIgnored private let looper: AVPlayerLooper
    @ObservationIgnored private var reduceMotion: Bool

    init(url: URL, reduceMotion: Bool) {
        let item = AVPlayerItem(asset: AVURLAsset(url: url))
        player = AVQueuePlayer()
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        looper = AVPlayerLooper(player: player, templateItem: item)
        self.reduceMotion = reduceMotion
        if !reduceMotion { player.play() }
        Task { await loadAspectRatio(of: item.asset, url: url) }
    }

    var isPlaying: Bool { player.rate != 0 }

    /// A change of Reduce Motion while the sheet shows: on stops the clip at
    /// its first frame, off plays it.
    func setReduceMotion(_ value: Bool) {
        guard value != reduceMotion else { return }
        reduceMotion = value
        if value {
            player.pause()
            player.seek(to: .zero)
        } else {
            player.play()
        }
    }

    /// A click on the clip. It plays or stops the clip only under Reduce
    /// Motion; otherwise the clip always plays.
    func click() {
        guard reduceMotion else { return }
        if isPlaying { player.pause() } else { player.play() }
    }

    func stop() {
        player.pause()
    }

    private func loadAspectRatio(of asset: AVAsset, url: URL) async {
        do {
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { return }
            let size = try await track.load(.naturalSize)
            if size.width > 0, size.height > 0 { aspectRatio = size.width / size.height }
        } catch {
            logger
                .error(
                    "clip \(url.lastPathComponent, privacy: .public) did not load: \(EnglishErrorText.describe(error), privacy: .public)"
                )
        }
    }
}

/// One clip on the sheet: a native `AVPlayerView` with no controls (SwiftUI's
/// `VideoPlayer` cannot loop).
struct WhatsNewClipView: View {
    let url: URL

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var clip: WhatsNewClipPlayer?

    /// The clip's width before its track loads (16:10, the VM's screen).
    private static let defaultAspectRatio: CGFloat = 16.0 / 10.0

    var body: some View {
        Group {
            if let clip {
                ClipPlayerView(player: clip.player) { clip.click() }
                    .aspectRatio(clip.aspectRatio ?? Self.defaultAspectRatio, contentMode: .fit)
            } else {
                Color.clear.aspectRatio(Self.defaultAspectRatio, contentMode: .fit)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityHidden(true)
        .onAppear {
            if clip == nil { clip = WhatsNewClipPlayer(url: url, reduceMotion: reduceMotion) }
        }
        .onDisappear { clip?.stop() }
        .onChange(of: reduceMotion) { _, value in clip?.setReduceMotion(value) }
    }
}

private struct ClipPlayerView: NSViewRepresentable {
    let player: AVPlayer
    let onClick: () -> Void

    func makeNSView(context _: Context) -> ClickablePlayerView {
        let view = ClickablePlayerView()
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.allowsPictureInPicturePlayback = false
        view.player = player
        view.onClick = onClick
        return view
    }

    func updateNSView(_ view: ClickablePlayerView, context _: Context) {
        if view.player !== player { view.player = player }
        view.onClick = onClick
    }
}

/// `AVPlayerView` with no controls, which gives a click to the clip.
private final class ClickablePlayerView: AVPlayerView {
    var onClick: (() -> Void)?

    override func mouseDown(with _: NSEvent) {
        onClick?()
    }
}
