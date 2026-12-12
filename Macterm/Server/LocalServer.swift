import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "LocalServer")

/// The app's way to the local `macterm _internal server` (design/001, A): it connects
/// to the server's socket, and starts the bundled server when nothing
/// answers. It replaces a server that an older app started (design/002, "The
/// update, step by step"). The server runs from its `ServerBundle`, not
/// from the app, so that an update never deletes a running session's file.
struct LocalServer {
    /// The server binary: the file of `bundle`, else `bundledExecutable`,
    /// or a test's own.
    var executable: URL
    /// The runtime directory that holds the server's and the sessions'
    /// sockets. The app gives it to the server, so the two agree.
    var directory: URL
    /// The build key of `executable` (`ServerBuilds.bundledKey`). Nil: never replace
    /// a server of the same level.
    var buildTag: String?
    /// The folder of the server's `model.json` (`MACTERM_STATE_DIR`). Nil:
    /// the server has no model (design/010 §2).
    var stateDirectory: URL?
    /// The bundle that `executable` is in (`ServerBundle`). Nil: the server
    /// starts from the app's own file.
    var bundle: ServerBundle?
    /// The server in the app (`bundledExecutable`). A server that runs from
    /// it is the app's own, from before the bundle.
    var appExecutable: URL?

    /// The server's socket in `directory` (`socket_name` in `server.zig`).
    static let socketName = ".server"
    /// The variable that names the runtime directory (`runtime.zig`).
    static let directoryVariable = "MACTERM_RUNTIME_DIR"
    /// The variable that names the model's folder (`model_ipc.zig`).
    static let stateDirectoryVariable = "MACTERM_STATE_DIR"
    /// How long `macterm _internal server` may take to listen.
    static let startTimeout: DispatchTimeInterval = .seconds(10)

    /// The bundled server: `Contents/Resources/bin/macterm`, the binary that
    /// is also the `macterm` CLI (`scripts/embed-server.sh`). Nil when setup
    /// put none in the bundle.
    static var bundledExecutable: URL? {
        Bundle.main.url(forResource: "macterm", withExtension: nil, subdirectory: "bin")
    }

    /// The bundled server, or nil when setup put none in the bundle. It
    /// starts from its `ServerBundle`, made once for each launch.
    static var bundled: LocalServer? {
        guard let executable = bundledExecutable,
              let directory = runtimeDirectory(environment: ProcessInfo.processInfo.environment)
        else { return nil }
        return LocalServer(
            executable: installedBundle?.executable ?? executable,
            directory: directory,
            buildTag: ServerBuilds.bundledKey,
            // The folder of the v1 files (design/010 §2): `model.json` is
            // next to them.
            stateDirectory: FileStorage.appSupportDirectory(),
            bundle: installedBundle,
            appExecutable: executable
        )
    }

    /// The server's bundle of this launch, or nil when the app has no
    /// server or no key, or the bundle cannot be made (the server then
    /// starts from the app's own file, and an update strands its sessions
    /// as before).
    private static let installedBundle: ServerBundle? = {
        guard let source = bundledExecutable, let key = ServerBuilds.bundledKey,
              let bundleID = Bundle.main.bundleIdentifier
        else { return nil }
        let root = ServerBundle.root(appSupport: FileStorage.appSupportDirectory(), flavor: folderName(bundleID: bundleID))
        do {
            return try ServerBundle.install(source: source, key: key, bundleID: bundleID, root: root)
        } catch {
            logger.error("cannot make the server bundle: \(EnglishErrorText.describe(error), privacy: .public)")
            return nil
        }
    }()

    /// The runtime directory as `resolveDir` in `server/src/runtime.zig`
    /// finds it on macOS, with one folder for each build flavor: `macterm`
    /// for the Release app, `macterm-debug` for the Debug app. So the Debug
    /// app and the Release app never share a server, and a Release pane's
    /// session never runs from the Debug binary (whose signature is not the
    /// app's). The app gives the directory to the server and to every
    /// `zmx _internal connect` in `MACTERM_RUNTIME_DIR`, so the server's own default
    /// never decides.
    static func runtimeDirectory(
        environment: [String: String],
        bundleID: String? = Bundle.main.bundleIdentifier
    ) -> URL? {
        func nonEmpty(_ key: String) -> String? {
            environment[key].flatMap { $0.isEmpty ? nil : $0 }
        }
        if let dir = nonEmpty(directoryVariable) { return URL(fileURLWithPath: dir, isDirectory: true) }
        let name = folderName(bundleID: bundleID)
        if let dir = nonEmpty("XDG_RUNTIME_DIR") { return URL(fileURLWithPath: dir, isDirectory: true).appending(path: name) }
        if let dir = nonEmpty("TMPDIR") { return URL(fileURLWithPath: dir, isDirectory: true).appending(path: name) }
        guard let home = nonEmpty("HOME") else { return nil }
        return URL(fileURLWithPath: home, isDirectory: true).appending(path: ".local/state/\(name)/run")
    }

    /// `macterm` for the Release bundle id, `macterm-<suffix>` for another
    /// flavor (`com.thdxg.macterm.debug` → `macterm-debug`).
    static func folderName(bundleID: String?) -> String {
        let release = "com.thdxg.macterm"
        guard let bundleID, bundleID.hasPrefix(release + "."), bundleID.count > release.count + 1 else { return "macterm" }
        let suffix = bundleID.dropFirst(release.count + 1).filter { $0.isLetter || $0.isNumber || $0 == "-" }
        return suffix.isEmpty ? "macterm" : "macterm-\(suffix)"
    }

    var socketPath: String {
        directory.appending(path: Self.socketName).path
    }

    /// A connection to the server, started or replaced first when that is
    /// needed. A server is replaced at most once for each call, so two apps
    /// never replace each other's server in a loop. Call it one at a time:
    /// two calls can both send `server.exit`.
    func connect() async throws -> ServerConnection {
        var replaced = false
        while true {
            let connection: ServerConnection
            do {
                connection = try await open()
            } catch ServerClientError.noAnswer {
                try await start()
                return try await open()
            }
            let executable: ServerExecutable = connection.serverPID.map {
                ProcessInspector.executablePath(pid: $0).map { .path($0) } ?? .gone
            } ?? .unknown
            guard !replaced, shouldReplace(connection.serverHello, executable: executable) else { return connection }
            let old = connection.serverHello
            logger.info("replacing server build \(old.build, privacy: .public) at level \(old.level, privacy: .public)")
            // The server unlinks its socket before it replies, so a start
            // after the reply finds no server.
            _ = try await connection.call(MactermProtocol.ServerExit.self, .init())
            connection.close()
            replaced = true
            try await start()
        }
    }

    /// `connect` with no replacement, blocking the calling thread: the unit
    /// tests, which run a server of their own in a folder of their own.
    func connectBlocking() throws -> ServerConnection {
        do {
            return try ServerConnection.connect(path: socketPath)
        } catch ServerClientError.noAnswer {
            try runServerCommand().get()
            return try ServerConnection.connect(path: socketPath)
        }
    }

    private func open() async throws -> ServerConnection {
        let path = socketPath
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try ServerConnection.connect(path: path) })
            }
        }
    }

    /// Where the running server's binary is.
    enum ServerExecutable: Equatable {
        case path(String)
        /// The kernel gives no path for the process. A process whose file
        /// was deleted (an update removed the old bundle) has none: measured.
        case gone
        /// The kernel did not name the server's process.
        case unknown
    }

    /// True when the server that answers is older than this app's
    /// (`ServerReplacement`), or runs from this app's own file while the app
    /// has a server bundle (it moves to the bundle). The app owns a server
    /// that runs from its own file, from a bundle that this app or a removed
    /// app made (`ServerBundle.source(ofServer:)`), or from a file that an
    /// update removed. A build of another app that runs (a Debug build next
    /// to a Release build, a Debug build of another worktree) is kept.
    func shouldReplace(_ hello: MactermProtocol.Hello, executable: ServerExecutable) -> Bool {
        var owns = false
        var moves = false
        switch executable {
        case let .path(path):
            let path = ServerBundle.canonical(path)
            let app = appExecutable.map { ServerBundle.canonical($0.path) }
            if path == ServerBundle.canonical(self.executable.path) {
                owns = true
            } else if path == app {
                owns = true
                moves = bundle != nil
            } else if let root = bundle.map({ ServerBundle.canonical($0.root.path) }), path.hasPrefix(root + "/"),
                      let source = ServerBundle.source(ofServer: path)
            {
                owns = ServerBundle.canonical(source) == app || !FileManager.default.fileExists(atPath: source)
            }
        case .gone: owns = true
        case .unknown: break
        }
        return ServerReplacement(key: buildTag, ownsServer: owns, movesServer: moves).replaces(hello)
    }

    /// The file that a start runs. The bundle is made again when a prune of
    /// another app removed it, and the app's own file is the last choice.
    private var startExecutable: URL {
        guard let bundle else { return executable }
        if bundle.isComplete {
            bundle.markUsed()
            return bundle.executable
        }
        if let appExecutable, let key = buildTag, let bundleID = Bundle.main.bundleIdentifier,
           let made = try? ServerBundle.install(source: appExecutable, key: key, bundleID: bundleID, root: bundle.root)
        {
            return made.executable
        }
        return appExecutable ?? executable
    }

    /// Runs `<executable> _internal server`. It returns when the server listens, or at
    /// once when a server answers.
    func start() async throws {
        let result = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: runServerCommand())
            }
        }
        try result.get()
    }

    private func runServerCommand() -> Result<Void, ServerClientError> {
        let process = Process()
        process.executableURL = startExecutable
        process.arguments = ["_internal", "server"]
        var environment = ProcessInfo.processInfo.environment
        environment[Self.directoryVariable] = directory.path
        environment[Self.stateDirectoryVariable] = stateDirectory?.path
        process.environment = environment
        let errors = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            return .failure(.startFailed(EnglishErrorText.describe(error)))
        }
        guard exited.wait(timeout: .now() + Self.startTimeout) == .success else {
            process.terminate()
            return .failure(.startFailed("The server did not start in time."))
        }
        guard process.terminationStatus == 0 else {
            return .failure(.startFailed(Self.availableText(errors)))
        }
        return .success(())
    }

    /// The text in the pipe now. The server's forked process can hold the
    /// pipe open for a moment, so never wait for its end.
    private static func availableText(_ pipe: Pipe) -> String {
        let fd = pipe.fileHandleForReading.fileDescriptor
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var data = [UInt8](repeating: 0, count: 4096)
        let count = read(fd, &data, data.count)
        return String(decoding: data.prefix(max(count, 0)), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
