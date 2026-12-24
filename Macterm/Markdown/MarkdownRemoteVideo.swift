import AVFoundation
import UniformTypeIdentifiers

/// Gives AVFoundation the bytes of a video on a host, block by block
/// (`RemoteFileReader`). The asset keeps only a weak link to it, so the
/// player holds it.
final class MarkdownRemoteVideo: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    /// How long a request waits before it asks for the link again.
    static let retryAfter: Duration = .seconds(1)

    let asset: AVURLAsset
    private let path: String
    private let info: RemoteFileReader.Info
    private let files: RemoteFileReader
    private let queue = DispatchQueue(label: "\(appBundleID).markdown-remote-video")
    /// The requests that run. Only `queue` uses it.
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    /// Nil when the video is over the limit or cannot be read. With no
    /// connection, it waits for one.
    static func open(_ file: RemoteFile, files: RemoteFileReader) async -> MarkdownRemoteVideo? {
        guard let info = try? await waiting({ try await files.info(file.path) }),
              info.size <= MarkdownMediaLoader.videoLimit
        else { return nil }
        return MarkdownRemoteVideo(file, info: info, files: files)
    }

    private init(_ file: RemoteFile, info: RemoteFileReader.Info, files: RemoteFileReader) {
        asset = AVURLAsset(url: file.url)
        path = file.path
        self.info = info
        self.files = files
        super.init()
        asset.resourceLoader.setDelegate(self, queue: queue)
    }

    /// A player with a request that failed never plays again. So a request
    /// waits while the host is not connected.
    private static func waiting<Value: Sendable>(_ read: @Sendable () async throws -> Value) async throws -> Value {
        while true {
            do {
                return try await read()
            } catch RemoteFileReader.Failure.notConnected {
                try await Task.sleep(for: retryAfter)
            }
        }
    }

    /// AVFoundation lets any thread answer a request.
    private struct Request: @unchecked Sendable {
        let value: AVAssetResourceLoadingRequest
    }

    func resourceLoader(
        _: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        if let content = loadingRequest.contentInformationRequest {
            content.contentType = UTType(filenameExtension: (path as NSString).pathExtension)?.identifier
            content.contentLength = Int64(info.size)
            content.isByteRangeAccessSupported = true
        }
        let request = Request(value: loadingRequest)
        let id = ObjectIdentifier(loadingRequest)
        tasks[id] = Task { [weak self, path, info, files] in
            await Self.answer(request, path: path, info: info, files: files)
            self?.finished(id)
        }
        return true
    }

    func resourceLoader(_: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        tasks.removeValue(forKey: ObjectIdentifier(loadingRequest))?.cancel()
    }

    private func finished(_ id: ObjectIdentifier) {
        queue.async { self.tasks[id] = nil }
    }

    deinit {
        tasks.values.forEach { $0.cancel() }
    }

    private static func answer(_ request: Request, path: String, info: RemoteFileReader.Info, files: RemoteFileReader) async {
        let request = request.value
        do {
            if let data = request.dataRequest {
                let start = Int(data.requestedOffset)
                let end = data.requestsAllDataToEndOfResource ? info.size : min(start + data.requestedLength, info.size)
                var offset = start
                while offset < end {
                    try Task.checkCancellation()
                    let at = offset
                    let bytes = try await waiting { try await files.bytes(path, info, at: at) }
                    try Task.checkCancellation()
                    let part = bytes.prefix(end - offset)
                    data.respond(with: part)
                    offset += part.count
                }
            }
            request.finishLoading()
        } catch {
            if !request.isCancelled { request.finishLoading(with: error) }
        }
    }
}
