import Foundation

/// Tells that `settings.yaml` can have changed, from any program.
///
/// It watches folders, and not only the file: a `git checkout` and most
/// editors put a new file in the place of the old one, and a watch of the old
/// file then says nothing. It also watches the file, for a program that
/// writes into it. `ResolvedPath.folders` has the folder of each symlink, so
/// a link that goes to another file is seen too.
///
/// A call is a hint. The owner reads the file and compares it.
@MainActor
final class SettingsFileWatcher {
    /// One save gives some events. The wait puts them together.
    static let settleTime = Duration.milliseconds(100)

    private let url: URL
    private let onChange: @MainActor () -> Void
    private var sources: [DispatchSourceFileSystemObject] = []
    private var pending: Task<Void, Never>?

    init(url: URL, onChange: @escaping @MainActor () -> Void) {
        self.url = url
        self.onChange = onChange
        watch()
    }

    deinit {
        pending?.cancel()
        sources.forEach { $0.cancel() }
    }

    private func watch() {
        sources.forEach { $0.cancel() }
        let path = ResolvedPath(url)
        let folders = Set(path.folders.map { Self.nearestFolder($0).path })
        sources = folders.compactMap { source(for: $0, [.write, .delete, .rename]) }
        if let file = source(for: path.target.path, [.write, .extend, .attrib, .delete, .rename]) { sources.append(file) }
    }

    /// `folder`, or the first folder above it that is there.
    private static func nearestFolder(_ folder: URL) -> URL {
        var folder = folder
        while folder.pathComponents.count > 1, !FileManager.default.fileExists(atPath: folder.path) {
            folder.deleteLastPathComponent()
        }
        return folder
    }

    private func source(for path: String, _ events: DispatchSource.FileSystemEvent) -> DispatchSourceFileSystemObject? {
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: events, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.changed() } }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        return source
    }

    private func changed() {
        guard pending == nil else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(for: Self.settleTime)
            guard !Task.isCancelled, let self else { return }
            pending = nil
            // First the new watch, then the read: a change between the two
            // gives an event.
            watch()
            onChange()
        }
    }
}
