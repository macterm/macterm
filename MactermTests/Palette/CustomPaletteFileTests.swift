import Foundation
@testable import Macterm
import Testing
import Yams

/// The palette file (`CustomPaletteFile`): what parses, what validates,
/// and what each mistake is called.
struct CustomPaletteFileTests {
    static let kubernetes = """
    name: Kubernetes
    description: Namespaces, pods and their logs
    root: menu
    nodes:
      menu:
        items:
          - { title: Namespaces, enter: namespaces }
          - { title: Pods, subtitle: All namespaces, enter: pods }
      namespaces:
        list: kubectl get ns -o json
        rows: .items
        title: .metadata.name
        export: { NAMESPACE: .metadata.name }
        enter: namespace-menu
      namespace-menu:
        items:
          - { title: Pods, enter: pods }
          - { title: Set as current context, action: { run: kubectl config set-context --current --namespace "$NAMESPACE" } }
      pods:
        list: if [ -n "$NAMESPACE" ]; then set -- -n "$NAMESPACE"; else set -- -A; fi; kubectl get pods "$@" -o json
        rows: .items
        title: .metadata.name
        subtitle: .status.phase
        match: [.metadata.name, .metadata.namespace, .metadata.labels.app]
        export: { POD: .metadata.name, NAMESPACE: .metadata.namespace }
        action: { run: kubectl logs -f -n "$NAMESPACE" "$POD", in: split }
    """

    static func palette(_ yaml: String, id: String = "test") throws -> CustomPalette {
        try CustomPalette(file: CustomPaletteFile.parse(yaml: yaml), id: id)
    }

    static func invalidMessage(_ yaml: String) -> String? {
        do {
            _ = try palette(yaml)
            return nil
        } catch let error as CustomPaletteError {
            return error.errorDescription
        } catch {
            return "unexpected \(error)"
        }
    }

    @Test
    func the_kubernetes_example_validates_into_menus_and_listings() throws {
        let palette = try Self.palette(Self.kubernetes, id: "kubernetes")
        #expect(palette.id == "kubernetes")
        #expect(palette.name == "Kubernetes")
        #expect(palette.root == "menu")
        #expect(Set(palette.nodes.keys) == ["menu", "namespaces", "namespace-menu", "pods"])

        guard let items = palette.nodes["menu"]?.items, palette.nodes["menu"]?.listing == nil else { Issue.record("menu is not a menu")
            return
        }
        #expect(items.map(\.title) == ["Namespaces", "Pods"])
        #expect(items[0].outcome == .enter(node: "namespaces"))
        #expect(items[1].subtitle == "All namespaces")

        guard let namespaces = palette.nodes["namespaces"]?.listing else { Issue.record("namespaces is not a listing")
            return
        }
        #expect(namespaces.command == "kubectl get ns -o json")
        #expect(namespaces.rowsPath == ".items")
        #expect(namespaces.title == ".metadata.name")
        #expect(namespaces.match == [".metadata.name"], "match defaults to the title (and subtitle)")
        #expect(namespaces.exports == ["NAMESPACE": ".metadata.name"])
        #expect(namespaces.outcome == .enter(node: "namespace-menu"))

        guard let pods = palette.nodes["pods"]?.listing else { Issue.record("pods is not a listing")
            return
        }
        #expect(pods.match == [".metadata.name", ".metadata.namespace", ".metadata.labels.app"])
        #expect(pods.outcome == .perform(.run(command: "kubectl logs -f -n \"$NAMESPACE\" \"$POD\"", in: .split)))

        guard let contextItems = palette.nodes["namespace-menu"]?.items, palette.nodes["namespace-menu"]?.listing == nil else { return }
        #expect(
            contextItems[1].outcome == .perform(.run(command: "kubectl config set-context --current --namespace \"$NAMESPACE\"", in: .tab)),
            "in: defaults to a new tab"
        )
    }

    @Test
    func a_node_called_root_is_the_default_root() throws {
        let palette = try Self.palette("""
        name: Branches
        nodes:
          root:
            list: git branch --format='%(refname:short)'
            action: { run: git switch "$BRANCH" }
            export: { BRANCH: . }
        """)
        #expect(palette.root == "root")
        guard let listing = palette.nodes["root"]?.listing else { return }
        #expect(listing.title == ".", "plain lines: the title is the line")
        #expect(listing.match == ["."])
    }

    @Test
    func a_node_can_have_items_and_a_listing_and_any_row_an_alt_action() throws {
        let palette = try Self.palette("""
        name: Sessions
        nodes:
          root:
            items:
              - { title: New, action: { run: claude }, alt: { title: New in a Split, run: claude, in: split } }
              - { title: All, enter: all }
            list: ls
            export: { SESSION: . }
            action: { run: claude --resume "$SESSION" }
            alt: { copy: . }
          all:
            list: ls
            action: { run: claude }
        """)
        let root = try #require(palette.nodes["root"])
        #expect(root.items.map(\.title) == ["New", "All"])
        #expect(try root.items[0].alt == CustomPaletteAlt(.init(title: "New in a Split", run: "claude", in: "split"), at: "x"))
        #expect(root.items[0].alt?.title == "New in a Split")
        #expect(root.items[1].alt == nil)
        #expect(root.listing?.alt?.action == .copy("."))
        #expect(root.listing?.alt?.title == "Copy", "an untitled alt is named after what it does")
        #expect(palette.nodes["all"]?.items.isEmpty == true)
    }

    @Test
    func requires_names_the_programs_and_defaults_to_none() throws {
        #expect(try Self.palette(Self.kubernetes).requires.isEmpty)
        let palette = try Self.palette("""
        name: Pods
        requires: [kubectl, jq]
        nodes: { root: { list: kubectl get pods -o name, action: { copy: . } } }
        """)
        #expect(palette.requires == ["kubectl", "jq"])
    }

    /// A key no level takes is a mistake like any other, named where it is —
    /// the decoder alone drops it, and a misspelled `subtitel:` silently did
    /// nothing.
    @Test
    func a_key_nothing_takes_is_named_where_it_is() {
        #expect(Self.invalidMessage("name: X\ndescripton: y\nnodes: { root: { items: [] } }") == "descripton: no such key")
        #expect(Self.invalidMessage("name: X\nnodes: { pods: { list: ls, mathc: [.], action: { copy: . } } }")
            == "pods: mathc: no such key")
        #expect(Self.invalidMessage("name: X\nnodes: { root: { items: [{ title: A, subtitel: b, action: { copy: a } }] } }")
            == "root item 1 (A): subtitel: no such key")
        #expect(Self.invalidMessage("name: X\nnodes: { root: { list: ls, action: { run: x, inn: split } } }")
            == "root: action: inn: no such key")
        #expect(Self.invalidMessage("name: X\nnodes: { root: { items: [{ title: A, action: { copy: a }, alt: { copy: b, titel: c } }] } }")
            == "root item 1 (A): alt: titel: no such key")
        #expect(
            Self.invalidMessage("name: X\nnodes: { root: { list: ls, action: { title: T, run: x } } }")
                == "root: title: goes on alt:, not action:",
            "a key that exists elsewhere keeps its own message"
        )
    }

    /// Rules the decoder can't see: where `in:` goes, a `match:` that
    /// could match nothing, and export names `sh` can't read or Macterm
    /// sets itself.
    @Test
    func in_match_and_export_names_are_checked() {
        #expect(Self.invalidMessage("name: X\nnodes: { root: { list: ls, action: { copy: ., in: split } } }")
            == "root: in: split goes with run: or cwd:, not copy: or open:")
        #expect(Self.invalidMessage("name: X\nnodes: { root: { list: ls, match: [], action: { copy: . } } }")
            == "root: match: needs at least one field, or leave it out")
        #expect(Self.invalidMessage("name: X\nnodes: { root: { list: ls, export: { my-var: . }, action: { copy: . } } }")
            == "root: export: my-var is not a variable name that sh can read")
        #expect(Self
            .invalidMessage(
                "name: X\nnodes: { root: { items: [{ title: A, export: { MACTERM_PALETTE_COMMAND: x }, action: { copy: a } }] } }"
            )
            == "root item 1 (A): export: MACTERM_PALETTE_COMMAND is set by Macterm. Use another name")
        #expect(Self.invalidMessage("name: X\nnodes: { root: { list: ls, export: { _NS1: . }, action: { copy: . } } }") == nil)
    }

    /// `cwd:` opens a terminal in a directory: alone it is a shell there,
    /// with `run:` the command starts there, and it never goes with a copy
    /// or an open.
    @Test
    func cwd_is_a_terminal_in_a_directory() throws {
        let palette = try Self.palette("""
        name: X
        nodes:
          root:
            items:
              - { title: Here, action: { cwd: ~/src } }
              - { title: Build, action: { run: make, cwd: ./app, in: split } }
            list: ls
            action: { cwd: .path }
            alt: { cwd: .path, in: split }
        """)
        let root = try #require(palette.nodes["root"])
        #expect(root.items[0].outcome == .perform(.run(command: nil, in: .tab, cwd: "~/src")))
        #expect(root.items[1].outcome == .perform(.run(command: "make", in: .split, cwd: "./app")))
        #expect(root.listing?.outcome == .perform(.run(command: nil, in: .tab, cwd: ".path")))
        #expect(root.listing?.alt?.title == "Open in a Split")

        #expect(Self.invalidMessage("name: X\nnodes: { root: { list: ls, action: { cwd: ., copy: . } } }")
            == "root: cwd: goes with run:, not copy: or open:")
        #expect(Self.invalidMessage("name: X\nnodes: { root: { list: ls, action: { cwd: \"\" } } }")
            == "root: cwd: must not be empty")
    }

    /// A node named like a number or a boolean is still a name, and its keys
    /// are still checked — read as the decoder reads them.
    @Test
    func a_node_named_like_a_number_still_has_its_keys_checked() {
        #expect(Self.invalidMessage("name: X\nroot: \"404\"\nnodes: { 404: { list: ls, mathc: [.], action: { copy: . } } }")
            == "404: mathc: no such key")
        #expect(Self.invalidMessage("name: X\nroot: \"on\"\nnodes: { on: { list: ls, action: { copy: . } } }") == nil)
    }

    /// `when:` on the palette and on an item: a command, and the reason a
    /// muted row shows — "Unavailable" unless the file says.
    @Test
    func when_is_a_command_and_a_reason_on_the_palette_and_its_items() throws {
        let palette = try Self.palette("""
        name: K8s
        when: { run: kubectl get --raw /readyz, unavailable: Cluster unreachable }
        nodes:
          root:
            items:
              - { title: Pods, enter: root, when: { run: kubectl version } }
              - { title: Contexts, enter: root }
        """)
        #expect(palette.condition == CustomPaletteCondition(command: "kubectl get --raw /readyz", reason: "Cluster unreachable"))
        let items = try #require(palette.nodes["root"]?.items)
        #expect(items[0].condition == CustomPaletteCondition(command: "kubectl version", reason: "Unavailable"))
        #expect(items[1].condition == nil)

        #expect(Self.invalidMessage("name: X\nwhen: { run: \"  \" }\nnodes: { root: { items: [] } }") == "when: run: must not be empty")
        #expect(Self.invalidMessage("name: X\nwhen: { run: x, unavailabel: y }\nnodes: { root: { items: [] } }")
            == "when: unavailabel: no such key")
        #expect(Self.invalidMessage("name: X\nnodes: { root: { items: [{ title: A, enter: root, when: { run: y, cmd: x } }] } }")
            == "root item 1 (A): when: cmd: no such key")
        #expect(
            Self.invalidMessage("name: X\nnodes: { root: { list: ls, when: { run: x }, action: { copy: . } } }")
                == "root: when: no such key",
            "a listing's rows aren't checked one by one"
        )
    }

    /// The keys each level takes are the schema's, so an editor validating
    /// against it and Macterm agree on what a file may say.
    @Test
    func the_keys_each_level_takes_are_the_schemas() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("assets/palette.schema.json")
        let schema = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        func properties(_ object: Any?) -> Set<String> {
            Set(((object as? [String: Any])?["properties"] as? [String: Any] ?? [:]).keys)
        }
        let defs = try #require(schema["$defs"] as? [String: Any])
        #expect(CustomPaletteFile.fileKeys == properties(schema))
        #expect(CustomPaletteFile.nodeKeys == properties(defs["node"]))
        #expect(CustomPaletteFile.itemKeys == properties(defs["item"]))
        #expect(CustomPaletteFile.actionKeys == properties(defs["actionFields"]).union(properties(defs["alt"])))
        #expect(CustomPaletteFile.conditionKeys == properties(defs["condition"]))
    }

    /// The keys of `extension.yaml` and of each card are the schema's.
    @Test
    func the_manifest_keys_are_the_schemas() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("assets/extension.schema.json")
        let schema = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let properties = try #require(schema["properties"] as? [String: Any])
        #expect(ExtensionManifest.keys == Set(properties.keys))
        let cards = try #require(properties["cards"] as? [String: Any])
        let card = try #require((cards["items"] as? [String: Any])?["properties"] as? [String: Any])
        #expect(ExtensionManifest.Card.keys == Set(card.keys))
    }

    /// The keys of `at:` and `replaces:` of a card are the schema's.
    @Test
    func the_nested_card_keys_are_the_schemas() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("assets/extension.schema.json")
        let schema = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        func child(_ map: [String: Any], _ path: String...) throws -> [String: Any] {
            try path.reduce(map) { try #require($0[$1] as? [String: Any]) }
        }
        let card = try child(schema, "properties", "cards", "items", "properties")
        #expect(try Set(child(card, "at", "properties").keys) == Set(CardSize.extensionSizes.map(\.rawValue)))
        #expect(try Set(child(schema, "$defs", "cardAtSize", "properties").keys) == ExtensionManifest.Card.AtSize.keys)
        #expect(try Set(child(card, "replaces", "items", "properties").keys) == ExtensionManifest.Card.Replaced.keys)
    }

    /// `macterm mcp` serves the schema as `macterm://formats/palette`, and
    /// its `examples` are what an agent copies: each one is a valid palette.
    @Test
    func the_schemas_examples_are_valid_palettes() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("assets/palette.schema.json")
        let schema = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let examples = try #require(schema["examples"] as? [Any])
        #expect(!examples.isEmpty)
        for example in examples {
            // JSON is YAML.
            let text = try String(decoding: JSONSerialization.data(withJSONObject: example), as: UTF8.self)
            _ = try Self.palette(text)
        }
    }

    /// `query: true` makes a listing run again for the typed text (issue
    /// 0901). It is off by default, belongs to a listing, and the variable
    /// it sets is Macterm's.
    @Test
    func a_listing_takes_query() throws {
        #expect(try Self.palette("name: X\nnodes: { root: { list: ls, query: true, action: { copy: . } } }")
            .nodes["root"]?.listing?.query == true)
        #expect(try Self.palette("name: X\nnodes: { root: { list: ls, action: { copy: . } } }")
            .nodes["root"]?.listing?.query == false)
        #expect(Self.invalidMessage("name: X\nnodes: { root: { items: [], query: true } }") == "root: query: belongs to a list: node")
        #expect(Self.invalidMessage("name: X\nnodes: { root: { list: ls, export: { MACTERM_QUERY: . }, action: { copy: . } } }")
            == "root: export: MACTERM_QUERY is set by Macterm. Use another name")
    }

    @Test
    func a_listing_takes_detail_and_state() throws {
        let palette = try Self.palette("name: X\nnodes: { root: { list: ls, detail: .age, state: .health, action: { copy: . } } }")
        #expect(palette.nodes["root"]?.listing?.detail == ".age")
        #expect(palette.nodes["root"]?.listing?.state == ".health")
        #expect(try Self.palette("name: X\nnodes: { root: { list: ls, state: warning, action: { copy: . } } }")
            .nodes["root"]?.listing?.state == "warning")
        #expect(Self.invalidMessage("name: X\nnodes: { root: { list: ls, state: red, action: { copy: . } } }")
            == "root: state: must be ok, warning or error, or a path into the row")
        #expect(Self.invalidMessage("name: X\nnodes: { root: { items: [], detail: .age } }") == "root: detail: belongs to a list: node")
        #expect(Self.invalidMessage("name: X\nnodes: { root: { items: [], state: ok } }") == "root: state: belongs to a list: node")
        #expect(
            Self.invalidMessage("name: X\nnodes: { root: { items: [{ title: A, detail: x, action: { copy: . } }] } }")
                == "root item 1 (A): detail: no such key",
            "an item has no detail: in this step"
        )
    }

    @Test
    func every_mistake_is_named_with_its_node_and_field() {
        #expect(Self.invalidMessage("name: X\nrequires: [kubectl jq]\nnodes: { root: { items: [] } }")
            == "requires: kubectl jq is not a program name")
        #expect(Self.invalidMessage("name: ''\nnodes: { root: { items: [] } }") == "name: must not be empty")
        #expect(Self.invalidMessage("name: X\nnodes: {}") == "nodes: must name at least one node")
        #expect(Self.invalidMessage("name: X\nnodes: { menu: { items: [] } }")
            == "root: names no node (add a node called root, or set root:)")
        #expect(Self.invalidMessage("name: X\nroot: nope\nnodes: { menu: { items: [] } }") == "root: no node named nope")
        #expect(Self.invalidMessage("name: X\nnodes: { root: { placeholder: hi } }")
            == "root: needs items: (rows written out) or list: (a command)")
        #expect(Self.invalidMessage("name: X\nnodes: { root: { items: [{ title: A }] } }")
            == "root item 1 (A): needs enter: or action:")
        #expect(Self.invalidMessage("name: X\nnodes: { root: { items: [{ title: A, enter: pods }] } }")
            == "root item 1 (A): enter: no node named pods")
        #expect(Self.invalidMessage("name: X\nnodes: { root: { items: [{ title: A, enter: root, action: { copy: x } }] } }")
            == "root item 1 (A): has both enter: and action:. Use only one")
        #expect(Self.invalidMessage("name: X\nnodes: { root: { list: ls, action: { copy: x, open: y } } }")
            == "root: action needs exactly one of run:, copy:, open:")
        #expect(Self.invalidMessage("name: X\nnodes: { root: { list: ls, action: { run: x, in: window } } }")
            == "root: in: must be tab or split, not window")
        #expect(Self.invalidMessage("name: X\nnodes: { root: { list: ls } }") == "root: needs enter: or action:")
        #expect(Self.invalidMessage("name: X\nnodes: { root: { items: [{ title: A, action: { copy: a } }], title: .x } }")
            == "root: title: belongs to a list: node")
        #expect(Self.invalidMessage("name: X\nnodes: { root: { items: [{ title: A, action: { copy: a } }], enter: root } }")
            == "root: enter:/action:/alt: go on each item, or with a list:")
        #expect(Self.invalidMessage("name: X\nnodes: { root: { list: ls, action: { run: x }, alt: { run: y, in: door } } }")
            == "root: alt: in: must be tab or split, not door")
        #expect(Self.invalidMessage("name: X\nnodes: { root: { list: ls, action: { title: T, run: x } } }")
            == "root: title: goes on alt:, not action:")
        #expect(Self.invalidMessage("name: X\nnodes: { root: { items: [{ title: A, action: { copy: a }, alt: { copy: b, open: c } }] } }")
            == "root item 1 (A): alt: action needs exactly one of run:, copy:, open:")
    }

    @Test
    func yaml_that_does_not_parse_is_a_parse_error() {
        #expect(throws: CustomPaletteError.self) {
            try CustomPaletteFile.parse(yaml: "name: [unclosed")
        }
        #expect(throws: CustomPaletteError.self) {
            try CustomPaletteFile.parse(yaml: "nodes: {}")
        }
    }

    @Test @MainActor
    func an_icon_that_is_not_an_sf_symbol_is_a_problem_and_the_palette_still_reads() throws {
        let file = { (node: String, item: String, listing: String) in
            """
            name: Icons
            nodes:
              root:
                icon: \(node)
                items:
                  - { title: One, icon: \(item), action: { copy: x } }
              pods:
                list: echo
                icon: \(listing)
                action: { copy: x }
            """
        }
        #expect(
            try Self.palette(file("folder", "plus", ".kind")).iconProblems(in: .none).isEmpty,
            "real names, and a listing's path into each row"
        )
        #expect(try Self.palette(file(".kind", "pluss", "foldr")).iconProblems(in: .none) == [
            "pods: icon: foldr is not an SF Symbol on this Mac",
            "root: icon: .kind is not an SF Symbol on this Mac",
            "root item 1 (One): icon: pluss is not an SF Symbol on this Mac",
        ], "a node with no list: draws its icon as it is written")
    }

    @Test @MainActor
    func an_icon_can_be_a_png_of_the_extension_and_a_bad_one_is_a_problem_but_the_palette_still_reads() throws {
        let image = PaletteRegistryTests.png(side: MactermExtension.iconPixelSize)
        let disk = [
            "icons/open.png": image,
            "icons/small.png": PaletteRegistryTests.png(side: 64),
            "screenshots/one.png": PaletteRegistryTests.png(side: MactermExtension.iconPixelSize),
            "README.md": Data("# X".utf8),
        ]
        let files = ExtensionIconFiles(paths: disk.keys) { disk[$0] }
        #expect(files.images == ["icons/open.png": image], "a screenshot and a text file are not icon files")
        #expect(files.icon("icons/open.png") == .image(image))
        #expect(files.icon("folder") == .symbol("folder"), "a name that does not end in .png is an SF Symbol")
        #expect(files.icon("icons/small.png") == nil, "no glyph is better than a wrong one")
        #expect(files.icon("icons/gone.png") == nil)

        let palette = try Self.palette("""
        name: Icons
        nodes:
          root:
            icon: icons/open.png
            items:
              - { title: Small, icon: icons/small.png, action: { copy: x } }
              - { title: Gone, icon: icons/gone.png, action: { copy: x } }
              - { title: Outside, icon: ../open.png, action: { copy: x } }
              - { title: Same, action: { copy: x } }
          pulls:
            list: gh pr list
            icon: .icon
            action: { copy: x }
        """)
        #expect(palette.iconProblems(in: files) == [
            "root item 1 (Small): icon: icons/small.png is not a PNG of 128×128 pixels",
            "root item 2 (Gone): icon: no file icons/gone.png",
            "root item 3 (Outside): icon: ../open.png is not a path inside the extension folder",
        ], "a listing's path into each row is not known before it runs")
    }

    /// The oldest macOS that Macterm runs on (`LSMinimumSystemVersion`, from
    /// `deploymentTarget` in `project.yml`). An extension anyone can install
    /// must draw its icons there too, and AppKit answers only for this macOS.
    @MainActor static let oldestMacOS = Bundle.main.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String ?? ""

    /// Each icon of a repository extension that is not in `oldestMacOS`.
    @MainActor
    static func iconsMissingOnOldestMacOS(_ names: [String?]) -> [String] {
        names.compactMap(\.self).filter { !SFSymbolNames.isAvailable($0, onMacOS: oldestMacOS) }.map { name in
            "\(name) is in macOS \(SFSymbolNames.firstMacOSRelease(of: name) ?? "(not listed)"), not \(oldestMacOS)"
        }
    }

    // MARK: - The docs' examples

    /// Every complete palette file the docs show: a fenced `yaml` block
    /// captioned with a path in the `palettes/` folder of an extension in
    /// `~/.config/macterm/extensions/`, keyed by the file's stem. Read from
    /// a checkout of macterm/website, like `DocsLinkTests`, so a copy-pasted example that
    /// no longer reads fails here first.
    static func docsExamples() throws -> [String: String] {
        try captionedBlocks(#/^```yaml title="~/\.config/macterm/extensions/[a-z0-9-]+/palettes/([a-z0-9-]+)\.yaml"$/#)
    }

    /// Every `extension.yaml` the docs show, keyed by its extension's folder.
    static func docsManifests() throws -> [String: String] {
        try captionedBlocks(#/^```yaml title="~/\.config/macterm/extensions/([a-z0-9-]+)/extension\.yaml"$/#)
    }

    /// Two blocks with one key: the second would hide the first from the tests.
    private struct DuplicateCaption: Error, CustomStringConvertible {
        let key: String
        let pages: [String]
        var description: String {
            "two docs blocks have the caption of \(key) (\(pages.joined(separator: ", "))): give each its own"
        }
    }

    /// The docs pages of the website checkout, by file name.
    private static func docsPages() throws -> [(name: String, text: String)] {
        let pages = try WebsiteDocs.requireDirectory()
        return try FileManager.default.contentsOfDirectory(at: pages, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "md" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { try ($0.lastPathComponent, String(contentsOf: $0, encoding: .utf8)) }
    }

    /// The fenced blocks of the pages, in page order. `opens` gives the key of
    /// a block from its first line, or nil for a line that opens no block.
    private static func blocks(
        in pages: [(name: String, text: String)], opens: (String) -> String?
    ) -> [(key: String, page: String, yaml: String)] {
        var found: [(key: String, page: String, yaml: String)] = []
        for page in pages {
            var current: (key: String, lines: [String])?
            for line in page.text.components(separatedBy: "\n") {
                if let open = current {
                    if line == "```" {
                        found.append((open.key, page.name, open.lines.joined(separator: "\n")))
                        current = nil
                    } else {
                        current?.lines.append(line)
                    }
                } else if let key = opens(line) {
                    current = (key, [])
                }
            }
        }
        return found
    }

    /// The captioned blocks of the pages, keyed by the name in the caption's
    /// path (a palette's file name, or an extension's folder). A name that two
    /// blocks share throws, because one would hide the other, also when the
    /// two palettes are in different folders.
    private static func captionedBlocks(
        _ caption: Regex<(Substring, Substring)>, in pages: [(name: String, text: String)]
    ) throws -> [String: String] {
        var examples: [String: String] = [:]
        var pagesOf: [String: [String]] = [:]
        for block in blocks(in: pages, opens: { $0.firstMatch(of: caption).map { String($0.output.1) } }) {
            pagesOf[block.key, default: []].append(block.page)
            if examples[block.key] != nil { throw DuplicateCaption(key: block.key, pages: pagesOf[block.key] ?? []) }
            examples[block.key] = block.yaml
        }
        return examples
    }

    private static func captionedBlocks(_ caption: Regex<(Substring, Substring)>) throws -> [String: String] {
        try captionedBlocks(caption, in: docsPages())
    }

    /// Opens a `yaml` block with no caption. Such a block has no key.
    private static func opensUncaptioned(_ line: String) -> String? {
        line == "```yaml" ? "" : nil
    }

    /// Every `yaml` block of the docs with no caption: a part of a file,
    /// with its page.
    private static func docsFragments() throws -> [(page: String, yaml: String)] {
        try blocks(in: docsPages(), opens: opensUncaptioned).map { ($0.page, $0.yaml) }
    }

    /// The extensions anyone can install from Settings → Extensions
    /// (`extensions/` at the repo root, a folder each): each has a manifest
    /// with its name, description and authors, a README, and palettes in
    /// `palettes/` that read through the validator and say what they are — a
    /// description, the programs they need — and holds nothing but text, a
    /// few screenshots of one exact size, and icon files of one exact size:
    /// the one its manifest names, and those its palettes name.
    @Test @MainActor
    func every_extension_in_the_repo_reads_and_says_what_it_is() throws {
        let fm = FileManager.default
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("extensions", isDirectory: true)
        let names = try fm.contentsOfDirectory(atPath: directory.path).filter { !$0.hasPrefix(".") }
        #expect(names.contains("README.md"))
        let ids = names.filter { $0 != "README.md" }.sorted()
        #expect(!ids.isEmpty)
        for id in ids {
            let folder = directory.appendingPathComponent(id, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                Issue.record("\(id): only folders sit beside the README")
                continue
            }
            #expect(MactermExtension.isID(id), "\(id): an id is lowercase words joined by -")
            let text = { (name: String) in (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? "" }
            var iconFile: String?
            var readManifest: ExtensionManifest?
            var palettesByStem: [String: CustomPalette] = [:]
            do {
                let manifest = try ExtensionManifest.parse(yaml: text(MactermExtension.manifestName))
                readManifest = manifest
                #expect(!manifest.authors.isEmpty, "\(id): authors: names at least one GitHub username")
                #expect(manifest.icon != nil, "\(id): an icon, for its card and its palettes")
                let resolved = MactermExtension.icon(of: manifest) { try? Data(contentsOf: folder.appendingPathComponent($0)) }
                #expect(resolved.problem == nil, "\(id): \(resolved.problem ?? "")")
                iconFile = manifest.icon.flatMap { MactermExtension.isIconFile($0) ? $0 : nil }
                let symbol = manifest.icon.flatMap { MactermExtension.isIconFile($0) ? nil : $0 }
                #expect(Self.iconsMissingOnOldestMacOS([symbol]).isEmpty, "\(id): \(Self.iconsMissingOnOldestMacOS([symbol]))")
            } catch {
                Issue.record("\(id)/\(MactermExtension.manifestName) doesn't read: \(error.localizedDescription)")
            }
            #expect(MactermExtension.summary(readme: text(MactermExtension.readmeName)) != nil, "\(id): a README saying what it does")
            let iconFiles = ExtensionIconFiles(paths: ExtensionSource.files(in: folder).keys) {
                try? Data(contentsOf: folder.appendingPathComponent($0))
            }
            let palettesFolder = folder.appendingPathComponent(MactermExtension.palettesFolder, isDirectory: true)
            let palettes = (try? fm.contentsOfDirectory(atPath: palettesFolder.path)) ?? []
            #expect(!palettes.isEmpty, "\(id): at least one palette in \(MactermExtension.palettesFolder)/")
            for file in palettes.sorted() {
                let path = "\(MactermExtension.palettesFolder)/\(file)"
                guard MactermExtension.isPalette(path) else {
                    Issue.record("\(id)/\(path): only .yaml palettes go in \(MactermExtension.palettesFolder)/")
                    continue
                }
                do {
                    let palette = try Self.palette(text(path), id: MactermExtension.paletteID(extensionID: id, path: path))
                    palettesByStem[(file as NSString).deletingPathExtension] = palette
                    #expect(palette.description?.isEmpty == false, "\(id)/\(path): a description")
                    #expect(!palette.requires.isEmpty, "\(id)/\(path): requires: names the programs it needs")
                    let problems = palette.iconProblems(in: iconFiles)
                    #expect(problems.isEmpty, "\(id)/\(path): \(problems)")
                    let icons = palette.iconUses.map(\.name).filter { !MactermExtension.isIconFile($0) }
                    #expect(Self.iconsMissingOnOldestMacOS(icons).isEmpty, "\(id)/\(path): \(Self.iconsMissingOnOldestMacOS(icons))")
                } catch {
                    Issue.record("\(id)/\(path) doesn't read: \(error.localizedDescription)")
                }
            }
            // Each card names a listing node of its own palettes.
            if let readManifest, palettesByStem.count == palettes.count {
                let problem = readManifest.cardProblem(palettes: palettesByStem)
                #expect(problem == nil, "\(id): \(problem ?? "")")
            }
            var screenshots = 0
            let root = folder.standardizedFileURL.path + "/"
            for case let file as URL in fm
                .enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) ?? .init()
            {
                let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard values.isRegularFile == true else { continue }
                let path = String(file.standardizedFileURL.path.dropFirst(root.count))
                let name = "\(id)/\(path)"
                #expect(
                    !path.split(separator: "/").contains { $0.hasPrefix(".") },
                    "\(name): no hidden files. Macterm keeps its own record of an install in one (\(MactermExtension.sourceName))"
                )
                #expect((values.fileSize ?? 0) <= MactermExtension.maxFileSize, "\(name): under 500 KB")
                let data = try Data(contentsOf: file)
                if path == iconFile {
                    continue
                } else if MactermExtension.isIconFile(path), !MactermExtension.isScreenshot(path) {
                    #expect(
                        MactermExtension.iconFileProblem(path, data: data) == nil,
                        "\(name): an icon file is a \(MactermExtension.iconPixelSize)×\(MactermExtension.iconPixelSize) PNG"
                    )
                } else if MactermExtension.isScreenshot(path) {
                    screenshots += 1
                    let size = MactermExtension.pngSize(data)
                    let want = MactermExtension.screenshotPixelSize
                    #expect(
                        size?.width == want.width && size?.height == want.height,
                        "\(name): a screenshot is a \(want.width)×\(want.height) PNG — take it with Capture Palette"
                    )
                } else {
                    #expect(
                        String(data: data, encoding: .utf8) != nil,
                        "\(name): text — the only images are PNG screenshots in \(MactermExtension.screenshotsFolder)/ and PNG icon files"
                    )
                }
            }
            #expect(screenshots <= MactermExtension.maxScreenshots, "\(id): at most \(MactermExtension.maxScreenshots) screenshots")
        }
    }

    @Test(.enabled(if: WebsiteDocs.canRun, "needs a checkout of macterm/website: set MACTERM_WEBSITE_DIR"))
    func every_extension_manifest_in_the_docs_reads() throws {
        let manifests = try Self.docsManifests()
        #expect(!manifests.isEmpty)
        for (id, yaml) in manifests {
            #expect(throws: Never.self, "the docs' \(id)/extension.yaml doesn't read") {
                try ExtensionManifest.parse(yaml: yaml)
            }
        }
    }

    @Test
    func two_docs_blocks_with_one_caption_fail() throws {
        let caption = #/^```yaml title="~/\.config/macterm/extensions/([a-z0-9-]+)/extension\.yaml"$/#
        let block = "```yaml title=\"~/.config/macterm/extensions/git/extension.yaml\"\nname: Git\n```"
        #expect(throws: DuplicateCaption.self) {
            try Self.captionedBlocks(caption, in: [("a.md", block), ("b.md", block)])
        }
        let other = block.replacingOccurrences(of: "/git/", with: "/tools/")
        #expect(try Set(Self.captionedBlocks(caption, in: [("a.md", block), ("b.md", other)]).keys) == ["git", "tools"])
    }

    @Test(.enabled(if: WebsiteDocs.canRun, "needs a checkout of macterm/website: set MACTERM_WEBSITE_DIR"))
    func every_yaml_fragment_in_the_docs_parses() throws {
        let fragments = try Self.docsFragments()
        #expect(!fragments.isEmpty)
        for fragment in fragments {
            #expect(throws: Never.self, "a yaml block of \(fragment.page) doesn't parse:\n\(fragment.yaml)") {
                // The palette reader's resolver, so an anchor and a merge key read as they do there.
                _ = try Yams.load(yaml: fragment.yaml, Resolver.basic.appending(.merge))
            }
        }
    }

    /// The `detail:` and `state:` example of the palette reference is one
    /// node: it reads as the only node of a palette.
    @Test(.enabled(if: WebsiteDocs.canRun, "needs a checkout of macterm/website: set MACTERM_WEBSITE_DIR"))
    func the_docs_detail_and_state_node_reads() throws {
        let page = try #require(Self.docsPages().first { $0.name.hasSuffix("-extension-palettes.md") })
        let section = try #require(page.text.components(separatedBy: "### Detail and state").dropFirst().first)
        let node = try #require(Self.blocks(in: [(page.name, section)], opens: Self.opensUncaptioned).first)
        #expect(node.yaml.contains("detail:") && node.yaml.contains("state:"))
        let name = try #require(node.yaml.components(separatedBy: ":").first)
        let indented = node.yaml.components(separatedBy: "\n").map { "  " + $0 }.joined(separator: "\n")
        let palette = "name: Detail and state\ndescription: The docs' example\nroot: \(name)\nnodes:\n\(indented)"
        _ = try Self.palette(palette, id: "detail-and-state")
    }

    /// These five must be in the docs. A new example in the docs is read also,
    /// and needs no change here.
    @Test(.enabled(if: WebsiteDocs.canRun, "needs a checkout of macterm/website: set MACTERM_WEBSITE_DIR"))
    func every_palette_file_in_the_docs_reads() throws {
        let examples = try Self.docsExamples()
        let required: Set = ["git", "docker", "ssh", "worktrees", "notes"]
        #expect(required.subtracting(examples.keys).isEmpty, "an example is not in the docs")
        for (id, yaml) in examples {
            #expect(throws: Never.self, "the docs' \(id).yaml doesn't read") {
                try Self.palette(yaml, id: id)
            }
        }
    }

    @Test
    func the_kubernetes_extension_reads_a_port_by_index_and_a_namespace_from_above() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("extensions/kubernetes/palettes/kubernetes.yaml")
        let palette = try Self.palette(String(contentsOf: file, encoding: .utf8), id: "kubernetes/kubernetes")
        guard let services = palette.nodes["services"]?.listing else {
            Issue.record("services is not a listing")
            return
        }
        let output = #"{"items":[{"metadata":{"name":"api","namespace":"prod"},"spec":{"type":"ClusterIP","ports":[{"port":8080}]}}]}"#
        let rows = try CustomPaletteRows.parse(output: output, listing: services)
        #expect(rows.map(\.exports) == [["SERVICE": "api", "NAMESPACE": "prod", "PORT": "8080"]])

        guard let pods = palette.nodes["pods"]?.listing else {
            Issue.record("pods is not a listing")
            return
        }
        #expect(pods.command.contains(#"set -- -n "$NAMESPACE""#), "a namespace picked above scopes the listing")
        #expect(pods.outcome == .enter(node: "pod-menu"))
    }
}
