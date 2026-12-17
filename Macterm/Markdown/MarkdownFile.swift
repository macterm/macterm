import Foundation

/// What the view read from a file.
enum MarkdownFileContent: Equatable {
    case text(String)
    case tooLarge
    case notText
    /// Gone, not a file, or with no permission to read it.
    case unreadable
}

/// The Markdown files of the view: which files are Markdown, and how it
/// reads one.
enum MarkdownFile {
    /// An estimate (design 019): more than 100 times the text of a long
    /// README.
    static let sizeLimit = 5_000_000

    static func isMarkdown(_ url: URL) -> Bool {
        ["md", "markdown"].contains(url.pathExtension.lowercased())
    }

    static func read(_ url: URL, sizeLimit: Int = sizeLimit) -> MarkdownFileContent {
        // A pipe would block the read.
        let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey])
        guard values?.isRegularFile == true, let handle = try? FileHandle(forReadingFrom: url) else { return .unreadable }
        defer { try? handle.close() }
        // One byte more than the limit tells a larger file, with no read of
        // all of it.
        let data: Data
        do {
            // An empty file gives nil.
            data = try handle.read(upToCount: sizeLimit + 1) ?? Data()
        } catch {
            return .unreadable
        }
        guard data.count <= sizeLimit else { return .tooLarge }
        guard !data.contains(0), let text = String(bytes: data, encoding: .utf8) else { return .notText }
        return .text(text)
    }
}

/// Tells the view that its file changed.
///
/// It watches the file for a write in place, and the folder for a new file
/// under the same name, because most editors write a second file and rename
/// it.
@MainActor
final class MarkdownFileWatcher {
    /// What tells one state of the file from the next, with no read of it.
    private struct Stamp: Equatable {
        let number: Int?
        let size: Int?
        let date: Date?

        init(_ url: URL) {
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
            number = attributes?[.systemFileNumber] as? Int
            size = attributes?[.size] as? Int
            date = attributes?[.modificationDate] as? Date
        }
    }

    private let url: URL
    private var stamp: Stamp
    private let onChange: @MainActor () -> Void
    private var folder: DispatchSourceFileSystemObject?
    private var file: DispatchSourceFileSystemObject?
    private var pending: Task<Void, Never>?

    init(url: URL, onChange: @escaping @MainActor () -> Void) {
        self.url = url.resolvingSymlinksInPath()
        stamp = Stamp(self.url)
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

    /// One save can give some events. The wait puts them together. A new event
    /// does not start the wait again, because a folder can change all the time.
    private func changed() {
        guard pending == nil else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, let self else { return }
            pending = nil
            let stamp = Stamp(url)
            guard stamp != self.stamp else { return }
            self.stamp = stamp
            // The name can be a new file now.
            watchFile()
            onChange()
        }
    }
}
