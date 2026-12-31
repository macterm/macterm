import Foundation
@testable import Macterm

/// The temporary folders of this test run (issue 1511). Every test puts its
/// temporary files and folders in them, never in
/// `FileManager.default.temporaryDirectory` or `/tmp` itself. The SwiftLint
/// rule `test_temp_folder` refuses `temporaryDirectory` in `MactermTests/`.
///
/// - `url` is `<temp>/macterm-test-runs/<name>/`, for files.
/// - `newShortPath()` gives a path for a new folder in `/tmp/mtt-<name>/`, for a
///   server or an sshd: a Unix socket path has at most 103 bytes, and the
///   temp folder of macOS has 49 of them.
///
/// `<name>` is the process id and a random part. The run holds a lock on
/// `<temp>/macterm-test-runs/<name>.lock` for its life, and the kernel releases
/// the lock when the process ends, also after a crash or a kill. The end of the
/// run removes its folders (`atexit`). The first use in each run removes the
/// folders of each run whose lock no process holds: the runs that were killed.
/// A run that is alive holds its lock, so another run never removes its
/// folders.
///
/// A run sweeps, takes its lock and makes its folders while it holds a lock
/// on `macterm-test-runs` itself, so no sweep runs between these steps of
/// another run. A lock file therefore exists, and its run holds it, before its
/// folders exist. A sweep removes the folders before the lock file. A folder
/// with no lock file is therefore never a folder of a live run.
enum TestRunFolder {
    /// The folder for files. It exists from the first use to the end of the run.
    static var url: URL {
        run.files
    }

    /// The path of `url`, with a trailing slash, as `NSTemporaryDirectory()`
    /// gives it.
    static var path: String {
        url.path + "/"
    }

    /// The short folder of the run, for sockets (an ssh control folder).
    static var short: URL {
        run.short
    }

    /// A path for a new folder, short enough for sockets. The caller makes
    /// the folder.
    static func newShortPath() -> URL {
        var number = 0
        count.mutate {
            $0 += 1
            number = $0
        }
        return run.short.appending(path: "\(number)", directoryHint: .isDirectory)
    }

    /// The temp folder of macOS, where the app keeps the files of a test run
    /// (`FileStorage.appSupportDirectory`, `Preferences.testRunSlot`). Only a
    /// test of those paths reads it. A test never makes a file in it.
    static let systemTemporaryDirectory = FileManager.default.temporaryDirectory

    /// The folder that holds the folders for files and the lock files.
    static let parent = systemTemporaryDirectory
        .appendingPathComponent("macterm-test-runs", isDirectory: true)

    /// The folder that holds the short folders.
    static let shortParent = URL(fileURLWithPath: "/tmp", isDirectory: true)
    static let shortPrefix = "mtt-"

    private struct Run {
        let files: URL
        let short: URL
        let lock: Int32
    }

    private static let count = LockedBox(0)
    private static let run: Run = start()

    private static func start() -> Run {
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let sweep = open(parent.path, O_RDONLY | O_CLOEXEC)
        guard sweep >= 0, flock(sweep, LOCK_EX) == 0 else {
            preconditionFailure("no lock on \(parent.path): errno \(errno)")
        }
        defer { close(sweep) }
        removeEndedRuns()
        let name = "\(getpid())-\(UUID().uuidString.prefix(8).lowercased())"
        let lock = open(lockPath(name), O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            preconditionFailure("no lock for the test run \(name): errno \(errno)")
        }
        let files = parent.appendingPathComponent(name, isDirectory: true)
        let short = shortParent.appendingPathComponent(shortPrefix + name, isDirectory: true)
        for folder in [files, short] {
            try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        atexit { TestRunFolder.end() }
        return Run(files: files, short: short, lock: lock)
    }

    private static func lockPath(_ name: String) -> String {
        parent.appendingPathComponent("\(name).lock").path
    }

    /// Removes the folders of this run and its lock file, and the data folder
    /// of the app in this run (`FileStorage.appSupportDirectory`, which the
    /// next run in the same slot empties at its start). The lock files of the
    /// slots (`Preferences.testRunSlot`) stay, because another run can hold
    /// one.
    private static func end() {
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: run.files)
        try? fileManager.removeItem(at: run.short)
        unlink(lockPath(run.files.lastPathComponent))
        close(run.lock)
        // Only the temporary data folder of a test run, never a real one.
        guard Preferences.isTestRun else { return }
        let data = FileStorage.appSupportDirectory()
        if data.deletingLastPathComponent().standardizedFileURL == systemTemporaryDirectory.standardizedFileURL,
           data.lastPathComponent.hasPrefix("macterm-tests-")
        {
            try? fileManager.removeItem(at: data)
        }
    }

    /// Removes the folders of each run that ended: a lock file that is not
    /// there, or whose lock this process gets. The caller holds the lock on
    /// `parent`. The name of a run has a dash,
    /// so the folders of older builds (`/tmp/mtt-<pid>`) stay.
    private static func removeEndedRuns() {
        let fileManager = FileManager.default
        var names = Set<String>()
        for file in (try? fileManager.contentsOfDirectory(atPath: parent.path)) ?? [] {
            names.insert(file.hasSuffix(".lock") ? String(file.dropLast(".lock".count)) : file)
        }
        for folder in (try? fileManager.contentsOfDirectory(atPath: shortParent.path)) ?? [] where folder.hasPrefix(shortPrefix) {
            let name = String(folder.dropFirst(shortPrefix.count))
            if name.contains("-") { names.insert(name) }
        }
        for name in names where hasEnded(name) {
            try? fileManager.removeItem(at: parent.appendingPathComponent(name, isDirectory: true))
            try? fileManager.removeItem(at: shortParent.appendingPathComponent(shortPrefix + name, isDirectory: true))
            unlink(lockPath(name))
        }
    }

    /// True when no process holds the lock of the run `name`, or its lock
    /// file is not there.
    private static func hasEnded(_ name: String) -> Bool {
        let lock = open(lockPath(name), O_RDWR | O_CLOEXEC)
        guard lock >= 0 else { return errno == ENOENT }
        defer { close(lock) }
        return flock(lock, LOCK_EX | LOCK_NB) == 0
    }
}
