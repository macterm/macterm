import Foundation

enum FileStorage {
    static func fileURL(filename: String) -> URL {
        appSupportDirectory().appendingPathComponent(filename)
    }

    /// The data folder of this test run, empty at its first use. The run holds
    /// the slot in its name (`Preferences.testRunSlot`), so two runs at the
    /// same time do not change each other's config files.
    private static let testRunDirectory: URL = {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-tests-data-\(Preferences.testRunSlot)", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return dir
    }()

    static func appSupportDirectory() -> URL {
        // The scripted harness (scripts/_harness.py) points this at a
        // throwaway directory so a scripted run can't read or pollute the
        // real app data. An env override is required because
        // `.applicationSupportDirectory` resolves via the user record, not
        // `$HOME` — a temp `$HOME` doesn't isolate it.
        if let benchDir = ProcessInfo.processInfo.environment["MACTERM_BENCHMARK_DATA_DIR"],
           !benchDir.isEmpty
        {
            let dir = URL(fileURLWithPath: benchDir, isDirectory: true)
            try? FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            return dir
        }
        // The unit tests run in the Debug app, and the folder of the real
        // Debug app is the developer's own data.
        if Preferences.isTestRun { return testRunDirectory }
        guard let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first
        else {
            fatalError("Application Support directory unavailable")
        }
        let dir = appSupport.appendingPathComponent(appDisplayName, isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return dir
    }
}
