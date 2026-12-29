import AVFoundation
import SwiftUI

/// A video of a document that a window shows, on the picture of its pane
/// (issue 1309). The picture has the still of the video
/// (`MarkdownVideoPlayer.still`), and a new picture for each frame would draw
/// the whole document again. So a card puts a second layer of the pane's own
/// player over the still (`PanePreviewVideoView`), and the card plays what
/// the pane plays: one player, no second load, no sound.
///
/// Only a video on the screen of a shown pane has one, and a video that the
/// pane paused until its still has the paused frame
/// (`MarkdownVideoPlayer.playsInCard`, `MarkdownView.previewVideos`). A
/// paused player shows the frame where it stopped, the same frame as the
/// pane, so a pause, an end and Reduce Motion need nothing here. A card
/// asks again when it draws, because it can show a stored picture of a tab
/// that a window stopped showing.
struct PanePreviewVideo: Identifiable {
    let id: ObjectIdentifier
    weak var video: MarkdownVideoPlayer?
    /// The box of the player, as parts of the picture's width and height,
    /// from its top-left corner.
    let frame: CGRect
    /// The part of the picture where the text shows (the find bar covers its
    /// top), in the same parts. The box is cut to it, as in the picture.
    let clip: CGRect
    /// The radius of the box's corners, as a part of the picture's width.
    let cornerRadius: CGFloat

    init(video: MarkdownVideoPlayer, frame: CGRect, clip: CGRect, cornerRadius: CGFloat) {
        id = ObjectIdentifier(video)
        self.video = video
        self.frame = frame
        self.clip = clip
        self.cornerRadius = cornerRadius
    }

    /// `rect`, in parts of the picture, in a picture placed at `placed`.
    static func place(_ rect: CGRect, in placed: CGRect) -> CGRect {
        CGRect(
            x: placed.minX + rect.minX * placed.width,
            y: placed.minY + rect.minY * placed.height,
            width: rect.width * placed.width,
            height: rect.height * placed.height
        )
    }
}

/// The video of a `PanePreviewVideo` in a card, at its place on a picture
/// placed at `placed`.
struct PanePreviewVideoLayer: View {
    let video: PanePreviewVideo
    let placed: CGRect

    var body: some View {
        if let player = video.video, player.playsInCard {
            let clip = PanePreviewVideo.place(video.clip, in: placed)
            let box = PanePreviewVideo.place(video.frame, in: placed)
            PanePreviewVideoView(player: player.player, cornerRadius: video.cornerRadius * placed.width)
                .frame(width: box.width, height: box.height)
                .offset(x: box.minX - clip.minX, y: box.minY - clip.minY)
                .frame(width: clip.width, height: clip.height, alignment: .topLeading)
                .clipped()
                .offset(x: clip.minX, y: clip.minY)
        }
    }
}

/// A second `AVPlayerLayer` of the pane's player. It lives while the card
/// shows. Until the layer has a frame it is clear, so the still under it
/// shows and no black box comes first. Then it draws the player's black
/// box, as the pane does.
struct PanePreviewVideoView: NSViewRepresentable {
    let player: AVPlayer
    let cornerRadius: CGFloat

    func makeNSView(context _: Context) -> LayerView {
        LayerView(player: player)
    }

    func updateNSView(_ view: LayerView, context _: Context) {
        view.show(player, cornerRadius: cornerRadius)
    }

    static func dismantleNSView(_ view: LayerView, coordinator _: ()) {
        view.playerLayer.player = nil
    }

    final class LayerView: NSView {
        let playerLayer = AVPlayerLayer()
        private var ready: NSKeyValueObservation?

        init(player: AVPlayer) {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.masksToBounds = true
            playerLayer.videoGravity = .resizeAspect
            layer?.addSublayer(playerLayer)
            ready = playerLayer.observe(\.isReadyForDisplay, options: [.initial]) { [weak self] layer, _ in
                let isReady = layer.isReadyForDisplay
                Task { @MainActor in self?.showsBox(isReady) }
            }
            show(player, cornerRadius: 0)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) is not used")
        }

        private func showsBox(_ value: Bool) {
            layer?.backgroundColor = value ? NSColor.black.cgColor : nil
        }

        func show(_ player: AVPlayer, cornerRadius: CGFloat) {
            if playerLayer.player !== player { playerLayer.player = player }
            layer?.cornerRadius = cornerRadius
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }

        override func hitTest(_: NSPoint) -> NSView? {
            nil
        }
    }
}
