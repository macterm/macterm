import Foundation
@testable import Macterm
import Testing

@MainActor
struct SettingsFileWatcherTests {
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("macterm-tests-settings-\(UUID().uuidString)", isDirectory: true)

    private final class Counter {
        var count = 0
    }

    /// Runs `change` and waits for a call after it.
    private func sees(_ counter: Counter, _ change: () throws -> Void) async throws -> Bool {
        // The events of the step before are over.
        try await Task.sleep(for: .milliseconds(300))
        let before = counter.count
        try change()
        for _ in 0 ..< 200 where counter.count == before {
            try await Task.sleep(for: .milliseconds(25))
        }
        return counter.count > before
    }

    @Test
    func sees_each_way_to_change_the_file() async throws {
        let manager = FileManager.default
        defer { try? manager.removeItem(at: folder) }
        let file = folder.appendingPathComponent("config/settings.yaml")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let counter = Counter()
        // Its folder is not there yet.
        let watcher = SettingsFileWatcher(url: file) { counter.count += 1 }
        let parent = file.deletingLastPathComponent()
        #expect(try await sees(counter) { try manager.createDirectory(at: parent, withIntermediateDirectories: true) })
        #expect(try await sees(counter) { try Data("1".utf8).write(to: file) })
        // In place.
        #expect(try await sees(counter) {
            let handle = try FileHandle(forWritingTo: file)
            try handle.write(contentsOf: Data("22".utf8))
            try handle.close()
        })
        // A new file in the place of the old one, two times.
        #expect(try await sees(counter) { try Data("333".utf8).write(to: file, options: .atomic) })
        #expect(try await sees(counter) { try Data("4444".utf8).write(to: file, options: .atomic) })
        #expect(try await sees(counter) { try manager.removeItem(at: file) })
        withExtendedLifetime(watcher) {}
    }

    @Test
    func sees_a_change_of_the_target_and_of_the_link() async throws {
        let manager = FileManager.default
        defer { try? manager.removeItem(at: folder) }
        for name in ["config", "one", "two"] {
            try manager.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let link = folder.appendingPathComponent("config/settings.yaml")
        let one = folder.appendingPathComponent("one/s.yaml")
        let two = folder.appendingPathComponent("two/s.yaml")
        try Data("1".utf8).write(to: one)
        try Data("2".utf8).write(to: two)
        try manager.createSymbolicLink(at: link, withDestinationURL: one)
        let counter = Counter()
        let watcher = SettingsFileWatcher(url: link) { counter.count += 1 }
        #expect(try await sees(counter) { try Data("11".utf8).write(to: one, options: .atomic) })
        #expect(try await sees(counter) {
            try manager.removeItem(at: link)
            try manager.createSymbolicLink(at: link, withDestinationURL: two)
        })
        #expect(try await sees(counter) { try Data("22".utf8).write(to: two, options: .atomic) })
        withExtendedLifetime(watcher) {}
    }
}
