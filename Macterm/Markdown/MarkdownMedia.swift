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

    /// Where the bytes come from. Only these: no `http`, no other scheme.
    enum Source: Hashable {
        case file(URL)
        /// A file on the host of the document.
        case host(RemoteFile)
        case web(URL)

        /// The source of `src` in the document `document`, or nil when the
        /// viewer does not load it. The rules are those of a link
        /// (`MarkdownLink`), and then only `https` on the web.
        init?(_ src: String, from document: URL) {
            switch MarkdownLink(src, from: document) {
            case let .web(url) where url.scheme?.lowercased() == "https": self = .web(url)
            case let .document(url, _),
                 let .file(url): self = RemoteFile(url).map(Self.host) ?? .file(url)
            default: return nil
            }
        }

        var url: URL {
            switch self {
            case let .file(url),
                 let .web(url): url
            case let .host(file): file.url
            }
        }
    }

    /// A video that the text can play: MP4 or QuickTime. Any other, such as
    /// WebM, is a box. A web address with no extension (a GitHub attachment)
    /// gets its type from the server.
    var playsInText: Bool {
        let name = source.url.pathExtension.lowercased()
        if case .web = source, name.isEmpty { return true }
        return MarkdownMediaLoader.videoExtensions.contains(name)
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
/// also after a redirect. The bytes go to a file as they come, and a file
/// over the limit stops. A loaded image or video stays for the life of the
/// app, so a reload or a new text size does not get it again. A failure does
/// not stay.
@MainActor
final class MarkdownMediaLoader {
    static let shared = MarkdownMediaLoader(
        folder: FileManager.default.temporaryDirectory.appending(path: "\(appBundleID).markdown-media", directoryHint: .isDirectory)
    )

    /// The largest image and the largest video that the viewer gets.
    nonisolated static let imageLimit = 20 << 20
    nonisolated static let videoLimit = 100 << 20

    private let session = URLSession(configuration: configuration)
    private let folder: URL
    private let images = NSCache<NSURL, NSImage>()
    private var videos: [URL: URL] = [:]
    private var loading: [URL: Task<URL?, Never>] = [:]

    /// The files of an earlier launch are not needed, so the folder starts
    /// empty.
    init(folder: URL) {
        self.folder = folder
        images.countLimit = 200
        try? FileManager.default.removeItem(at: folder)
    }

    /// An ephemeral session with no cookie store: it sends no cookie and keeps
    /// none.
    nonisolated static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 30
        return configuration
    }

    func image(_ url: URL) async -> NSImage? {
        if let image = images.object(forKey: url as NSURL) { return image }
        guard let file = await load(url, limit: Self.imageLimit, video: false) else { return nil }
        let data = await Task.detached { try? Data(contentsOf: file) }.value
        try? FileManager.default.removeItem(at: file)
        guard let image = data.flatMap(NSImage.init(data:)) else { return nil }
        images.setObject(image, forKey: url as NSURL)
        return image
    }

    /// The video in a file of its own, because the player then needs no
    /// network and sends no cookie.
    func video(_ url: URL) async -> URL? {
        if let file = videos[url] { return file }
        let file = await load(url, limit: Self.videoLimit, video: true)
        videos[url] = file
        return file
    }

    /// One load of an address at a time, also when two cells ask.
    private func load(_ url: URL, limit: Int, video: Bool) async -> URL? {
        let task = loading[url] ?? Task.detached { [session, folder] in
            await Self.download(url, limit: limit, video: video, into: folder, session: session)
        }
        loading[url] = task
        let file = await task.value
        loading[url] = nil
        return file
    }

    nonisolated static func download(_ url: URL, limit: Int, video: Bool, into folder: URL, session: URLSession) async -> URL? {
        guard url.scheme?.lowercased() == "https" else { return nil }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            logger.error("cannot make the media folder: \(EnglishErrorText.describe(error), privacy: .public)")
            return nil
        }
        let file = folder.appending(path: UUID().uuidString)
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        let type: UTType? = await withCheckedContinuation { continuation in
            let task = session.dataTask(with: request)
            task.delegate = Download(file: file, limit: limit) { continuation.resume(returning: $0) }
            task.resume()
        }
        guard let type else { return nil }
        guard video else { return file }
        // The player reads only these files. Another type, such as a
        // playlist, would make it get more from the web by itself.
        let name = type.preferredFilenameExtension.flatMap { Self.videoExtensions.contains($0) ? $0 : nil }
            ?? (Self.videoExtensions.contains(url.pathExtension.lowercased()) ? url.pathExtension.lowercased() : nil)
        guard let name else {
            logger.info("media not loaded: \(url.host() ?? "", privacy: .public), type \(type.identifier, privacy: .public)")
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        let video = file.appendingPathExtension(name)
        do {
            try FileManager.default.moveItem(at: file, to: video)
            return video
        } catch {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
    }

    /// The videos that play in the text. AVFoundation plays them from the
    /// file only.
    nonisolated static let videoExtensions: Set<String> = ["mp4", "m4v", "mov"]

    nonisolated static func allowsRedirect(to request: URLRequest) -> Bool {
        request.url?.scheme?.lowercased() == "https"
    }

    /// Whether a response can give its bytes: a success, and no more than
    /// the limit when it says its length.
    nonisolated static func accepts(_ response: URLResponse, limit: Int) -> Bool {
        guard let response = response as? HTTPURLResponse, (200 ..< 300).contains(response.statusCode) else { return false }
        return response.expectedContentLength <= Int64(limit)
    }

    /// One download into a file. It gives the type of the bytes, or nil.
    private final class Download: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let file: URL
        private let limit: Int
        private let done: (UTType?) -> Void
        private var handle: FileHandle?
        private var count = 0
        private var type: UTType?

        init(file: URL, limit: Int, done: @escaping (UTType?) -> Void) {
            self.file = file
            self.limit = limit
            self.done = done
        }

        func urlSession(
            _: URLSession,
            task _: URLSessionTask,
            willPerformHTTPRedirection _: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            guard MarkdownMediaLoader.allowsRedirect(to: request) else { return nil }
            var request = request
            request.httpShouldHandleCookies = false
            request.setValue(nil, forHTTPHeaderField: "Referer")
            return request
        }

        func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession
            .ResponseDisposition
        {
            guard MarkdownMediaLoader.accepts(response, limit: limit),
                  FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil),
                  let handle = try? FileHandle(forWritingTo: file)
            else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let host = dataTask.originalRequest?.url?.host() ?? ""
                logger.info("media not loaded: \(host, privacy: .public), status \(status, privacy: .public)")
                return .cancel
            }
            self.handle = handle
            type = response.mimeType.flatMap { UTType(mimeType: $0) } ?? .data
            return .allow
        }

        func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            count += data.count
            guard count <= limit, (try? handle?.write(contentsOf: data)) != nil else {
                type = nil
                dataTask.cancel()
                return
            }
        }

        func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError error: (any Error)?) {
            try? handle?.close()
            let result = error == nil ? type : nil
            if result == nil { try? FileManager.default.removeItem(at: file) }
            done(result)
        }
    }
}
