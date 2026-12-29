import AppKit
import Foundation
@testable import Macterm
import Testing

/// The extensions anyone can install (`PaletteRegistry`), the store reading
/// them once installed, and Settings → Extensions' cards over both
/// (`ExtensionGalleryItem`), with GitHub served from memory.
@MainActor
struct PaletteRegistryTests {
    private static let pods = """
    name: Pods
    description: Browse a cluster's pods
    icon: shippingbox
    requires: [kubectl]
    nodes: { root: { list: ls, action: { copy: . } } }

    """
    private static let contexts = """
    name: Contexts
    description: Switch the current context
    requires: [kubectl]
    nodes: { root: { list: ls, action: { copy: . } } }

    """
    private static let fromTheFuture = """
    name: Future
    someNewKey: true
    nodes: { root: { list: ls, action: { copy: . } } }

    """
    private static let manifest = "name: Kubernetes\ndescription: Browse a cluster\nicon: helm\nauthors: [thdxg]\n"
    private static let readme = "# Kubernetes\n\nBrowse a cluster's pods.\n\nNeeds `kubectl`.\n"

    /// GitHub's tree of `extensions/`, as the API returns it.
    nonisolated private static func tree(_ files: [(path: String, mode: String)], shas: [String: String] = [:]) -> Data {
        var items: [[String: Any]] = []
        var folders = Set<String>()
        for file in files {
            let parts = file.path.split(separator: "/")
            if parts.count > 1, folders.insert(String(parts[0])).inserted {
                items.append(["path": String(parts[0]), "mode": "040000", "type": "tree", "sha": "0"])
            }
            items.append(["path": file.path, "mode": file.mode, "type": "blob", "sha": shas[file.path] ?? "0", "size": 10])
        }
        return (try? JSONSerialization.data(withJSONObject: ["sha": "0", "tree": items, "truncated": false])) ?? Data()
    }

    /// The commit that the fake repository resolves a ref to.
    nonisolated private static let commit = String(repeating: "c", count: 40)

    /// A fetch answering from `responses` by URL, counting the reads of the
    /// repository.
    private final class Server: @unchecked Sendable {
        private let lock = NSLock()
        var responses: [String: (Data, Int)] = [:]
        private var commits = 0
        private var listed: [String: [(path: String, mode: String)]] = [:]
        private var listedSHAs: [String: String] = [:]
        var reads: Int { lock.withLock { commits } }

        var fetch: PaletteRegistry.Fetch {
            { [self] url in
                lock.withLock {
                    if url.host == "api.github.com", url.path.hasSuffix("/commits") { commits += 1 }
                    if let files = listed[url.absoluteString] { return (tree(files), 200) }
                    return responses[url.absoluteString] ?? (Data(), 404)
                }
            }
        }

        /// The tree of `ref`, at its commit. Each file has the SHA in `shas`,
        /// or else that of the bytes that the server has for it.
        func serveTree(ref: String, _ files: [(path: String, mode: String)], shas: [String: String] = [:]) {
            let head = Data(#"[{"sha": "\#(PaletteRegistryTests.commit)"}]"#.utf8)
            responses[PaletteRegistry.commitURL(ref: ref).absoluteString] = (head, 200)
            listed[PaletteRegistry.treeURL(ref: PaletteRegistryTests.commit).absoluteString] = files
            listedSHAs = shas
        }

        private func tree(_ files: [(path: String, mode: String)]) -> Data {
            var shas = listedSHAs
            for file in files where shas[file.path] == nil {
                let parts = file.path.split(separator: "/", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                let url = PaletteRegistry.fileURL(ref: PaletteRegistryTests.commit, id: parts[0], path: parts[1])
                if let (data, _) = responses[url.absoluteString] { shas[file.path] = ExtensionSource.blobSHA(data) }
            }
            return PaletteRegistryTests.tree(files, shas: shas)
        }

        func serve(ref: String, id: String, _ path: String, _ text: String) {
            serve(ref: ref, id: id, path, Data(text.utf8))
        }

        func serve(ref: String, id: String, _ path: String, _ data: Data) {
            for ref in [ref, PaletteRegistryTests.commit] {
                responses[PaletteRegistry.fileURL(ref: ref, id: id, path: path).absoluteString] = (data, 200)
            }
        }
    }

    private func settle() async {
        for _ in 0 ..< 50 {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func makeStore() throws -> CustomPaletteStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macterm-registry-\(UUID().uuidString)", isDirectory: true)
        return CustomPaletteStore(configDirectoryURL: dir, hotkeys: .isolated())
    }

    /// An extension of `palettes` (file name → YAML) with a README and
    /// `manifest`.
    private static func entry(
        _ id: String,
        palettes: [String: String] = ["pods.yaml": pods],
        manifest: String = manifest,
        extra: [PaletteRegistry.File] = [],
        texts extraTexts: [String: String] = [:]
    ) -> PaletteRegistry.Entry {
        var files: [PaletteRegistry.File] = [
            .init(path: "README.md", size: 10, executable: false),
            .init(path: "extension.yaml", size: 10, executable: false),
        ]
        var texts = ["README.md": readme, "extension.yaml": manifest]
        for (name, yaml) in palettes.sorted(by: { $0.key < $1.key }) {
            files.append(.init(path: "palettes/\(name)", size: 10, executable: false))
            texts["palettes/\(name)"] = yaml
        }
        let allTexts = texts.merging(extraTexts) { _, new in new }
        // Each text file has its real Git blob SHA, as the tree reports it.
        let withSHAs = (files + extra).map { file in
            PaletteRegistry.File(
                path: file.path, size: file.size, executable: file.executable,
                sha: allTexts[file.path].map { ExtensionSource.blobSHA(Data($0.utf8)) } ?? file.sha
            )
        }
        return PaletteRegistry.Entry(id: id, commit: "main", files: withSHAs, texts: allTexts)
    }

    @Test
    func every_build_reads_the_extensions_on_main() {
        #expect(PaletteRegistry().ref == "main", "not tied to the app's version")
        #expect(PaletteRegistry.treeURL(ref: "main").absoluteString
            == "https://api.github.com/repos/macterm/macterm/git/trees/main:extensions?recursive=1")
        #expect(PaletteRegistry.fileURL(ref: "main", id: "git", path: "palettes/git.yaml").absoluteString
            == "https://raw.githubusercontent.com/macterm/macterm/main/extensions/git/palettes/git.yaml")
        #expect(PaletteRegistry.folderURL(ref: "main", id: "git").absoluteString
            == "https://github.com/macterm/macterm/tree/main/extensions/git")
    }

    @Test
    func a_tree_yields_each_folder_with_a_manifest_and_its_files() throws {
        let extensions = try PaletteRegistry.parseTree(Self.tree([
            ("README.md", "100644"),
            ("kubernetes/extension.yaml", "100644"),
            ("kubernetes/palettes/pods.yaml", "100644"),
            ("kubernetes/scripts/pods.sh", "100755"),
            ("draft/palettes/notes.yaml", "100644"),
        ]))
        #expect(extensions.map(\.id) == ["kubernetes"], "the top README and a folder without extension.yaml are no extension")
        #expect(extensions.first?.files.map(\.path) == ["extension.yaml", "palettes/pods.yaml", "scripts/pods.sh"])
        #expect(extensions.first?.files.map(\.executable) == [false, false, true])
    }

    @Test
    func an_extension_has_its_own_name_and_any_number_of_palettes() {
        let entry = Self.entry("kubernetes", palettes: ["pods.yaml": Self.pods, "contexts.yaml": Self.contexts])
        #expect(entry.name == "Kubernetes" && entry.description == "Browse a cluster" && entry.icon == "helm")
        #expect(entry.palettes.map(\.path) == ["palettes/contexts.yaml", "palettes/pods.yaml"])
        #expect(entry.palettes.compactMap { try? $0.result.get().name } == ["Contexts", "Pods"], "each palette its own name")
        #expect(entry.failure == nil)

        #expect(Self.entry("empty", palettes: [:]).failure != nil, "an extension does something")
        let broken = Self.entry("kubernetes", palettes: ["pods.yaml": Self.pods, "future.yaml": Self.fromTheFuture])
        #expect(
            broken.failure?.errorDescription?.hasPrefix("palettes/future.yaml: ") == true,
            "one palette that can't be read names itself"
        )
        #expect(Self.entry("nameless", manifest: "description: Y\n").failure != nil)
    }

    @Test
    func a_refresh_reads_every_extension_through_this_builds_validator_once_an_hour() async {
        let server = Server()
        let ref = "v1.32.0"
        server.serveTree(ref: ref, [
            ("kubernetes/README.md", "100644"),
            ("kubernetes/extension.yaml", "100644"),
            ("kubernetes/palettes/pods.yaml", "100644"),
            ("kubernetes/palettes/contexts.yaml", "100644"),
            ("kubernetes/shot.png", "100644"),
            ("future/extension.yaml", "100644"),
            ("future/palettes/future.yaml", "100644"),
        ])
        server.serve(ref: ref, id: "kubernetes", "README.md", Self.readme)
        server.serve(ref: ref, id: "kubernetes", "extension.yaml", Self.manifest)
        server.serve(ref: ref, id: "kubernetes", "palettes/pods.yaml", Self.pods)
        server.serve(ref: ref, id: "kubernetes", "palettes/contexts.yaml", Self.contexts)
        server.serve(ref: ref, id: "future", "extension.yaml", Self.manifest)
        server.serve(ref: ref, id: "future", "palettes/future.yaml", Self.fromTheFuture)
        let registry = PaletteRegistry(ref: ref, fetch: server.fetch)

        registry.refresh()
        #expect(registry.state == .loading)
        await settle()
        guard case .loaded = registry.state else {
            Issue.record("not loaded: \(registry.state)")
            return
        }
        #expect(registry.entries.map(\.id) == ["future", "kubernetes"])
        let kubernetes = registry.entries[1]
        #expect(kubernetes.name == "Kubernetes")
        #expect(kubernetes.authors == ["thdxg"])
        #expect(kubernetes.palettes.count == 2)
        #expect(kubernetes.texts["shot.png"] == nil, "images wait for the install")
        #expect(kubernetes.failure == nil)
        #expect(
            registry.entries[0].failure?.errorDescription == "palettes/future.yaml: someNewKey: no such key",
            "a newer palette says why it can't be read"
        )

        registry.refresh()
        await settle()
        #expect(server.reads == 1, "read once an hour, however often the pane opens")
    }

    @Test
    func a_failed_read_says_why_and_is_tried_again() async {
        let server = Server()
        let registry = PaletteRegistry(ref: "main", fetch: server.fetch)
        registry.refresh()
        await settle()
        #expect(registry.state == .failed("Macterm's repository has no extensions at main."))
        #expect(registry.entries.isEmpty)
        registry.refresh()
        await settle()
        #expect(server.reads == 2, "a failure isn't kept for the hour")
    }

    @Test
    func installing_copies_the_folder_in_and_its_palettes_join_the_store() async throws {
        let store = try makeStore()
        let server = Server()
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        server.serve(ref: "main", id: "kubernetes", "shot.png", png)
        let registry = PaletteRegistry(ref: "main", fetch: server.fetch)
        let entry = Self.entry(
            "kubernetes",
            palettes: ["pods.yaml": Self.pods, "contexts.yaml": Self.contexts],
            extra: [
                .init(path: "scripts/pods.sh", size: 10, executable: true),
                .init(path: "shot.png", size: 4, executable: false, sha: ExtensionSource.blobSHA(png)),
            ],
            texts: ["scripts/pods.sh": "#!/bin/sh\nkubectl get pods\n"]
        )

        let folder = try await registry.install(entry, into: store)
        #expect(folder == store.extensionsURL.appendingPathComponent("kubernetes", isDirectory: true))
        #expect(try String(contentsOf: folder.appendingPathComponent("palettes/pods.yaml"), encoding: .utf8) == Self.pods)
        #expect(try Data(contentsOf: folder.appendingPathComponent("shot.png")) == png, "images are fetched at install")
        let mode = try FileManager.default
            .attributesOfItem(atPath: folder.appendingPathComponent("scripts/pods.sh").path)[.posixPermissions] as? Int
        #expect(mode == 0o755, "a script stays executable")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: store.extensionsURL.path)
        #expect(leftovers == ["kubernetes"], "nothing staged is left behind")

        let installed = store.installedExtension(id: "kubernetes")
        #expect(installed?.name == "Kubernetes")
        #expect(installed?.authors == ["thdxg"])
        #expect(installed?.problem == nil)
        #expect(installed?.paletteIDs == ["kubernetes/contexts", "kubernetes/pods"], "every palette, under the extension's id")
        #expect(installed?.features == ["Contexts palette", "Pods palette"], "each palette is a feature of the extension")
        #expect(installed?.uninstallMessage == "Contexts palette and Pods palette will be deleted.", "the prompt names each feature")
        let pods = store.entry(id: "kubernetes/pods")
        #expect(pods?.palette?.name == "Pods", "installed at once")
        #expect(pods?.extensionID == "kubernetes")
        #expect(pods?.extensionDirectory?.standardizedFileURL == folder.standardizedFileURL, "its commands get MACTERM_EXTENSION_DIR")

        await #expect(throws: PaletteRegistry.InstallError.alreadyInstalled("kubernetes")) {
            try await registry.install(entry, into: store)
        }
        await #expect(throws: PaletteRegistry.InstallError.self, "an extension this build can't read isn't installed") {
            try await registry.install(Self.entry("future", palettes: ["future.yaml": Self.fromTheFuture]), into: store)
        }
        #expect(!FileManager.default.fileExists(atPath: store.extensionsURL.appendingPathComponent("future").path))
    }

    @Test
    func a_failed_download_installs_nothing() async throws {
        let store = try makeStore()
        let registry = PaletteRegistry(ref: "main", fetch: Server().fetch)
        let entry = Self.entry("kubernetes", extra: [.init(path: "shot.png", size: 4, executable: false)])
        await #expect(throws: PaletteRegistry.RegistryError.self) {
            try await registry.install(entry, into: store)
        }
        #expect(store.installedExtension(id: "kubernetes") == nil)
        #expect(!FileManager.default.fileExists(atPath: store.extensionsURL.appendingPathComponent("kubernetes").path))
    }

    @Test
    func palettes_come_only_from_extensions() throws {
        let store = try makeStore()
        let config = store.extensionsURL.deletingLastPathComponent()
        let folder = store.extensionsURL.appendingPathComponent("git", isDirectory: true)
        let oldFolder = config.appendingPathComponent("palettes", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("palettes"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: oldFolder, withIntermediateDirectories: true)
        try "name: Git\ndescription: Branches\n".write(
            to: folder.appendingPathComponent("extension.yaml"),
            atomically: true,
            encoding: .utf8
        )
        try Self.pods.write(to: folder.appendingPathComponent("palettes/git.yaml"), atomically: true, encoding: .utf8)
        try Self.pods.write(to: oldFolder.appendingPathComponent("notes.yaml"), atomically: true, encoding: .utf8)
        store.reload()
        #expect(store.entries.map(\.id) == ["git/git"], "a file in the old palettes folder is not read")
        #expect(store.installedExtension(id: "git")?.problem == nil, "an extension of your own needs no authors")
    }

    @Test
    func a_broken_installed_extension_says_what_is_wrong() throws {
        let store = try makeStore()
        let folder = store.extensionsURL.appendingPathComponent("odd", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("palettes"), withIntermediateDirectories: true)
        try "name: Odd\n".write(to: folder.appendingPathComponent("extension.yaml"), atomically: true, encoding: .utf8)
        store.reload()
        #expect(store.installedExtension(id: "odd")?.problem != nil, "a manifest without its fields")

        try Self.manifest.write(to: folder.appendingPathComponent("extension.yaml"), atomically: true, encoding: .utf8)
        try Self.fromTheFuture.write(to: folder.appendingPathComponent("palettes/future.yaml"), atomically: true, encoding: .utf8)
        store.reload()
        #expect(store.installedExtension(id: "odd")?.problem?.hasPrefix("palettes/future.yaml: ") == true)
        #expect(store.entry(id: "odd/future")?.failure != nil, "and the palette keeps its row with the error, like a file's")
    }

    @Test
    func a_manifest_takes_cards_and_checks_each_one() throws {
        let manifest = try ExtensionManifest.parse(yaml: """
        name: Git
        description: D
        cards:
          - { name: Worktrees, palette: worktrees, node: list, every: 2m }
          - { name: Branches, palette: branches }
        """)
        #expect(manifest.cards.map(\.name) == ["Worktrees", "Branches"])
        #expect(manifest.cards[0].node == "list" && manifest.cards[1].node == nil)
        #expect(manifest.cards[0].interval == 120)
        #expect(manifest.cards[1].interval == ExtensionManifest.Card.defaultInterval)
        #expect(try ExtensionManifest.parse(yaml: "name: K\ndescription: D").cards.isEmpty, "cards are optional")

        func message(_ card: String) -> String? {
            do {
                _ = try ExtensionManifest.parse(yaml: "name: K\ndescription: D\ncards:\n  - \(card)\n")
                return nil
            } catch {
                return (error as? CustomPaletteError)?.errorDescription
            }
        }
        #expect(message("{ name: W, palette: p, every: 15s }") == nil, "15s is the shortest")
        #expect(message("{ name: W, palette: p, every: 5s }") == "extension.yaml: cards[0]: every: 5s is shorter than 15s")
        #expect(message("{ name: W, palette: p, every: 60 }") == "extension.yaml: cards[0]: every: 60 is not a time such as 60s or 5m")
        #expect(message("{ name: W, palette: p, layout: grid }") == "extension.yaml: cards[0]: layout: no such key")
        #expect(message("{ name: ' ', palette: p }") == "extension.yaml: cards[0]: name: is empty")
        #expect(message("{ name: W }") != nil, "a card names its palette")
        #expect(message("{ name: W, palette: p, place: screen, size: small }") == nil)
        #expect(message("{ name: W, palette: p, place: insights, size: large }") == nil)
        #expect(message("{ name: W, palette: p, place: sidebar }") == "extension.yaml: cards[0]: place: must be screen or insights")
        #expect(message("{ name: W, palette: p, size: huge }") == "extension.yaml: cards[0]: size: must be small, medium or large")
        #expect(message("{ name: W, palette: p, sizes: [medium, large] }") == nil)
        for sizes in ["[]", "[small, huge]", "[wide]"] {
            #expect(message("{ name: W, palette: p, size: small, sizes: \(sizes) }")
                == "extension.yaml: cards[0]: sizes: must be one or more of small, medium and large")
        }
        #expect(message("{ name: W, palette: p, size: large, sizes: [small, medium] }")
            == "extension.yaml: cards[0]: size: large is not in sizes:")
        #expect(message("{ name: W, palette: p, sizes: [small] }") == "extension.yaml: cards[0]: size: medium is not in sizes:")
        #expect(message("{ name: W, palette: p, template: stats }") == nil)
        #expect(message("{ name: W, palette: p, template: list }") == nil)
        #expect(message("{ name: W, palette: p, template: gauge }") == "extension.yaml: cards[0]: template: must be list or stats")
        #expect(
            message("{ name: W, palette: p }\n  - { name: W, palette: q }")
                == "extension.yaml: cards[1]: name: W is also the name of cards[0]",
            "the name is part of the card's id"
        )
        #expect(message("{ name: W, palette: p, at: { small: { node: n, template: stats }, large: {} } }") == nil)
        #expect(message("{ name: W, palette: p, at: { wide: { node: n } } }")
            == "extension.yaml: cards[0]: at: wide: must be small, medium or large")
        #expect(message("{ name: W, palette: p, at: { small: { template: gauge } } }")
            == "extension.yaml: cards[0]: at: small: template: must be list or stats")
        #expect(message("{ name: W, palette: p, at: { small: { every: 60s } } }")
            == "extension.yaml: cards[0]: at: small: every: no such key")
        #expect(message("{ name: W, palette: p, replaces: [{ card: k/Old }, { card: macterm/git, size: small }] }") == nil)
        #expect(message("{ name: W, palette: p, replaces: [{ card: Old }] }")
            == "extension.yaml: cards[0]: replaces[0]: card: Old is not <extension id>/<name>")
        #expect(message("{ name: W, palette: p, replaces: [{ card: k/Old, size: wide }] }")
            == "extension.yaml: cards[0]: replaces[0]: size: must be small, medium or large")
        #expect(message("{ name: W, palette: p, replaces: [{ card: k/Old, place: screen }] }")
            == "extension.yaml: cards[0]: replaces[0]: place: no such key")
        let placed = try ExtensionManifest
            .parse(yaml: "name: K\ndescription: D\ncards:\n  - { name: W, palette: p, place: insights, size: small }\n")
        #expect(placed.cards[0].places == [.insights] && placed.cards[0].cardSize == .small)
        #expect(manifest.cards[0].places == [.screen, .insights] && manifest.cards[0].cardSize == .medium, "both places, medium")
        #expect(manifest.cards[0].cardTemplate == .list, "a list when absent")
        let stats = try ExtensionManifest.parse(yaml: "name: K\ndescription: D\ncards:\n  - { name: W, palette: p, template: stats }\n")
        #expect(stats.cards[0].cardTemplate == .stats)

        // The old name has no alias: no release had it (issue 0886).
        #expect(throws: CustomPaletteError.self) {
            try ExtensionManifest.parse(yaml: "name: K\ndescription: D\nwidgets:\n  - { name: W, palette: p }\n")
        }
    }

    @Test
    func a_card_names_a_listing_node_of_its_extension() throws {
        let yaml = """
        name: W
        root: menu
        nodes:
          menu: { items: [{ title: All, enter: all }] }
          all: { list: ls, action: { copy: . } }
          counts: { list: ls, title: .label, detail: .count, action: { copy: .count } }
        """
        let worktrees = try CustomPalette(file: CustomPaletteFile.parse(yaml: yaml), id: "git/worktrees")
        let palettes = ["worktrees": worktrees]
        func problem(_ card: String) throws -> String? {
            try ExtensionManifest.parse(yaml: "name: K\ndescription: D\ncards:\n  - \(card)\n").cardProblem(palettes: palettes)
        }
        #expect(try problem("{ name: W, palette: worktrees, node: all }") == nil)
        #expect(try problem("{ name: W, palette: worktree }") == "extension.yaml: cards[0]: no palette \"worktree\" in this extension")
        #expect(try problem("{ name: W, palette: worktrees, node: some }")
            == "extension.yaml: cards[0]: node \"some\" is not in palette \"worktrees\"")
        #expect(
            try problem("{ name: W, palette: worktrees }") == "extension.yaml: cards[0]: node \"menu\" has no list:",
            "the root is the node when none is named, and written items alone are not a card"
        )
        #expect(try problem("{ name: W, palette: worktrees, node: counts, template: stats }") == nil)
        #expect(
            try problem("{ name: W, palette: worktrees, node: all, template: stats }")
                == "extension.yaml: cards[0]: node \"all\" has no detail: for the number of a stat",
            "a stat's number is the row's detail:, never a count of rows"
        )
        #expect(try problem("{ name: W, palette: worktrees, node: all, at: { small: { node: counts, template: stats } } }") == nil)
        #expect(try problem("{ name: W, palette: worktrees, node: all, at: { small: { node: some } } }")
            == "extension.yaml: cards[0]: at: small: node \"some\" is not in palette \"worktrees\"")
        #expect(
            try problem("{ name: W, palette: worktrees, node: all, at: { small: { template: stats } } }")
                == "extension.yaml: cards[0]: at: small: node \"all\" has no detail: for the number of a stat",
            "a size with no node: has the node of the card"
        )
    }

    @Test
    func a_card_problem_is_the_problem_of_the_extension() throws {
        let store = try makeStore()
        let folder = store.extensionsURL.appendingPathComponent("kubernetes", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("palettes"), withIntermediateDirectories: true)
        try Self.pods.write(to: folder.appendingPathComponent("palettes/pods.yaml"), atomically: true, encoding: .utf8)
        try (Self.manifest + "cards: [{ name: Pods, palette: pod }]\n")
            .write(to: folder.appendingPathComponent("extension.yaml"), atomically: true, encoding: .utf8)
        store.reload()
        #expect(store.installedExtension(id: "kubernetes")?.problem == "extension.yaml: cards[0]: no palette \"pod\" in this extension")
        try (Self.manifest + "cards: [{ name: Pods, palette: pods }]\n")
            .write(to: folder.appendingPathComponent("extension.yaml"), atomically: true, encoding: .utf8)
        store.reload()
        #expect(store.installedExtension(id: "kubernetes")?.problem == nil)

        let broken = Self.entry("kubernetes", manifest: Self.manifest + "cards: [{ name: Pods, palette: pod }]\n")
        #expect(
            broken.failure == .invalid("extension.yaml: cards[0]: no palette \"pod\" in this extension"),
            "and it cannot be installed"
        )
        #expect(Self.entry("kubernetes", manifest: Self.manifest + "cards: [{ name: Pods, palette: pods }]\n").failure == nil)
    }

    @Test
    func a_manifest_names_the_extension_and_its_authors() throws {
        let manifest = try ExtensionManifest.parse(yaml: "name: K\ndescription: D\nauthors: [thdxg, some-one]")
        #expect(manifest.authors == ["thdxg", "some-one"] && manifest.icon == nil)
        #expect(try ExtensionManifest.parse(yaml: "name: K\ndescription: D").authors.isEmpty, "authors are optional")
        for bad in [
            "description: D\nauthors: [a]",
            "name: K\nauthors: [a]",
            "name: K\ndescription: D\nauthors: [-bad]",
            "name: K\ndescription: D\nauthors: [a]\nversion: 2",
        ] {
            #expect(throws: CustomPaletteError.self, "\(bad)") { try ExtensionManifest.parse(yaml: bad) }
        }
        #expect(MactermExtension.summary(readme: Self.readme) == "Browse a cluster's pods.")
        #expect(MactermExtension.isID("claude-code"))
        #expect(!MactermExtension.isID("Claude_Code"))
        #expect(MactermExtension.isPalette("palettes/pods.yaml") && MactermExtension.isPalette("palettes/pods.yml"))
        #expect(!MactermExtension.isPalette("palettes/old/pods.yaml") && !MactermExtension.isPalette("pods.yaml"))
        #expect(MactermExtension.paletteID(extensionID: "kubernetes", path: "palettes/pods.yaml") == "kubernetes/pods")
    }

    @Test
    func a_screenshot_frames_the_palette_the_same_way_and_stays_on_screen() {
        let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let palette = CGRect(x: 614, y: 500, width: 500, height: 420)
        let rect = MactermExtension.screenshotRect(around: palette, in: screen)
        #expect(rect.size == MactermExtension.screenshotPointSize)
        #expect(rect.midX == palette.midX, "centred across")
        #expect(rect.maxY == palette.maxY + MactermExtension.screenshotTopMargin, "the same room above every time")

        let nearTheCorner = CGRect(x: 1200, y: 690, width: 500, height: 420)
        let moved = MactermExtension.screenshotRect(around: nearTheCorner, in: screen)
        #expect(moved.maxY == screen.maxY && moved.maxX == screen.maxX, "kept on the screen")
    }

    @Test
    func a_screenshot_is_a_png_of_the_size_in_the_folder() throws {
        var header: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13]
        header += Array("IHDR".utf8) + [0, 0, 0x06, 0x40, 0, 0, 0x03, 0xE8]
        let size = MactermExtension.pngSize(Data(header))
        #expect(size?.width == 1600 && size?.height == 1000)
        #expect(MactermExtension.pngSize(Data("not a png at all, not at all".utf8)) == nil)
        #expect(MactermExtension.isScreenshot("screenshots/pods.png"))
        #expect(!MactermExtension.isScreenshot("pods.png"), "only in the folder")
        #expect(!MactermExtension.isScreenshot("screenshots/pods.jpg"), "only PNG")
        #expect(!MactermExtension.isScreenshot("screenshots/old/pods.png"), "not nested")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("macterm-shots-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(MactermExtension.nextScreenshotName(in: folder) == "screenshot-1.png")
        try Data().write(to: folder.appendingPathComponent("screenshot-1.png"))
        #expect(MactermExtension.nextScreenshotName(in: folder) == "screenshot-2.png")
    }

    /// One list of extensions by name — installed and not, an installed
    /// one listed once, the built-in screens not at all —
    /// ranked by the search when there is one.
    @Test
    func the_gallery_is_one_list_of_extensions_installed_or_not() async throws {
        let store = try makeStore()
        let registry = [
            Self.entry("kubernetes"),
            Self.entry("docker", manifest: "name: Docker\ndescription: Containers\nauthors: [thdxg]\n"),
        ]
        _ = try await PaletteRegistry(ref: "main", fetch: Server().fetch).install(registry[0], into: store)

        let all = ExtensionGalleryItem.items(installed: store.extensions, registry: registry, query: "")
        #expect(all.map(\.title) == ["Kubernetes", "Docker"], "Kubernetes once, no built-ins")
        #expect(all.map(\.isInstalled) == [true, false])
        guard case let .installed(_, fromRegistry) = all[0] else {
            Issue.record("Kubernetes isn't installed")
            return
        }
        #expect(fromRegistry?.id == "kubernetes", "an installed extension knows its repository entry")
        #expect(all[0].summary == "Browse a cluster", "the extension's own description, not a palette's")

        let found = ExtensionGalleryItem.items(installed: store.extensions, registry: registry, query: "cont")
        #expect(found.map(\.title) == ["Docker"])

        let zebra = Self.entry("zebra", manifest: "name: Abacus\ndescription: Count\nauthors: [thdxg]\n")
        let withAbacus = registry + [zebra]
        #expect(
            ExtensionGalleryItem.items(installed: store.extensions, registry: withAbacus, query: "").map(\.title)
                == ["Kubernetes", "Abacus", "Docker"],
            "installed first, then the rest, each by name"
        )
        #expect(ExtensionGalleryItem.items(installed: store.extensions, registry: withAbacus, query: "", filter: .installed).map(\.title)
            == ["Kubernetes"])
        #expect(ExtensionGalleryItem.items(installed: store.extensions, registry: withAbacus, query: "", filter: .notInstalled).map(\.title)
            == ["Abacus", "Docker"])
    }

    @Test
    func uninstalling_moves_the_extension_to_the_trash() async throws {
        let store = try makeStore()
        let registry = PaletteRegistry(ref: "main", fetch: Server().fetch)
        let folder = try await registry.install(Self.entry("kubernetes"), into: store)

        #expect(store.installedExtension(id: "kubernetes")?.uninstallMessage == "Pods palette will be deleted.")
        let deletes = CustomPaletteStore.InstalledExtension.deletionMessage
        #expect(deletes(["A palette", "B palette", "C palette"]) == "A palette, B palette, and 1 more feature will be deleted.")
        #expect(deletes(["A", "B", "C", "D"]) == "A, B, and 2 more features will be deleted.")
        try store.uninstall(extensionID: "kubernetes")
        #expect(store.installedExtension(id: "kubernetes") == nil)
        #expect(store.entry(id: "kubernetes/pods") == nil, "its palettes go with it")
        #expect(!FileManager.default.fileExists(atPath: folder.path), "the whole folder")
    }

    /// A blank PNG of `side` × `side` pixels.
    static func png(side: Int) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )
        return rep?.representation(using: .png, properties: [:]) ?? Data()
    }

    @Test
    func an_icon_is_a_symbol_or_a_png_of_one_size_in_the_extension_folder() throws {
        let icon = Self.png(side: MactermExtension.iconPixelSize)
        let files = ["icon.png": icon, "small.png": Self.png(side: 64), "fake.png": Data("not a png".utf8)]
        let resolve = { (name: String?) in
            MactermExtension.icon(of: ExtensionManifest(name: "X", description: "Y", icon: name)) { files[$0] }
        }
        #expect(resolve(nil) == (.symbol(MactermExtension.defaultIcon), nil))
        #expect(resolve("cube.box") == (.symbol("cube.box"), nil), "a symbol name, dots and all")
        #expect(
            resolve("cube.boxx") == (.symbol(MactermExtension.defaultIcon), "icon: cube.boxx is not an SF Symbol on this Mac"),
            "a name with no symbol would draw an empty icon"
        )
        #expect(resolve("icon.png") == (.image(icon), nil))
        #expect(resolve("small.png") == (.symbol(MactermExtension.defaultIcon), "icon: small.png is not a PNG of 128×128 pixels"))
        #expect(resolve("fake.png").problem == "icon: fake.png is not a PNG of 128×128 pixels")
        #expect(resolve("gone.png") == (.symbol(MactermExtension.defaultIcon), "icon: no file gone.png"))

        let parse = { (icon: String) in try ExtensionManifest.parse(yaml: "name: X\ndescription: Y\nicon: \(icon)\n") }
        #expect(try parse("assets/icon.png").icon == "assets/icon.png")
        for outside in ["../icon.png", "/tmp/icon.png", "assets//icon.png", "./icon.png"] {
            #expect(throws: CustomPaletteError.invalid("extension.yaml: icon: \(outside) is not a path inside the extension folder")) {
                try parse(outside)
            }
        }
    }

    @Test
    func an_icon_file_shows_on_the_card_before_install_and_on_every_palette_after() async throws {
        let icon = Self.png(side: MactermExtension.iconPixelSize)
        let manifest = "name: Kubernetes\ndescription: Browse a cluster\nicon: icon.png\nauthors: [thdxg]\n"
        let server = Server()
        server.serveTree(ref: "main", [
            ("kubernetes/README.md", "100644"),
            ("kubernetes/extension.yaml", "100644"),
            ("kubernetes/icon.png", "100644"),
            ("kubernetes/palettes/pods.yaml", "100644"),
            ("missing/README.md", "100644"),
            ("missing/extension.yaml", "100644"),
            ("missing/palettes/pods.yaml", "100644"),
        ])
        for id in ["kubernetes", "missing"] {
            server.serve(ref: "main", id: id, "README.md", Self.readme)
            server.serve(ref: "main", id: id, "extension.yaml", manifest)
            server.serve(ref: "main", id: id, "palettes/pods.yaml", Self.pods)
        }
        server.serve(ref: "main", id: "kubernetes", "icon.png", icon)
        let registry = PaletteRegistry(ref: "main", fetch: server.fetch)
        registry.refresh()
        await settle()
        let kubernetes = try #require(registry.entries.first { $0.id == "kubernetes" })
        #expect(kubernetes.icon == .image(icon), "read with the text, so the card shows it")
        #expect(kubernetes.failure == nil)
        let missing = try #require(registry.entries.first { $0.id == "missing" })
        #expect(missing.failure?.errorDescription == "extension.yaml: icon: no file icon.png", "it can't be installed")

        let store = try makeStore()
        server.responses.removeAll()
        let folder = try await registry.install(kubernetes, into: store)
        #expect(try Data(contentsOf: folder.appendingPathComponent("icon.png")) == icon, "installed from what the card showed")
        #expect(store.installedExtension(id: "kubernetes")?.icon == .image(icon))
        #expect(store.entry(id: "kubernetes/pods")?.pill.icon == .image(icon), "its palettes show it")

        // A new icon file is seen on the next open of the palette, as a
        // palette edit is. One of the wrong size gives the default and says why.
        try Self.png(side: 64).write(to: folder.appendingPathComponent("icon.png"))
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(60)],
            ofItemAtPath: folder.appendingPathComponent("icon.png").path
        )
        store.reloadIfChanged()
        #expect(store.entry(id: "kubernetes/pods")?.pill.icon == .symbol(MactermExtension.defaultIcon))
        #expect(store.installedExtension(id: "kubernetes")?.problem == "extension.yaml: icon: icon.png is not a PNG of 128×128 pixels")
    }

    @Test
    func a_blob_sha_is_the_one_git_reports_and_hidden_files_are_not_part_of_an_extension() throws {
        // `printf 'hello\n' | git hash-object --stdin`
        #expect(ExtensionSource.blobSHA(Data("hello\n".utf8)) == "ce013625030ba8dba906f756967f9e9ca394464a")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("macterm-source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("palettes"), withIntermediateDirectories: true)
        try "hello\n".write(to: folder.appendingPathComponent("palettes/a.yaml"), atomically: true, encoding: .utf8)
        try "x".write(to: folder.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)
        try "{}".write(to: folder.appendingPathComponent(MactermExtension.sourceName), atomically: true, encoding: .utf8)
        #expect(ExtensionSource.files(in: folder) == ["palettes/a.yaml": "ce013625030ba8dba906f756967f9e9ca394464a"])
    }

    @Test
    func install_records_the_source_and_an_edit_marks_the_copy_as_changed() async throws {
        let store = try makeStore()
        let registry = PaletteRegistry(ref: "main", fetch: Server().fetch)
        let entry = Self.entry("kubernetes")
        let folder = try await registry.install(entry, into: store)

        let installed = try #require(store.installedExtension(id: "kubernetes"))
        #expect(installed.source == ExtensionSource(repository: "macterm/macterm", ref: "main", files: entry.shas))
        #expect(installed.files == entry.shas, "what Install wrote is what the tree reported")
        #expect(!installed.isModified)
        #expect(ExtensionGalleryItem.installed(installed, registry: entry).update == nil, "the same as the repository")

        // An edit to any file, not only a palette, is seen on the next reload.
        try "# Mine\n\nMy notes.\n".write(to: folder.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(60)],
            ofItemAtPath: folder.appendingPathComponent("README.md").path
        )
        store.reloadIfChanged()
        #expect(store.installedExtension(id: "kubernetes")?.isModified == true)
    }

    @Test
    func the_card_offers_an_update_only_where_the_repository_changed_and_asks_before_it_replaces_changes() async throws {
        let store = try makeStore()
        let registry = PaletteRegistry(ref: "main", fetch: Server().fetch)
        let original = Self.entry("kubernetes")
        let folder = try await registry.install(original, into: store)
        let newer = Self.entry("kubernetes", palettes: ["pods.yaml": Self.pods, "contexts.yaml": Self.contexts])
        let card = { (entry: PaletteRegistry.Entry) in
            try ExtensionGalleryItem.installed(#require(store.installedExtension(id: "kubernetes")), registry: entry).update
        }

        #expect(try card(newer) == .available(newer), "an untouched copy updates at once")

        let readme = folder.appendingPathComponent("README.md")
        try "# Mine\n\nMy notes.\n".write(to: readme, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: readme.path)
        store.reloadIfChanged()
        #expect(try card(original) == nil, "a changed copy is the user's while the repository keeps its version")
        #expect(try card(newer) == .replacesChanges(newer), "an update replaces the changes, so it asks")

        // A copy with no record (installed before records, or by hand) can't
        // say whether it was changed, so an update asks too.
        try FileManager.default.removeItem(at: folder.appendingPathComponent(MactermExtension.sourceName))
        store.reload()
        #expect(try card(newer) == .replacesChanges(newer))
        #expect(ExtensionGalleryItem.available(newer).update == nil, "not installed: Install, not Update")
    }

    @Test
    func update_replaces_the_copy_and_moves_the_old_one_to_the_trash() async throws {
        let store = try makeStore()
        let registry = PaletteRegistry(ref: "main", fetch: Server().fetch)
        let folder = try await registry.install(Self.entry("kubernetes"), into: store)
        try "mine".write(to: folder.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        store.reload()
        let newer = Self.entry("kubernetes", palettes: ["pods.yaml": Self.pods, "contexts.yaml": Self.contexts])

        try await registry.update(newer, into: store)
        let installed = try #require(store.installedExtension(id: "kubernetes"))
        #expect(installed.paletteIDs == ["kubernetes/contexts", "kubernetes/pods"], "the new version, at once")
        #expect(installed.source?.files == newer.shas)
        #expect(!installed.isModified)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("notes.txt").path), "the old copy is in the Trash")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: store.extensionsURL.path)
        #expect(leftovers == ["kubernetes"], "nothing staged is left behind")

        await #expect(throws: PaletteRegistry.InstallError.notInstalled("docker")) {
            try await registry.update(Self.entry("docker"), into: store)
        }
    }

    @Test
    func a_copy_without_a_record_is_adopted_only_when_it_matches_the_repository() async throws {
        let store = try makeStore()
        let entry = Self.entry("kubernetes")
        let folder = try await PaletteRegistry(ref: "main", fetch: Server().fetch).install(entry, into: store)
        try FileManager.default.removeItem(at: folder.appendingPathComponent(MactermExtension.sourceName))
        store.reload()

        // A registry whose tree reports `readme` as the README of the extension.
        let registry = { (readme: String) async -> PaletteRegistry in
            let server = Server()
            var texts = entry.texts
            texts["README.md"] = readme
            server.serveTree(ref: "main", texts.keys.map { ("kubernetes/\($0)", "100644") })
            for (path, text) in texts {
                server.serve(ref: "main", id: "kubernetes", path, text)
            }
            let registry = PaletteRegistry(ref: "main", fetch: server.fetch)
            registry.refresh()
            await self.settle()
            return registry
        }

        await registry("# Kubernetes\n\nSomething newer.\n").adoptUnrecordedInstalls(in: store)
        #expect(store.installedExtension(id: "kubernetes")?.source == nil, "a copy that differs may hold changes: no record")

        await registry(Self.readme).adoptUnrecordedInstalls(in: store)
        let adopted = try #require(store.installedExtension(id: "kubernetes"))
        #expect(adopted.source?.files == entry.shas, "the same files: it came from the repository")
        #expect(!adopted.isModified)
    }

    @Test
    func the_tree_and_the_files_are_read_at_one_commit() async {
        let server = Server()
        let entry = Self.entry("kubernetes")
        for (path, text) in entry.texts {
            server.serve(ref: "main", id: "kubernetes", path, text)
        }
        // The branch path answers from a cache: an old README.
        server.responses[PaletteRegistry.fileURL(ref: "main", id: "kubernetes", path: "README.md").absoluteString]
            = (Data("# Old\n".utf8), 200)
        server.serveTree(ref: "main", entry.texts.keys.map { ("kubernetes/\($0)", "100644") })
        let registry = PaletteRegistry(ref: "main", fetch: server.fetch)
        await registry.refreshAndWait()
        #expect(registry.entries.first?.commit == Self.commit)
        #expect(registry.entries.first?.readme == Self.readme)
    }

    @Test
    func a_file_that_is_not_the_one_in_the_tree_fails_the_read_and_a_later_read_succeeds() async {
        let server = Server()
        let entry = Self.entry("kubernetes")
        for (path, text) in entry.texts {
            server.serve(ref: "main", id: "kubernetes", path, text)
        }
        server.serveTree(
            ref: "main",
            entry.texts.keys.map { ("kubernetes/\($0)", "100644") },
            shas: ["kubernetes/README.md": ExtensionSource.blobSHA(Data("# Newer\n".utf8))]
        )
        let registry = PaletteRegistry(ref: "main", fetch: server.fetch)
        await registry.refreshAndWait()
        #expect(registry.state == .failed("A file from GitHub does not match the repository. Try again later."))
        #expect(registry.entries.isEmpty)

        server.serve(ref: "main", id: "kubernetes", "README.md", "# Newer\n")
        await registry.refreshAndWait()
        #expect(registry.entries.first?.readme == "# Newer\n")
    }

    @Test
    func a_stale_file_installs_nothing_and_leaves_the_old_copy_whole() async throws {
        let store = try makeStore()
        let server = Server()
        let registry = PaletteRegistry(ref: "main", fetch: server.fetch)
        let new = Data("new".utf8)
        let entry = Self.entry("kubernetes", extra: [
            .init(path: "shot.png", size: 3, executable: false, sha: ExtensionSource.blobSHA(new)),
        ])
        server.serve(ref: "main", id: "kubernetes", "shot.png", Data("old".utf8))

        await #expect(throws: PaletteRegistry.MismatchError.self) {
            try await registry.install(entry, into: store)
        }
        #expect(!FileManager.default.fileExists(atPath: store.extensionsURL.appendingPathComponent("kubernetes").path))

        let folder = try await registry.install(Self.entry("kubernetes"), into: store)
        let before = ExtensionSource.files(in: folder)
        let record = ExtensionSource.read(in: folder)
        await #expect(throws: PaletteRegistry.MismatchError.self) {
            try await registry.update(entry, into: store)
        }
        #expect(ExtensionSource.files(in: folder) == before)
        #expect(ExtensionSource.read(in: folder) == record)

        server.serve(ref: "main", id: "kubernetes", "shot.png", new)
        try await registry.update(entry, into: store)
        #expect(store.installedExtension(id: "kubernetes")?.files == entry.shas)
    }

    @Test
    func install_reads_the_other_files_at_the_commit_of_the_entry() async throws {
        let store = try makeStore()
        let server = Server()
        let png = Data("png".utf8)
        let listed = Self.entry("kubernetes", extra: [
            .init(path: "shot.png", size: 3, executable: false, sha: ExtensionSource.blobSHA(png)),
        ])
        let entry = PaletteRegistry.Entry(id: listed.id, commit: Self.commit, files: listed.files, texts: listed.texts)
        // Only the commit has the file.
        server.responses[PaletteRegistry.fileURL(ref: Self.commit, id: "kubernetes", path: "shot.png").absoluteString] = (png, 200)
        let folder = try await PaletteRegistry(ref: "main", fetch: server.fetch).install(entry, into: store)
        #expect(try Data(contentsOf: folder.appendingPathComponent("shot.png")) == png)
    }

    @Test
    func a_copy_that_was_edited_after_the_store_read_it_is_not_adopted() async throws {
        let store = try makeStore()
        let entry = Self.entry("kubernetes")
        let folder = try await PaletteRegistry(ref: "main", fetch: Server().fetch).install(entry, into: store)
        try FileManager.default.removeItem(at: folder.appendingPathComponent(MactermExtension.sourceName))
        store.reload()
        let registry = PaletteRegistry(ref: "main", fetch: Self.serving([entry]).fetch)
        await registry.refreshAndWait()

        try "# Mine\n".write(to: folder.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        registry.adoptUnrecordedInstalls(in: store)
        #expect(ExtensionSource.read(in: folder) == nil)
    }

    @Test
    func a_folder_that_the_user_moves_in_stays() async throws {
        let store = try makeStore()
        // Made before the install, so its file is older than the record.
        let mine = store.extensionsURL.deletingLastPathComponent().appendingPathComponent("mine", isDirectory: true)
        try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
        try "mine".write(to: mine.appendingPathComponent("pods.yaml"), atomically: true, encoding: .utf8)
        let (folder, _) = try await brokenCopy(in: store)
        let palettes = folder.appendingPathComponent("palettes")
        try FileManager.default.removeItem(at: palettes)
        try FileManager.default.moveItem(at: mine, to: palettes)
        store.reload()
        #expect(store.installedExtension(id: "kubernetes")?.isModified == true)
    }

    /// The copy that the old read left: the old README, with the record of
    /// the new one.
    private func brokenCopy(in store: CustomPaletteStore) async throws -> (folder: URL, newer: PaletteRegistry.Entry) {
        let registry = PaletteRegistry(ref: "main", fetch: Server().fetch)
        let folder = try await registry.install(Self.entry("kubernetes"), into: store)
        let newer = Self.entry("kubernetes", texts: ["README.md": "# Newer\n"])
        try ExtensionSource(repository: PaletteRegistry.repository, ref: "main", files: newer.shas).write(in: folder)
        store.reload()
        return (folder, newer)
    }

    @Test
    func a_copy_with_an_old_file_that_the_user_did_not_change_updates_by_itself() async throws {
        let store = try makeStore()
        let (_, newer) = try await brokenCopy(in: store)
        let installed = try #require(store.installedExtension(id: "kubernetes"))
        #expect(!installed.isModified)
        #expect(ExtensionGalleryItem.installed(installed, registry: newer).update == .available(newer))
        #expect(ExtensionAutoUpdater.pending(installed: store.extensions, registry: [newer]) == [newer])
    }

    @Test(arguments: ["edit", "edit with an old date", "add", "remove"])
    func a_change_of_the_user_stays(_ change: String) async throws {
        let store = try makeStore()
        let (folder, newer) = try await brokenCopy(in: store)
        let readme = folder.appendingPathComponent("README.md")
        switch change {
        case "add":
            try "mine".write(to: folder.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        case "remove":
            try FileManager.default.removeItem(at: readme)
        default:
            try "# Mine\n".write(to: readme, atomically: true, encoding: .utf8)
            if change == "edit with an old date" {
                try FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: readme.path)
            }
        }
        store.reload()
        let installed = try #require(store.installedExtension(id: "kubernetes"))
        #expect(installed.isModified)
        #expect(ExtensionGalleryItem.installed(installed, registry: newer).update == nil)
    }

    /// A server whose tree at `main` holds `entries`, each file with its
    /// real Git blob SHA, and serves their text.
    private static func serving(_ entries: [PaletteRegistry.Entry]) -> Server {
        let server = Server()
        var files: [(path: String, mode: String)] = []
        for entry in entries {
            for (path, text) in entry.texts {
                files.append(("\(entry.id)/\(path)", "100644"))
                server.serve(ref: "main", id: entry.id, path, text)
            }
        }
        server.serveTree(ref: "main", files)
        return server
    }

    @Test
    func auto_update_takes_only_the_updates_that_need_no_question() async throws {
        let store = try makeStore()
        let installer = PaletteRegistry(ref: "main", fetch: Server().fetch)
        let readme = "# Mine\n\nMy notes.\n"
        for id in ["untouched", "changed", "unrecorded", "current"] {
            try await installer.install(Self.entry(id), into: store)
        }
        let changed = store.extensionsURL.appendingPathComponent("changed/README.md")
        try readme.write(to: changed, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: store.extensionsURL.appendingPathComponent("unrecorded/\(MactermExtension.sourceName)"))
        store.reload()

        let newer = { (id: String) in Self.entry(id, palettes: ["pods.yaml": Self.pods, "contexts.yaml": Self.contexts]) }
        let registry = [newer("untouched"), newer("changed"), newer("unrecorded"), Self.entry("current"), newer("other")]
        #expect(
            ExtensionAutoUpdater.pending(installed: store.extensions, registry: registry).map(\.id) == ["untouched"],
            "not a changed copy, not a copy with no record, not one that is current, not one that is not installed"
        )
        let future = Self.entry("untouched", palettes: ["pods.yaml": Self.pods, "future.yaml": Self.fromTheFuture])
        #expect(ExtensionAutoUpdater.pending(installed: store.extensions, registry: [future]).isEmpty, "not one that this build can't read")
    }

    @Test
    func auto_update_applies_only_unchanged_copies_and_announces_what_it_updated() async throws {
        let store = try makeStore()
        try await PaletteRegistry(ref: "main", fetch: Server().fetch).install(Self.entry("kubernetes"), into: store)
        try await PaletteRegistry(ref: "main", fetch: Server().fetch).install(Self.entry("docker"), into: store)
        let docker = store.extensionsURL.appendingPathComponent("docker/README.md")
        try "# Mine\n\nMy notes.\n".write(to: docker, atomically: true, encoding: .utf8)
        store.reload()

        let newer = { (id: String) in Self.entry(id, palettes: ["pods.yaml": Self.pods, "contexts.yaml": Self.contexts]) }
        let server = Self.serving([newer("kubernetes"), newer("docker")])
        let registry = PaletteRegistry(ref: "main", fetch: server.fetch)
        var announced: [[String]] = []
        let updater = ExtensionAutoUpdater(registry: registry, store: store, announce: { announced.append($0) })

        #expect(await updater.runOnce() == ["Kubernetes"])
        #expect(announced == [["Kubernetes"]])
        #expect(store.installedExtension(id: "kubernetes")?.paletteIDs == ["kubernetes/contexts", "kubernetes/pods"])
        #expect(try String(contentsOf: docker, encoding: .utf8) == "# Mine\n\nMy notes.\n", "a changed copy waits for a click")

        #expect(await updater.runOnce().isEmpty, "nothing left to update")
        #expect(announced.count == 1, "no toast for nothing")
    }
}
