import AppKit
import AVFoundation
import AVKit

/// The place of an image or a video in the text (design 019 §1 and §5).
/// TextKit 1 asks the cell for its size, and the text view puts a real view
/// in that space (`MarkdownTextView.placeMedia`): `NSImageView`, which plays
/// a GIF, or `AVPlayerView`. Until the media is there, and in its place when
/// it cannot load, the cell draws its label: the alt text or the file name.
@MainActor
final class MarkdownMediaCell: NSTextAttachmentCell {
    let media: MarkdownMedia
    /// The scale of the text. The builder sets it, also on a cell that it
    /// takes from the text before (`MarkdownBuilder.reusing`).
    var scale: CGFloat
    var labelAttributes: [NSAttributedString.Key: Any]
    /// The builder sets it on a cell in a table.
    var isInTable = false
    /// The table around the cell, and its `widths` at the last measure of the
    /// table (`MarkdownTable.measure`).
    weak var table: MarkdownTable?
    var measuredWidths: [CGFloat] = []
    /// The size changed: the text needs a new layout around the cell.
    var onSize: () -> Void = {}
    var loader = MarkdownMediaLoader.shared
    /// Reads the files of the document's host.
    var files: RemoteFileReader?

    /// The size of the image or the video, once it is there.
    private(set) var natural: CGSize?
    private(set) var view: NSView?
    private(set) var player: MarkdownVideoPlayer?
    private var isLoaded = false
    private var hasFailed = false
    /// The load of a file on a host. It ends with the cell, so an old text
    /// holds back no read of the next one.
    private var hostLoad: Task<Void, Never>?

    init(_ media: MarkdownMedia, scale: CGFloat, labelAttributes: [NSAttributedString.Key: Any]) {
        self.media = media
        self.scale = scale
        self.labelAttributes = labelAttributes
        super.init(textCell: "")
        // A local image has its size before the first draw, so the text does
        // not move.
        if media.kind == .image, case let .file(url) = media.source {
            isLoaded = true
            if let image = NSImage(contentsOf: url) { show(image) } else { hasFailed = true }
        }
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    // MARK: Size

    private var label: NSAttributedString {
        NSAttributedString(string: media.label, attributes: labelAttributes)
    }

    /// The video is a box, or becomes one when it loads. In a table, the box
    /// has its space from the start.
    private var isBox: Bool {
        view is MarkdownVideoBox || (isInTable && media.kind != .image && !media.playsInText)
    }

    /// An image or a video in a table shows at its own size, but the column
    /// gives a larger one only this width for sure. A table that then does not
    /// fit scrolls. Columns with more room show it larger (`MarkdownTable.mediaLimit`).
    static let tableWidth: CGFloat = 240

    /// The smallest width of the column of this cell.
    var columnWidth: CGFloat { width(room: Self.tableWidth * scale) }

    /// The width in a column with room for all of it. A box is no picture, so
    /// it does not make the pictures beside it smaller.
    var fullWidth: CGFloat { isBox ? 0 : width(room: .greatestFiniteMagnitude) }

    var widths: [CGFloat] { [columnWidth, fullWidth] }

    /// The width of the media, or 0 while only its label shows.
    private func width(room: CGFloat) -> CGFloat {
        isBox || natural != nil || expected != nil ? size(room: room).width : 0
    }

    /// The size of an image or a video in a table before it is there, so that
    /// the rows do not move when it arrives: the size that the file gives, or
    /// the usual size of a video, which fills its column. An image with no size
    /// in the file has none.
    private var expected: CGSize? {
        guard isInTable, natural == nil, !hasFailed else { return nil }
        if let width = media.width, let height = media.height { return CGSize(width: width, height: height) }
        return media.kind == .image ? nil : CGSize(width: 1280, height: 720)
    }

    /// The size in the text. With no media yet, it is the size of the label.
    private func size(room: CGFloat) -> CGSize {
        if isBox {
            let width = min(room, 360 * scale)
            return CGSize(width: width, height: MarkdownVideoBox.height(width: width))
        }
        guard let natural = natural ?? expected else {
            let size = label.size()
            return CGSize(width: min(ceil(size.width), room), height: ceil(size.height))
        }
        return media.size(natural: natural, scale: scale, room: room)
    }

    private func baseline(for size: CGSize) -> CGFloat {
        guard natural != nil || expected != nil || isBox else { return (labelAttributes[.font] as? NSFont)?.descender ?? 0 }
        if media.kind != .image || size.height > 40 * scale { return 0 }
        // A small image, as a badge, sits in the line as a letter does.
        return -3 * scale
    }

    // TextKit 1 calls these on the main thread.

    override nonisolated func cellSize() -> NSSize {
        MainActor.assumeIsolated { size(room: .greatestFiniteMagnitude) }
    }

    override nonisolated func cellFrame(
        for container: NSTextContainer,
        proposedLineFragment fragment: NSRect,
        glyphPosition _: NSPoint,
        characterIndex _: Int
    ) -> NSRect {
        let room = max(min(fragment.width, container.size.width) - 2 * container.lineFragmentPadding, 20)
        return MainActor.assumeIsolated {
            let size = size(room: min(room, table?.mediaLimit ?? room))
            return NSRect(origin: NSPoint(x: 0, y: baseline(for: size)), size: size)
        }
    }

    /// The offset of the top of the cell's view from the baseline.
    func top(height: CGFloat) -> CGFloat {
        -height - baseline(for: CGSize(width: 0, height: height))
    }

    // MARK: Draw

    override nonisolated func draw(withFrame frame: NSRect, in _: NSView?) {
        MainActor.assumeIsolated {
            guard view == nil else { return }
            label.draw(with: frame, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    override nonisolated func draw(withFrame frame: NSRect, in view: NSView?, characterIndex _: Int, layoutManager _: NSLayoutManager) {
        draw(withFrame: frame, in: view)
    }

    override nonisolated func wantsToTrackMouse() -> Bool {
        false
    }

    // MARK: The view

    /// Puts the view in `host` at `frame`. The first call starts the load.
    func place(_ frame: NSRect, in host: NSView, isOnScreen: Bool, reduceMotion: Bool) {
        load(reduceMotion: reduceMotion)
        // A GIF moves only on screen, and not with Reduce Motion.
        (view as? MarkdownImageView)?.animates = isOnScreen && !reduceMotion
        player?.setReduceMotion(reduceMotion)
        player?.setOnScreen(isOnScreen)
        guard let view else { return }
        if view.superview !== host { host.addSubview(view) }
        if view.frame != frame { view.frame = frame }
    }

    /// The cell left the screen, or the text.
    func remove() {
        player?.setOnScreen(false)
        view?.removeFromSuperview()
    }

    deinit {
        hostLoad?.cancel()
    }

    private func load(reduceMotion: Bool) {
        guard !isLoaded else { return }
        isLoaded = true
        switch media.kind {
        case .image:
            let task = Task { [weak self, loader, files, media] in
                let image: NSImage?
                switch media.source {
                case .file: return
                case let .web(url): image = await loader.image(url)
                case let .host(file):
                    do {
                        image = try await files?.data(file.path, limit: MarkdownMediaLoader.imageLimit).asImage
                    } catch RemoteFileReader.Failure.notConnected {
                        // The next draw tries again. The view draws when
                        // the host connects.
                        self?.isLoaded = false
                        return
                    } catch {
                        image = nil
                    }
                }
                if let image { self?.show(image) } else { self?.hasFailed = true }
                self?.onSize()
            }
            if case .host = media.source { hostLoad = task }
        case let .video(loops, autoplays):
            if !media.playsInText { return showBox() }
            let task = Task { [weak self, loader, files, media] in
                var remote: MarkdownRemoteVideo?
                let asset: AVURLAsset?
                switch media.source {
                case let .file(url): asset = AVURLAsset(url: url)
                case let .web(url): asset = await loader.video(url).map { AVURLAsset(url: $0) }
                case let .host(file):
                    if let files { remote = await MarkdownRemoteVideo.open(file, files: files) }
                    asset = remote?.asset
                }
                guard let asset, let size = await Self.videoSize(asset) else {
                    self?.showBox()
                    return
                }
                guard let self else { return }
                let player = MarkdownVideoPlayer(
                    asset: asset,
                    remote: remote,
                    loops: loops,
                    autoplays: autoplays,
                    reduceMotion: reduceMotion
                )
                self.player = player
                natural = size
                view = MarkdownPlayerView(player)
                onSize()
            }
            if case .host = media.source { hostLoad = task }
        }
    }

    private func show(_ image: NSImage) {
        let view = MarkdownImageView(image: image)
        view.toolTip = media.label.isEmpty ? nil : media.label
        // VoiceOver reads the label in the text (`markdownMediaLabel`), not
        // a second time on the view.
        view.setAccessibilityElement(false)
        natural = image.size
        self.view = view
    }

    private func showBox() {
        view = MarkdownVideoBox(media)
        onSize()
    }

    /// The size of a video that AVFoundation can play, or nil.
    nonisolated private static func videoSize(_ asset: AVURLAsset) async -> CGSize? {
        guard await (try? asset.load(.isPlayable)) == true,
              let track = try? await asset.loadTracks(withMediaType: .video).first,
              let (size, transform) = try? await track.load(.naturalSize, .preferredTransform)
        else { return nil }
        let turned = size.applying(transform)
        let result = CGSize(width: abs(turned.width), height: abs(turned.height))
        return result.width > 0 && result.height > 0 ? result : nil
    }
}

private extension Data {
    var asImage: NSImage? { NSImage(data: self) }
}

/// A click on an image belongs to the text: a link, or a selection.
final class MarkdownImageView: NSImageView {
    convenience init(image: NSImage) {
        self.init(frame: .zero)
        self.image = image
        imageScaling = .scaleProportionallyUpOrDown
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }
}

private extension NSView {
    /// The nearest view of this type around the view.
    func superview<V: NSView>(of _: V.Type) -> V? {
        sequence(first: self) { $0.superview }.lazy.compactMap { $0 as? V }.first
    }

    /// Gives the keys to the text around the view, as a press on the text.
    func giveKeysToText() {
        guard let text = superview(of: MarkdownTextView.self) else { return }
        window?.makeFirstResponder(text)
    }
}

/// Gives the keys to the text at each press on a video or on its controls, so
/// that the pane gets the focus (issue 1494). It is a recognizer because the
/// views of AVPlayerView keep a click on the picture, and no `mouseDown` comes.
/// It fails at once, so AVPlayerView gets each press as before.
private final class MarkdownVideoPress: NSGestureRecognizer {
    override func mouseDown(with _: NSEvent) {
        view?.giveKeysToText()
        state = .failed
    }
}

/// The view of a video, with round corners.
final class MarkdownPlayerView: AVPlayerView {
    let video: MarkdownVideoPlayer

    init(_ video: MarkdownVideoPlayer) {
        self.video = video
        super.init(frame: .zero)
        player = video.player
        controlsStyle = video.showsControls ? .inline : .none
        videoGravity = .resizeAspect
        allowsPictureInPicturePlayback = false
        // No Live Text or Visual Look Up on a paused frame (issue 1588). The
        // hang at the close of a video was a deadlock of two threads of
        // MediaToolbox (issue 1590): AVKit's analysis of the frame held the
        // lock of the video layer and waited for the lock of its receiver,
        // and the player's queue held the receiver and waited for the layer.
        // The main thread waited for the queue of the captions, which waited
        // for the player's queue.
        allowsVideoFrameAnalysis = false
        wantsLayer = true
        layer?.cornerRadius = Self.cornerRadius
        layer?.masksToBounds = true
        addGestureRecognizer(MarkdownVideoPress())
        // A new still is a new picture of the document (`MarkdownView.picture`).
        video.onStill = { [weak self] in
            guard let self, let textView else { return }
            textView.setNeedsDisplay(textView.convert(bounds, from: self))
        }
    }

    /// The text around the video. In a wide table, the scroller of the table is
    /// between them.
    private var textView: MarkdownTextView? { superview(of: MarkdownTextView.self) }

    static let cornerRadius: CGFloat = 8

    /// The still of the video, in the place where the view draws the video
    /// (`resizeAspect`), for a bitmap of the document (issue 1273). The
    /// still goes on a black box in the round corners of the view, as the
    /// player draws it in the pane: AVPlayerView has no public setting for a
    /// clear background, so a video with an alpha channel and the bars of a
    /// video of another shape are black there (UI review of PR 1291).
    func drawStill(in context: CGContext, at rect: CGRect) {
        guard let still = video.still, rect.width > 0, rect.height > 0 else { return }
        let size = CGSize(width: still.width, height: still.height)
        let scale = min(rect.width / size.width, rect.height / size.height)
        let shown = CGRect(
            x: rect.midX - size.width * scale / 2,
            y: rect.midY - size.height * scale / 2,
            width: size.width * scale,
            height: size.height * scale
        )
        context.saveGState()
        context.addPath(CGPath(roundedRect: rect, cornerWidth: Self.cornerRadius, cornerHeight: Self.cornerRadius, transform: nil))
        context.clip()
        context.setFillColor(NSColor.black.cgColor)
        context.fill(rect)
        context.interpolationQuality = .high
        context.draw(still, in: shown)
        context.restoreGState()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// A video with no controls takes each click itself. The views of
    /// AVPlayerView inside it take a click after the first one, and the
    /// click then does nothing (UI review 1054).
    ///
    /// Each video takes the wheel itself, because the views of the controls
    /// keep a wheel event and the document then does not scroll (issue 1292).
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !video.showsControls || NSApp.currentEvent?.type == .scrollWheel else { return super.hitTest(point) }
        return !isHiddenOrHasHiddenAncestor && frame.contains(point) ? self : nil
    }

    /// A drag on the picture of a video with controls comes here after the
    /// controls had it. It must end here: AVPlayerView gives it to the text
    /// view, and a drag then selects the video and the text (issue 1288).
    override func mouseDown(with _: NSEvent) {
        if !video.showsControls { video.click() }
    }

    /// The document scrolls, also over a video.
    override func scrollWheel(with event: NSEvent) {
        textView?.scrollWheel(with: event)
    }
}

/// A video that does not play in the text, such as WebM: its label and
/// Open in Browser. A video on a host has only its label, because no browser
/// can read it. A narrow box puts the button under the name, so the name
/// always shows (UI review 1054).
final class MarkdownVideoBox: NSBox {
    /// Under this width, the button goes under the name.
    static let rowWidth: CGFloat = 300

    /// The height of a box of `width`: one line, or the name and the button.
    static func height(width: CGFloat) -> CGFloat {
        width < rowWidth ? 68 : 44
    }

    private let url: URL
    private let row: NSStackView

    init(_ media: MarkdownMedia) {
        url = media.source.url
        let icon = NSImageView(image: NSImage(systemSymbolName: "film", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        let name = NSTextField(labelWithString: media.label)
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentHuggingPriority(.defaultLow, for: .horizontal)
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let button = NSButton(
            title: String(localized: "Open in Browser", comment: "Button beside a video in a Markdown document that Macterm cannot play"),
            target: nil,
            action: nil
        )
        let title = NSStackView(views: [icon, name])
        if case .host = media.source { button.isHidden = true }
        row = NSStackView(views: [title, button])
        super.init(frame: .zero)
        button.target = self
        button.action = #selector(openInBrowser)
        boxType = .custom
        cornerRadius = 8
        borderWidth = 0
        fillColor = .quaternarySystemFill
        titlePosition = .noTitle
        row.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 8)
        row.translatesAutoresizingMaskIntoConstraints = false
        contentViewMargins = .zero
        // The row has the width of the box, so a long name is cut in the box.
        // As the content view itself, the row takes the width of its text.
        let content = NSView()
        content.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            row.topAnchor.constraint(equalTo: content.topAnchor),
            row.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            // Two lines: the name line is never wider than the box.
            title.widthAnchor.constraint(lessThanOrEqualTo: row.widthAnchor, constant: -(row.edgeInsets.left + row.edgeInsets.right)),
        ])
        contentView = content
        arrange(width: 0)
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        arrange(width: size.width)
    }

    private func arrange(width: CGFloat) {
        let stacked = width < Self.rowWidth
        row.orientation = stacked ? .vertical : .horizontal
        row.alignment = stacked ? .leading : .centerY
        row.spacing = stacked ? 6 : 8
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// A press on the box ends here. The text view would start a selection at
    /// it (issue 1292). It gives the keys to the text, as a press on the text.
    override func mouseDown(with _: NSEvent) {
        giveKeysToText()
    }

    @objc
    private func openInBrowser() {
        guard url.isFileURL else {
            NSWorkspace.shared.open(url)
            return
        }
        // A local file opens in the app that opens web pages, not in the app
        // of its type.
        guard let browser = NSWorkspace.shared.urlForApplication(toOpen: .html) else {
            return NSSound.beep()
        }
        NSWorkspace.shared.open([url], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration())
    }
}
