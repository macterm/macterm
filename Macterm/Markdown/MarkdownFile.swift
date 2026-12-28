import Foundation

/// What the view read from a file.
enum MarkdownFileContent: Equatable {
    case text(String)
    case tooLarge
    case notText
    /// Gone, not a file, or with no permission to read it.
    case unreadable
    /// The file is on a host with no connection.
    case notConnected
    /// The file is on a host with no server, or with an old one.
    case needsServer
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
        return content(of: data)
    }

    /// Reads a file on a host.
    static func read(_ path: String, from files: RemoteFileReader, sizeLimit: Int = sizeLimit) async -> MarkdownFileContent {
        do {
            return try await content(of: files.data(path, limit: sizeLimit))
        } catch let failure as RemoteFileReader.Failure {
            switch failure {
            case .notConnected: return .notConnected
            case .needsServer: return .needsServer
            case .tooLarge: return .tooLarge
            case .unreadable,
                 .changed: return .unreadable
            }
        } catch {
            return .unreadable
        }
    }

    private static func content(of data: Data) -> MarkdownFileContent {
        guard !data.contains(0), let text = String(bytes: data, encoding: .utf8) else { return .notText }
        return .text(text)
    }
}

/// Tells the view that its file changed.
///
/// It watches the file for a write in place, and the folder for a new file
/// under the same name, because most editors write a second file and rename
/// it. While the folder is gone too, it watches the nearest folder that exists.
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
    /// The file itself had an event. The stamp does not decide then: on some
    /// disks, two saves in one second have the same date.
    private var fileHadEvent = false
    private var folderHadEvent = false

    init(url: URL, onChange: @escaping @MainActor () -> Void) {
        self.url = url.resolvingSymlinksInPath()
        stamp = Stamp(self.url)
        self.onChange = onChange
        watchFolder()
        watchFile()
    }

    deinit {
        pending?.cancel()
        folder?.cancel()
        file?.cancel()
    }

    private func watchFolder() {
        folder?.cancel()
        var folder = url
        repeat {
            folder.deleteLastPathComponent()
            self.folder = source(for: folder, [.write, .delete, .rename]) {
                $0.folderHadEvent = true
                $0.changed()
            }
        } while self.folder == nil && folder.pathComponents.count > 1
    }

    private func watchFile() {
        file?.cancel()
        file = source(for: url, [.write, .extend, .delete, .rename]) {
            $0.fileHadEvent = true
            $0.changed()
        }
    }

    private func source(
        for url: URL,
        _ events: DispatchSource.FileSystemEvent,
        _ handler: @escaping @MainActor (MarkdownFileWatcher) -> Void
    ) -> DispatchSourceFileSystemObject? {
        let descriptor = open(url.path(percentEncoded: false), O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: events, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self.map(handler) } }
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
            if folderHadEvent {
                folderHadEvent = false
                // The path can be a new folder now, or one that is gone.
                watchFolder()
            }
            let stamp = Stamp(url)
            guard fileHadEvent || stamp != self.stamp else { return }
            fileHadEvent = false
            self.stamp = stamp
            // The name can be a new file now.
            watchFile()
            onChange()
        }
    }
}
