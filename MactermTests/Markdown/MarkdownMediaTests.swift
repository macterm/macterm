import AppKit
import AVFoundation
import AVKit
import CoreVideo
@testable import Macterm
import Testing

@MainActor
struct MarkdownMediaTests {
    private let document = URL(filePath: "/tmp/docs/README.md")
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)

    private func source(_ src: String) -> MarkdownMedia.Source? {
        MarkdownMedia.Source(src, from: document)
    }

    private func cells(_ markdown: String, document: URL? = nil) -> [MarkdownMediaCell] {
        let text = MarkdownBuilder(outline: MarkdownOutline(MarkdownParser.parse(markdown)), document: document ?? self.document).build()
        var cells: [MarkdownMediaCell] = []
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if let cell = (value as? NSTextAttachment)?.attachmentCell as? MarkdownMediaCell { cells.append(cell) }
        }
        return cells
    }

    // MARK: Sources

    @Test
    func files_and_https_load_and_nothing_else_does() throws {
        #expect(source("cat.png") == .file(URL(filePath: "/tmp/docs/cat.png")))
        #expect(source("img/cat%20one.png?raw=true") == .file(URL(filePath: "/tmp/docs/img/cat one.png")))
        #expect(source("../cat.png") == .file(URL(filePath: "/tmp/cat.png")))
        #expect(source("/var/cat.png") == .file(URL(filePath: "/var/cat.png")))
        #expect(source("file:///var/cat.png") == .file(URL(filePath: "/var/cat.png")))
        #expect(try source("https://example.com/cat.png") == .web(#require(URL(string: "https://example.com/cat.png"))))
        #expect(try source("//example.com/cat.png") == .web(#require(URL(string: "https://example.com/cat.png"))))
        #expect(source("HTTPS://example.com/cat.png") != nil)

        #expect(source("http://example.com/cat.png") == nil)
        #expect(source("file://server/cat.png") == nil)
        #expect(source("data:image/png;base64,AAAA") == nil)
        #expect(source("javascript:alert(1)") == nil)
        #expect(source("ftp://example.com/cat.png") == nil)
        #expect(source("#top") == nil)
        #expect(source("") == nil)
    }

    @Test
    func only_the_addresses_of_github_attachments_are_github_videos() throws {
        let videos = [
            "https://github.com/user-attachments/assets/0d6a1a35-6c4b-4d5f-9d3a-1f0f6b2c3d4e",
            "https://github.com/macterm/macterm/assets/12345/0d6a1a35-6c4b-4d5f-9d3a-1f0f6b2c3d4e",
            "https://user-images.githubusercontent.com/12345/clip.mp4",
        ]
        let others = [
            "http://github.com/user-attachments/assets/0d6a1a35",
            "https://github.com/macterm/macterm",
            "https://github.com/macterm/macterm/blob/main/README.md",
            "https://github.com/user-attachments/files/123/report.pdf",
            "https://user-images.githubusercontent.com/12345/picture.png",
            "https://example.com/user-attachments/assets/0d6a1a35",
        ]
        for video in videos {
            #expect(try MarkdownMedia.isGitHubVideo(#require(URL(string: video))), "\(video)")
        }
        for other in others {
            #expect(try !MarkdownMedia.isGitHubVideo(#require(URL(string: other))), "\(other)")
        }
    }

    // MARK: Sizes

    @Test
    func the_size_follows_the_file_and_never_goes_wider_than_the_text() {
        func size(_ width: CGFloat?, _ height: CGFloat?, scale: CGFloat = 1, room: CGFloat = 1000) -> CGSize {
            MarkdownMedia(kind: .image, source: .file(document), label: "", width: width, height: height)
                .size(natural: CGSize(width: 200, height: 100), scale: scale, room: room)
        }
        #expect(size(nil, nil) == CGSize(width: 200, height: 100))
        #expect(size(100, nil) == CGSize(width: 100, height: 50))
        #expect(size(nil, 20) == CGSize(width: 40, height: 20))
        #expect(size(100, 20) == CGSize(width: 100, height: 20))
        #expect(size(nil, nil, scale: 2) == CGSize(width: 400, height: 200))
        #expect(size(nil, nil, room: 50) == CGSize(width: 50, height: 25))
        #expect(size(800, nil, scale: 2, room: 600) == CGSize(width: 600, height: 300))

        #expect(MarkdownMedia.number("120") == 120)
        #expect(MarkdownMedia.number(" 120px ") == 120)
        #expect(MarkdownMedia.number("50%") == nil)
        #expect(MarkdownMedia.number("0") == nil)
        #expect(MarkdownMedia.number(nil) == nil)
    }

    // MARK: The text

    @Test
    func an_image_is_a_cell_and_an_image_that_does_not_load_is_its_alt_text() throws {
        let image = cells("![A cat](cat.png)")
        #expect(image.map(\.media) == [MarkdownMedia(
            kind: .image, source: .file(URL(filePath: "/tmp/docs/cat.png")), label: "A cat", width: nil, height: nil
        )])
        #expect(try cells("<img src=\"https://example.com/a.svg\" width=\"80\" alt=\"Badge\">").map(\.media) == [MarkdownMedia(
            kind: .image, source: .web(#require(URL(string: "https://example.com/a.svg"))), label: "Badge", width: 80, height: nil
        )])
        #expect(cells("![A cat](http://example.com/cat.png)").isEmpty)
        // A copy has the alt text in the place of the image.
        let text = MarkdownBuilder(
            outline: MarkdownOutline(MarkdownParser.parse("a ![A cat](http://x/cat.png) b ![A dog](dog.png)")),
            document: document
        ).build()
        #expect(MarkdownTextView.plainText(of: text).trimmingCharacters(in: .newlines) == "a A cat b A dog")
    }

    @Test
    func a_video_keeps_its_attributes_and_prefers_a_source_that_plays() {
        let video = cells("<video src=\"media/clip.mp4\" autoplay loop muted width=\"320\"></video>")
        #expect(video.map(\.media) == [MarkdownMedia(
            kind: .video(loops: true, autoplays: true),
            source: .file(URL(filePath: "/tmp/docs/media/clip.mp4")),
            label: "clip.mp4",
            width: 320,
            height: nil
        )])
        let sources = cells("<video controls><source src=\"a.webm\"><source src=\"a.mp4\"></video>")
        #expect(sources.map(\.media.source) == [.file(URL(filePath: "/tmp/docs/a.mp4"))])
        #expect(sources.map(\.media.kind) == [.video(loops: false, autoplays: false)])
        let webm = cells("<video src=\"a.webm\"></video>")
        #expect(webm.map(\.media.isWebM) == [true])
        // A video with no source that loads shows the text in it.
        #expect(cells("<video src=\"http://example.com/a.mp4\">Your browser cannot play it.</video>").isEmpty)
    }

    @Test
    func a_github_attachment_alone_on_a_line_is_its_video() throws {
        let link = "https://github.com/user-attachments/assets/0d6a1a35-6c4b-4d5f-9d3a-1f0f6b2c3d4e"
        #expect(try cells("Before\n\n\(link)\n\nAfter").map(\.media) == [MarkdownMedia(
            kind: .video(loops: false, autoplays: false), source: .web(#require(URL(string: link))),
            label: "0d6a1a35-6c4b-4d5f-9d3a-1f0f6b2c3d4e",
            width: nil, height: nil
        )])
        // In a sentence, or with other text, it stays a link.
        #expect(cells("See \(link) here").isEmpty)
        #expect(cells("[the clip](\(link))").isEmpty)
        #expect(cells("https://github.com/macterm/macterm").isEmpty)
    }

    @Test
    func a_new_text_of_the_file_keeps_its_cells() {
        let outline = MarkdownOutline(MarkdownParser.parse("![a](a.png) ![b](b.png) ![a](a.png)"))
        let first = MarkdownBuilder(outline: outline, document: document).build()
        var old: [MarkdownMediaCell] = []
        first.enumerateAttribute(.attachment, in: NSRange(location: 0, length: first.length)) { value, _, _ in
            if let cell = (value as? NSTextAttachment)?.attachmentCell as? MarkdownMediaCell { old.append(cell) }
        }
        let builder = MarkdownBuilder(outline: outline, document: document, scale: 2, reusing: old)
        let second = builder.build()
        var new: [MarkdownMediaCell] = []
        second.enumerateAttribute(.attachment, in: NSRange(location: 0, length: second.length)) { value, _, _ in
            if let cell = (value as? NSTextAttachment)?.attachmentCell as? MarkdownMediaCell { new.append(cell) }
        }
        #expect(new.count == 3)
        #expect(zip(old, new).allSatisfy { $0 === $1 })
        #expect(new.allSatisfy { $0.scale == 2 })
    }

    // MARK: The web

    @Test
    func the_web_gets_no_cookie_and_no_http() throws {
        let configuration = MarkdownMediaLoader.configuration
        #expect(configuration.httpCookieStorage == nil)
        #expect(!configuration.httpShouldSetCookies)
        #expect(configuration.httpCookieAcceptPolicy == .never)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(try MarkdownMediaLoader.HTTPSRedirects.allows(URLRequest(url: #require(URL(string: "https://example.com/a.png")))))
        #expect(try !MarkdownMediaLoader.HTTPSRedirects.allows(URLRequest(url: #require(URL(string: "http://example.com/a.png")))))
        #expect(try !MarkdownMediaLoader.HTTPSRedirects.allows(URLRequest(url: #require(URL(string: "file:///etc/hosts")))))
    }

    @Test
    func the_loader_refuses_http_before_any_request() async throws {
        let loader = MarkdownMediaLoader(folder: folder)
        #expect(try await loader.image(#require(URL(string: "http://127.0.0.1:9/a.png"))) == nil)
        #expect(try await loader.video(#require(URL(string: "http://127.0.0.1:9/a.mp4"))) == nil)
    }

    // MARK: Cells in the view

    @Test
    func a_local_image_has_its_size_before_the_first_draw_and_its_view_goes_where_the_text_puts_it() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = NSImage(size: NSSize(width: 120, height: 60), flipped: false) { rect in
            NSColor.systemRed.setFill()
            rect.fill()
            return true
        }
        let tiff = try #require(image.tiffRepresentation)
        let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        try png.write(to: folder.appending(path: "red.png"))
        let document = folder.appending(path: "a.md")

        let cell = try #require(cells("Text\n\n![Red](red.png)\n\nMore", document: document).first)
        #expect(cell.natural == CGSize(width: 120, height: 60))
        #expect(cell.cellSize() == CGSize(width: 120, height: 60))

        let view = MarkdownTextView.make()
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        let attachment = NSTextAttachment()
        attachment.attachmentCell = cell
        view.textStorage?.setAttributedString(NSAttributedString(attachment: attachment))
        view.placeMedia()
        let placed = try #require(view.subviews.first { $0 is MarkdownImageView })
        #expect(placed.frame.size == CGSize(width: 120, height: 60))
        #expect(placed.frame.minX >= view.textContainerOrigin.x)
        #expect(placed.frame.minY >= view.textContainerOrigin.y)
        #expect(placed.hitTest(NSPoint(x: 1, y: 1)) == nil)

        // The text without it takes the view away.
        view.textStorage?.setAttributedString(NSAttributedString(string: "gone"))
        view.placeMedia()
        #expect(!view.subviews.contains { $0 is MarkdownImageView })
    }

    @Test
    func a_webm_video_is_a_box_with_its_name() throws {
        let cell = try #require(cells("<video src=\"media/clip.webm\"></video>").first)
        let view = MarkdownTextView.make()
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        let attachment = NSTextAttachment()
        attachment.attachmentCell = cell
        view.textStorage?.setAttributedString(NSAttributedString(attachment: attachment))
        view.placeMedia()
        let box = try #require(cell.view as? MarkdownVideoBox)
        #expect(cell.cellSize().height == MarkdownVideoBox.height)
        let labels = box.contentView?.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
        #expect(labels == ["clip.webm"])
        let buttons = box.contentView?.subviews.compactMap { ($0 as? NSButton)?.title }
        #expect(buttons == ["Open in Browser"])
    }

    @Test
    func a_local_video_gets_a_player_with_the_rules_of_its_attributes() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try await Self.makeClip(at: folder.appending(path: "clip.mp4"), size: CGSize(width: 64, height: 40))
        let document = folder.appending(path: "a.md")
        let cell = try #require(cells("<video src=\"clip.mp4\" autoplay loop></video>", document: document).first)
        let view = MarkdownTextView.make()
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        view.reduceMotion = { false }
        let attachment = NSTextAttachment()
        attachment.attachmentCell = cell
        view.textStorage?.setAttributedString(NSAttributedString(attachment: attachment))
        view.placeMedia()
        #expect(try await Self.poll { cell.player != nil })
        let player = try #require(cell.player)
        #expect(cell.natural == CGSize(width: 64, height: 40))
        #expect(player.player.isMuted)
        #expect(!player.showsControls)
        #expect((cell.view as? MarkdownPlayerView)?.controlsStyle == AVPlayerViewControlsStyle.none)
        // The view is in no window on screen, so the video does not play.
        view.placeMedia()
        #expect(!player.isPlaying)
    }

    // MARK: Helpers

    /// Polls until `condition` holds, for at most 5 s. It sleeps between
    /// reads, so the player's loading can run.
    static func poll(_ condition: () -> Bool) async throws -> Bool {
        for _ in 0 ..< 100 {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    /// A clip of 10 gray frames at 10 fps, H.264, with no audio track.
    static func makeClip(at url: URL, size: CGSize) async throws -> URL {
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
