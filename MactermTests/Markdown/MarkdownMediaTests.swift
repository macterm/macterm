import AppKit
import AVFoundation
import AVKit
import CoreVideo
@testable import Macterm
import Testing

@MainActor
struct MarkdownMediaTests {
    private let document = URL(filePath: "/tmp/docs/README.md")
    private let folder = TestRunFolder.url.appending(path: UUID().uuidString, directoryHint: .isDirectory)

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
        #expect(cells("<video src=\"a.webm\"></video>").map(\.media.playsInText) == [false])
        // A playlist would make the player get more from the web by itself.
        #expect(cells("<video src=\"a.m3u8\"></video>").map(\.media.playsInText) == [false])
        #expect(cells("<video src=\"a.MOV\"></video><video src=\"b.m4v\"></video>").map(\.media.playsInText) == [true, true])
        // A GitHub attachment has no extension: the server gives its type.
        #expect(cells("<video src=\"https://example.com/v\"></video>").map(\.media.playsInText) == [true])
        // A video with no source that loads shows the text in it.
        #expect(cells("<video src=\"http://example.com/a.mp4\">Your browser cannot play it.</video>").isEmpty)
    }

    @Test
    func a_github_attachment_alone_on_a_line_is_its_video() throws {
        let link = "https://github.com/user-attachments/assets/0d6a1a35-6c4b-4d5f-9d3a-1f0f6b2c3d4e"
        #expect(try cells("Before\n\n\(link)\n\nAfter").map(\.media) == [MarkdownMedia(
            kind: .video(loops: false, autoplays: false), source: .web(#require(URL(string: link))),
            label: link,
            width: nil, height: nil
        )])
        // In a sentence, or with other text, it stays a link.
        #expect(cells("See \(link) here").isEmpty)
        #expect(cells("[the clip](\(link))").isEmpty)
        #expect(cells("https://github.com/macterm/macterm").isEmpty)
    }

    @Test
    func a_new_text_of_the_file_keeps_its_cells() {
        let outline = MarkdownOutline(MarkdownParser.parse(
            "![a](https://x.org/a.png) <video src=\"b.mp4\"></video> ![a](https://x.org/a.png) ![c](c.png)"
        ))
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
        #expect(new.count == 4)
        #expect(zip(old, new).prefix(3).allSatisfy { $0 === $1 })
        #expect(new.allSatisfy { $0.scale == 2 })
        // A local image is read again: a reload can come from a new image.
        #expect(old[3] !== new[3])
    }

    // MARK: The web

    @Test
    func the_web_gets_no_cookie_and_no_http() throws {
        let configuration = MarkdownMediaLoader.configuration
        #expect(configuration.httpCookieStorage == nil)
        #expect(!configuration.httpShouldSetCookies)
        #expect(configuration.httpCookieAcceptPolicy == .never)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(try MarkdownMediaLoader.allowsRedirect(to: URLRequest(url: #require(URL(string: "https://example.com/a.png")))))
        #expect(try !MarkdownMediaLoader.allowsRedirect(to: URLRequest(url: #require(URL(string: "http://example.com/a.png")))))
        #expect(try !MarkdownMediaLoader.allowsRedirect(to: URLRequest(url: #require(URL(string: "file:///etc/hosts")))))
    }

    @Test
    func a_response_over_the_limit_or_not_a_success_gives_nothing() throws {
        let url = try #require(URL(string: "https://example.com/a.png"))
        func response(_ status: Int, length: Int?) throws -> HTTPURLResponse {
            try #require(HTTPURLResponse(
                url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: length.map { ["Content-Length": "\($0)"] }
            ))
        }
        #expect(try MarkdownMediaLoader.accepts(response(200, length: 100), limit: 100))
        #expect(try MarkdownMediaLoader.accepts(response(200, length: nil), limit: 100))
        #expect(try !MarkdownMediaLoader.accepts(response(200, length: 101), limit: 100))
        #expect(try !MarkdownMediaLoader.accepts(response(404, length: 10), limit: 100))
        #expect(try !MarkdownMediaLoader.accepts(response(302, length: 10), limit: 100))
        #expect(!MarkdownMediaLoader.accepts(
            URLResponse(url: url, mimeType: nil, expectedContentLength: 1, textEncodingName: nil),
            limit: 100
        ))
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
        #expect(cell.cellSize().height == MarkdownVideoBox.height(width: 360))
        let labels = Self.parts(of: box).compactMap { ($0 as? NSTextField)?.stringValue }
        #expect(labels == ["clip.webm"])
        let buttons = Self.parts(of: box).compactMap { ($0 as? NSButton)?.title }
        #expect(buttons == ["Open in Browser"])
    }

    /// The name stays in the box, cut in the middle, and never goes away
    /// (UI reviews 1042 and 1054). The widths are of the text: a wide pane,
    /// a narrow one, and one where the button takes most of the row.
    @Test(arguments: [600, 300, 200] as [CGFloat])
    func a_long_name_stays_in_its_box_and_shows(width: CGFloat) async throws {
        let name = String(repeating: "0123456789abcdef", count: 8) + ".webm"
        let cell = try #require(cells("<video src=\"media/\(name)\"></video>").first)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 400),
            styleMask: [.borderless], backing: .buffered, defer: true
        )
        window.isReleasedWhenClosed = false
        let view = MarkdownTextView.make()
        view.frame = NSRect(x: 0, y: 0, width: width, height: 400)
        window.contentView = view
        let attachment = NSTextAttachment()
        attachment.attachmentCell = cell
        view.textStorage?.setAttributedString(NSAttributedString(attachment: attachment))
        view.placeMedia()
        let box = try #require(cell.view as? MarkdownVideoBox)
        // The box takes its space after the label.
        let room = width - 2 * (view.textContainer?.lineFragmentPadding ?? 0) - 2 * view.textContainerInset.width
        #expect(try await Self.poll {
            view.placeMedia()
            let width = min(360, room)
            return box.frame.size == CGSize(width: width, height: MarkdownVideoBox.height(width: width))
        })
        box.layoutSubtreeIfNeeded()
        let label = try #require(Self.parts(of: box).compactMap { $0 as? NSTextField }.first)
        let button = try #require(Self.parts(of: box).compactMap { $0 as? NSButton }.first)
        for part in [label, button] {
            let frame = part.convert(part.bounds, to: box)
            #expect(box.bounds.contains(frame), "\(part) at \(frame) is out of \(box.bounds)")
        }
        #expect(label.frame.width >= 60, "The name is \(label.frame.width) pt wide in a box of \(box.frame.width) pt")
        #expect(button.frame.width >= button.fittingSize.width || box.frame.width < 200)
    }

    @Test
    func a_click_stops_and_plays_a_video_with_no_controls() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try await Self.makeClip(at: folder.appending(path: "clip.mp4"), size: CGSize(width: 64, height: 40))
        let cell = try #require(cells("<video src=\"clip.mp4\" autoplay loop></video>", document: folder.appending(path: "a.md")).first)
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 600, height: 400),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = MarkdownTextView.make()
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        window.contentView = view
        window.alphaValue = 0
        window.orderFrontRegardless()
        view.reduceMotion = { false }
        view.isWindowVisible = { _ in true }
        let attachment = NSTextAttachment()
        attachment.attachmentCell = cell
        view.textStorage?.setAttributedString(NSAttributedString(attachment: attachment))
        view.placeMedia()
        #expect(try await Self.poll { cell.player != nil })
        view.placeMedia()
        let player = try #require(cell.player)
        let playerView = try #require(cell.view as? MarkdownPlayerView)
        #expect(player.isPlaying)

        // The click goes to the video, not to a view inside the player.
        let center = playerView.convert(NSPoint(x: playerView.bounds.midX, y: playerView.bounds.midY), to: nil)
        #expect(window.contentView?.hitTest(view.superview?.convert(center, from: nil) ?? center) === playerView)
        func click() throws {
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try #require(NSEvent.mouseEvent(
                    with: type, location: center, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                ))
            }
            // A view that tracks the click reads the mouse-up from the queue.
            try window.postEvent(event(.leftMouseUp), atStart: false)
            try window.sendEvent(event(.leftMouseDown))
        }
        try click()
        #expect(!player.isPlaying)
        // A draw keeps it stopped.
        view.placeMedia()
        #expect(!player.isPlaying)
        try click()
        #expect(player.isPlaying)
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
        // No Live Text: its analysis can deadlock a close (issue 1588).
        #expect((cell.view as? MarkdownPlayerView)?.allowsVideoFrameAnalysis == false)
        // The view is in no window on screen, so the video does not play.
        view.placeMedia()
        #expect(!player.isPlaying)
    }

    @Test
    func a_video_plays_on_screen_and_pauses_when_the_text_scrolls_it_away() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try await Self.makeClip(at: folder.appending(path: "clip.mp4"), size: CGSize(width: 64, height: 40))
        let source = "<video src=\"clip.mp4\" autoplay loop></video>\n\n" + (1 ... 300).map { "Line \($0)" }.joined(separator: "\n\n")
        let text = MarkdownBuilder(outline: MarkdownOutline(MarkdownParser.parse(source)), document: folder.appending(path: "a.md")).build()
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        let view = MarkdownTextView.make()
        view.frame = NSRect(origin: .zero, size: scroll.contentSize)
        scroll.documentView = view
        view.reduceMotion = { false }
        view.isWindowVisible = { _ in true }
        view.textStorage?.setAttributedString(text)
        view.placeMedia()
        let cell = try #require(view.mediaCells.first)
        #expect(try await Self.poll { cell.player != nil })
        view.placeMedia()
        #expect(cell.player?.isPlaying == true)
        #expect(cell.view?.superview === view)

        view.scroll(toCharacter: (view.string as NSString).range(of: "Line 300").location)
        view.placeMedia()
        #expect(cell.player?.isPlaying == false)
        #expect(cell.view?.superview == nil)

        view.scroll(toCharacter: 0)
        view.placeMedia()
        #expect(cell.player?.isPlaying == true)

        // Reduce Motion stops it.
        view.reduceMotion = { true }
        view.placeMedia()
        #expect(cell.player?.isPlaying == false)
    }

    @Test
    func a_view_goes_on_the_line_of_its_character() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Self.writePNG(folder.appending(path: "big.png"), size: CGSize(width: 200, height: 100))
        try Self.writePNG(folder.appending(path: "badge.png"), size: CGSize(width: 40, height: 12))
        let source = "# Title\n\nSome text above.\n\n- a list item ![badge](badge.png) after\n\n> ![Big](big.png)\n"
        let text = MarkdownBuilder(outline: MarkdownOutline(MarkdownParser.parse(source)), document: folder.appending(path: "a.md")).build()
        let view = MarkdownTextView.make()
        view.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        view.textStorage?.setAttributedString(text)
        view.placeMedia()
        let layoutManager = try #require(view.layoutManager)
        let string = view.string as NSString
        for (cell, name) in zip(view.mediaCells, ["badge", "Big"]) {
            let placed = try #require(cell.view)
            var index = 0
            text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, range, _ in
                if (value as? NSTextAttachment)?.attachmentCell === cell { index = range.location }
            }
            let glyph = layoutManager.glyphIndexForCharacter(at: index)
            let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
            #expect(line.contains(placed.frame), "\(name): \(placed.frame) not in \(line)")
        }
        // The badge sits in its line of text, after the words before it.
        let badge = try #require(view.mediaCells.first?.view)
        #expect(badge.frame.size == CGSize(width: 40, height: 12))
        let words = try layoutManager.boundingRect(
            forGlyphRange: layoutManager.glyphRange(forCharacterRange: string.range(of: "a list item"), actualCharacterRange: nil),
            in: #require(view.textContainer)
        ).offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
        #expect(badge.frame.minX >= words.maxX)
        #expect(badge.frame.maxY > words.midY && badge.frame.minY < words.maxY)
    }

    @Test
    func a_rich_copy_of_an_image_keeps_the_text() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Self.writePNG(folder.appending(path: "red.png"), size: CGSize(width: 20, height: 20))
        let text = MarkdownBuilder(
            outline: MarkdownOutline(MarkdownParser.parse("before ![Red](red.png) after")), document: folder.appending(path: "a.md")
        ).build()
        let view = MarkdownTextView.make()
        view.textStorage?.setAttributedString(text)
        view.selectAll(nil)
        // The text view writes the older names of the rich types.
        #expect(view.writablePasteboardTypes.count == 3)
        for type in view.writablePasteboardTypes {
            let pasteboard = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))
            defer { pasteboard.releaseGlobally() }
            pasteboard.declareTypes([type], owner: nil)
            #expect(view.writeSelection(to: pasteboard, type: type), "\(type.rawValue)")
            let data = try #require(pasteboard.data(forType: type))
            let copied = NSAttributedString(rtfd: data, documentAttributes: nil)?.string
                ?? NSAttributedString(rtf: data, documentAttributes: nil)?.string
                ?? String(data: data, encoding: .utf8)
            #expect(copied?.contains("before") == true, "\(type.rawValue)")
            #expect(copied?.contains("after") == true, "\(type.rawValue)")
        }
    }

    // MARK: Helpers

    /// The views inside `view`, at any depth.
    static func parts(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + parts(of: $0) }
    }

    static func writePNG(_ url: URL, size: CGSize) throws {
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.systemRed.setFill()
            rect.fill()
            return true
        }
        let tiff = try #require(image.tiffRepresentation)
        try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])).write(to: url)
    }

    /// Polls until `condition` holds, for at most 5 s. It sleeps between
    /// reads, so the player's loading can run.
    static func poll(_ condition: () -> Bool) async throws -> Bool {
        for _ in 0 ..< 100 {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    /// A clip of 5 frames in HEVC with alpha: the left half is clear, the
    /// right half is opaque gray. Nil when the Mac has no encoder for it (a
    /// virtual machine can lack one).
    static func makeAlphaClip(at url: URL, size: CGSize) async throws -> URL? {
        let width = Int(size.width), height = Int(size.height)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevcWithAlpha, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        guard writer.canAdd(input) else { return nil }
        writer.add(input)
        guard writer.startWriting() else { return nil }
        writer.startSession(atSourceTime: .zero)
        for frame in 0 ..< 5 {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { return nil }
                try await Task.sleep(for: .milliseconds(5))
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
            let pixels = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            if let base = CVPixelBufferGetBaseAddress(pixels)?.assumingMemoryBound(to: UInt8.self) {
                let row = CVPixelBufferGetBytesPerRow(pixels)
                for y in 0 ..< height {
                    for x in 0 ..< width {
                        let byte: UInt8 = x < width / 2 ? 0 : 160
                        let alpha: UInt8 = x < width / 2 ? 0 : 255
                        let pixel = base + y * row + x * 4
                        (pixel[0], pixel[1], pixel[2], pixel[3]) = (byte, byte, byte, alpha)
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return writer.status == .completed ? url : nil
    }

    /// A clip of 10 gray frames at 10 fps, H.264, with no audio track. Each
    /// byte of a frame is `level(frame)`.
    static func makeClip(at url: URL, size: CGSize, level: (Int) -> Int32 = { Int32($0 * 20) }) async throws -> URL {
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
                memset(base, level(frame), CVPixelBufferGetDataSize(pixels))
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
