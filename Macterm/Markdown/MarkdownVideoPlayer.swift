import AVFoundation

/// The player of one video in a Markdown document (design 019 §5). It was the
/// clip player of the What's New sheet (PR 1102).
///
/// - It is muted at the start.
/// - A video with `loop` loops with no gap (`AVPlayerLooper`).
/// - With Reduce Motion on, nothing plays by itself. On is also a stop.
/// - A video that is off screen pauses, and plays again on screen if it
///   played when it went away.
/// - A video with `autoplay` and `loop` has no controls. A click plays or
///   stops it.
@MainActor
final class MarkdownVideoPlayer {
    let player = AVQueuePlayer()
    let showsControls: Bool

    private let autoplays: Bool
    private var looper: AVPlayerLooper?
    private var reduceMotion: Bool
    private var isOnScreen = false
    /// The video plays while it is on screen.
    private var playsOnScreen: Bool

    init(url: URL, loops: Bool, autoplays: Bool, reduceMotion: Bool) {
        let item = AVPlayerItem(asset: AVURLAsset(url: url))
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        if loops {
            looper = AVPlayerLooper(player: player, templateItem: item)
        } else {
            player.insert(item, after: nil)
            player.actionAtItemEnd = .pause
        }
        showsControls = !(loops && autoplays)
        self.autoplays = autoplays
        self.reduceMotion = reduceMotion
        playsOnScreen = autoplays && !reduceMotion
    }

    var isPlaying: Bool { player.rate != 0 }

    func setOnScreen(_ value: Bool) {
        guard value != isOnScreen else { return }
        isOnScreen = value
        if value {
            if playsOnScreen { player.play() }
        } else {
            // The controls can start and stop the video, so the player knows
            // best whether it plays.
            playsOnScreen = isPlaying
            player.pause()
        }
    }

    func setReduceMotion(_ value: Bool) {
        guard value != reduceMotion else { return }
        reduceMotion = value
        if value {
            playsOnScreen = false
            player.pause()
            if !showsControls { player.seek(to: .zero) }
        } else if autoplays {
            playsOnScreen = true
            if isOnScreen { player.play() }
        }
    }

    /// A click on a video with no controls.
    func click() {
        guard !showsControls else { return }
        if isPlaying { player.pause() } else { player.play() }
        playsOnScreen = isPlaying
    }

    func stop() {
        playsOnScreen = false
        player.pause()
    }
}
