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
    /// The bytes of a video on a host. The asset does not keep it.
    private let remote: MarkdownRemoteVideo?
    private var reduceMotion: Bool
    /// The pane shows the video. Only such a video plays.
    private(set) var isOnScreen = false
    /// The video plays while it is on screen.
    private var playsOnScreen: Bool

    /// The frame where the video is, for the previews (issue 1273). The
    /// frames of an `AVPlayerView` are not in a bitmap of the view
    /// (`cacheDisplay`), so `MarkdownView.picture` draws this image in the
    /// place of the video. It is the first frame until the video stops at
    /// another time. A video that plays keeps the still of its last stop, so
    /// it never makes a new picture of the document for each frame.
    private(set) var still: CGImage?
    /// After each new `still`.
    var onStill: () -> Void = {}
    private let stills: AVAssetImageGenerator
    private var stillTime: CMTime?
    private var pendingTime: CMTime?
    private var pauses: NSKeyValueObservation?
    /// Removed in `deinit`: a block observer stays until it is removed.
    nonisolated(unsafe) private var jumps: NSObjectProtocol?
    /// Only the still of the last request counts.
    private var stillRequest = 0

    convenience init(url: URL, loops: Bool, autoplays: Bool, reduceMotion: Bool) {
        self.init(asset: AVURLAsset(url: url), loops: loops, autoplays: autoplays, reduceMotion: reduceMotion)
    }

    init(asset: AVURLAsset, remote: MarkdownRemoteVideo? = nil, loops: Bool, autoplays: Bool, reduceMotion: Bool) {
        self.remote = remote
        let item = AVPlayerItem(asset: asset)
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
        stills = AVAssetImageGenerator(asset: asset)
        stills.appliesPreferredTrackTransform = true
        stills.requestedTimeToleranceBefore = .zero
        stills.requestedTimeToleranceAfter = .zero
        stills.maximumSize = Self.stillSize
        // A stop, and a jump of a video that does not play (the controls'
        // scrubber), are a new frame where the video is.
        pauses = player.observe(\.timeControlStatus) { [weak self] player, _ in
            guard player.timeControlStatus == .paused else { return }
            Task { @MainActor in self?.makeStill() }
        }
        jumps = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.timeJumpedNotification, object: nil, queue: .main
        ) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated {
                guard let self, item != nil, item === self.player.currentItem, !self.isPlaying else { return }
                self.makeStill()
            }
        }
        makeStill()
    }

    /// The largest still. A card is at most a few hundred points wide.
    static let stillSize = CGSize(width: 1280, height: 1280)

    /// Makes the still of the frame where the video is, if it has none of
    /// that time. The generator reads the asset off the main thread: a video
    /// of a host gets its bytes through its own queue. A read that failed
    /// (a lost host) is tried again at the next call.
    func makeStill() {
        let current = player.currentTime()
        let time = current.isValid ? current : .zero
        if let pendingTime {
            if CMTimeCompare(pendingTime, time) == 0 { return }
        } else if let stillTime, CMTimeCompare(stillTime, time) == 0 {
            return
        }
        pendingTime = time
        stillRequest += 1
        let request = stillRequest
        stills.cancelAllCGImageGeneration()
        stills.generateCGImageAsynchronously(for: time) { [weak self] image, _, _ in
            Task { @MainActor in self?.stillDidCome(image, at: time, request: request) }
        }
    }

    deinit {
        if let jumps { NotificationCenter.default.removeObserver(jumps) }
    }

    private func stillDidCome(_ image: CGImage?, at time: CMTime, request: Int) {
        // A request that a later one replaced.
        guard request == stillRequest else { return }
        pendingTime = nil
        guard let image else { return }
        still = image
        stillTime = time
        onStill()
    }

    var isPlaying: Bool { player.rate != 0 }

    /// A card plays the video over its still (issue 1309): while the pane
    /// shows it, and after a pause until the still has the frame where the
    /// video stopped. A paused player shows that frame, so the card does not
    /// go back to an older still while the new one is made.
    var playsInCard: Bool {
        isOnScreen || (still != nil && !isPlaying && !stillIsCurrent)
    }

    /// The still is of the frame where the video is.
    private var stillIsCurrent: Bool {
        guard pendingTime == nil, let stillTime else { return false }
        let current = player.currentTime()
        return CMTimeCompare(stillTime, current.isValid ? current : .zero) == 0
    }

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
}
