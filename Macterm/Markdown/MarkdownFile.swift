import Foundation

/// What the viewer read from a file.
enum MarkdownFileContent: Equatable {
    case text(String)
    case tooLarge
    case notText
    case missing
}

/// The Markdown files of the viewer: which files are Markdown, and how it
/// reads one.
enum MarkdownFile {
    /// A document of this size has more than 100 times the text of a long
    /// README. The layout of a larger one takes seconds.
    static let sizeLimit = 5_000_000

    static func isMarkdown(_ url: URL) -> Bool {
        ["md", "markdown"].contains(url.pathExtension.lowercased())
    }

    static func read(_ url: URL, sizeLimit: Int = sizeLimit) -> MarkdownFileContent {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .missing }
        defer { try? handle.close() }
        // One byte more than the limit tells a larger file, with no read of
        // all of it.
        let data: Data
        do {
            // An empty file gives nil.
            data = try handle.read(upToCount: sizeLimit + 1) ?? Data()
        } catch {
            return .missing
        }
        guard data.count <= sizeLimit else { return .tooLarge }
        guard !data.contains(0), let text = String(bytes: data, encoding: .utf8) else { return .notText }
        return .text(text)
    }
}

/// Tells the viewer that its file may have changed.
///
/// It watches the file for a write in place, and the folder for a new file
/// under the same name, because most editors write a second file and rename
/// it. The calls are a hint, and they come for other files of the folder too:
/// the owner compares what it reads.
@MainActor
final class MarkdownFileWatcher {
    private let url: URL
    private let onChange: @MainActor () -> Void
    private var folder: DispatchSourceFileSystemObject?
    private var file: DispatchSourceFileSystemObject?
    private var pending: Task<Void, Never>?

    init(url: URL, onChange: @escaping @MainActor () -> Void) {
        self.url = url.resolvingSymlinksInPath()
        self.onChange = onChange
        folder = source(for: self.url.deletingLastPathComponent(), [.write])
        watchFile()
    }

    deinit {
        pending?.cancel()
        folder?.cancel()
        file?.cancel()
    }

    private func watchFile() {
        file?.cancel()
        file = source(for: url, [.write, .extend, .delete, .rename])
    }

    private func source(for url: URL, _ events: DispatchSource.FileSystemEvent) -> DispatchSourceFileSystemObject? {
        let descriptor = open(url.path(percentEncoded: false), O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: events, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.changed() } }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        return source
    }

    /// One save can give some events. The wait puts them together.
    private func changed() {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, let self else { return }
            // The name can be a new file now.
            watchFile()
            onChange()
        }
    }
}
