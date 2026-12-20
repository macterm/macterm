import AppKit
import os
import UniformTypeIdentifiers

private let logger = Logger(subsystem: appBundleID, category: "MarkdownMedia")

/// An image or a video in a Markdown document, as the file names it (design
/// 019 §5). `MarkdownMediaCell` shows it.
struct MarkdownMedia: Hashable {
    enum Kind: Hashable {
        case image
        /// The attributes of `<video>`. A video is always muted at the start.
        case video(loops: Bool, autoplays: Bool)
    }

    let kind: Kind
    let source: Source
    /// The alt text of an image, or the file name of a video. The cell shows
    /// it until the media is there, and in its place when it cannot load.
    let label: String
    /// The width and the height that the file gives, at the actual size.
    let width: CGFloat?
    let height: CGFloat?

    /// Where the bytes come from. Only these two: no `http`, no other scheme.
    enum Source: Hashable {
        case file(URL)
        case web(URL)

        /// The source of `src` in the document `document`, or nil when the
        /// viewer does not load it. The rules are those of a link
        /// (`MarkdownLink`), and then only `https` on the web.
        init?(_ src: String, from document: URL) {
            switch MarkdownLink(src, from: document) {
            case let .web(url) where url.scheme?.lowercased() == "https": self = .web(url)
            case let .document(url, _),
                 let .file(url): self = .file(url)
            default: return nil
            }
        }

        var url: URL {
            switch self {
            case let .file(url),
                 let .web(url): url
            }
        }
    }

    /// AVFoundation cannot play WebM, so such a video is a box with its name
    /// and Open in Browser (Ethan, 2026-12-17).
    var isWebM: Bool {
        source.url.pathExtension.lowercased() == "webm"
    }

    /// The size in the text, at the scale of the text, in at most `room`
    /// points of width. `natural` is the size of the image or the video.
    func size(natural: CGSize, scale: CGFloat, room: CGFloat) -> CGSize {
        var size = CGSize(width: natural.width * scale, height: natural.height * scale)
        if let width, natural.width > 0 {
            size = CGSize(width: width * scale, height: (height ?? natural.height * width / natural.width) * scale)
        } else if let height, natural.height > 0 {
            size = CGSize(width: natural.width * height / natural.height * scale, height: height * scale)
        }
        if size.width > room, size.width > 0 { size = CGSize(width: room, height: size.height * room / size.width) }
        return CGSize(width: max(size.width.rounded(), 1), height: max(size.height.rounded(), 1))
    }

    /// A number of `width` or `height`, in pixels. A percent is not a size.
    static func number(_ text: String?) -> CGFloat? {
        guard let text = text?.trimmingCharacters(in: .whitespaces).lowercased() else { return nil }
        let digits = text.hasSuffix("px") ? String(text.dropLast(2)) : text
        guard let value = Double(digits), value > 0 else { return nil }
        return CGFloat(value)
    }

    /// GitHub writes a video as a link alone on a line, to an address of its
    /// attachments. Such a line becomes the video.
    static func isGitHubVideo(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased() else { return false }
        let parts = url.pathComponents.filter { $0 != "/" }
        switch host {
        case "github.com":
            // /user-attachments/assets/<id> and /<owner>/<repository>/assets/<number>/<id>
            if parts.count == 3, parts[0] == "user-attachments", parts[1] == "assets" { return true }
            return parts.count == 5 && parts[2] == "assets"
        case "user-images.githubusercontent.com":
            return ["mp4", "mov"].contains(url.pathExtension.lowercased())
        default:
            return false
        }
    }
}

/// Gets images and videos from the web: no cookies, no referrer, no `http`,
/// also after a redirect. A result stays for the life of the app, so a reload
/// or a new text size does not get it again.
@MainActor
final class MarkdownMediaLoader {
    static let shared = MarkdownMediaLoader()

    /// The largest image and the largest video that the viewer gets.
    static let imageLimit = 20 << 20
    static let videoLimit = 100 << 20

    private let session: URLSession
    private let folder: URL
    private var images: [URL: Task<NSImage?, Never>] = [:]
    private var videos: [URL: Task<URL?, Never>] = [:]

    init(folder: URL = FileManager.default.temporaryDirectory.appending(path: "markdown-media-\(getpid())", directoryHint: .isDirectory)) {
        session = URLSession(configuration: Self.configuration, delegate: HTTPSRedirects(), delegateQueue: nil)
        self.folder = folder
    }

    /// An ephemeral session with no cookie store: it sends no cookie and keeps
    /// none.
    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 30
        return configuration
    }

    func image(_ url: URL) async -> NSImage? {
        let task = images[url] ?? Task<NSImage?, Never> { [session] in
            guard let (data, _) = await Self.get(url, limit: Self.imageLimit, session: session) else { return nil }
            return NSImage(data: data)
        }
        images[url] = task
        return await task.value
    }

    /// The video in a file of its own, because the player then needs no
    /// network and sends no cookie.
    func video(_ url: URL) async -> URL? {
        let task = videos[url] ?? Task<URL?, Never> { [session, folder] in
            guard let (data, type) = await Self.get(url, limit: Self.videoLimit, session: session) else { return nil }
            let name = UUID()
                .uuidString + "." + (type?.preferredFilenameExtension ?? (url.pathExtension.isEmpty ? "mp4" : url.pathExtension))
            let file = folder.appending(path: name)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try data.write(to: file)
                return file
            } catch {
                logger.error("cannot keep a video: \(EnglishErrorText.describe(error), privacy: .public)")
                return nil
            }
        }
        videos[url] = task
        return await task.value
    }

    nonisolated private static func get(_ url: URL, limit: Int, session: URLSession) async -> (Data, UTType?)? {
        guard url.scheme?.lowercased() == "https" else { return nil }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let response = response as? HTTPURLResponse, (200 ..< 300).contains(response.statusCode),
                  response.expectedContentLength <= Int64(limit)
            else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                logger.info("media not loaded: \(url.host() ?? "", privacy: .public), status \(status, privacy: .public)")
                return nil
            }
            var data = Data()
            if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
            for try await byte in bytes {
                data.append(byte)
                if data.count > limit { return nil }
            }
            return (data, response.mimeType.flatMap { UTType(mimeType: $0) })
        } catch {
            logger.info("media not loaded: \(url.host() ?? "", privacy: .public), \(EnglishErrorText.describe(error), privacy: .public)")
            return nil
        }
    }

    /// Follows a redirect only to `https`.
    final class HTTPSRedirects: NSObject, URLSessionTaskDelegate {
        static func allows(_ request: URLRequest) -> Bool {
            request.url?.scheme?.lowercased() == "https"
        }

        func urlSession(
            _: URLSession,
            task _: URLSessionTask,
            willPerformHTTPRedirection _: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            guard Self.allows(request) else { return nil }
            var request = request
            request.httpShouldHandleCookies = false
            request.setValue(nil, forHTTPHeaderField: "Referer")
            return request
        }
    }
}
