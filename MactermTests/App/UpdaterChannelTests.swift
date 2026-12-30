import Foundation
@testable import Macterm
import Sparkle
import Testing

/// An update channel is a **wire contract** spanning files that cannot reference
/// each other: the Swift channel name, the `<sparkle:channel>` value the
/// publishing workflow hands `scripts/publish-appcast.sh`, and the preference
/// key that gates it. A rename on one side silently strands that channel's
/// followers — Sparkle just filters out an unrecognized channel and reports "up
/// to date" forever, with no error anywhere. These tests pin the literals, and
/// the version ordering the channels depend on, through the REAL shell helpers
/// and Sparkle's own comparator.
///
/// `Updater` itself isn't instantiated here: constructing it starts Sparkle's
/// machinery (and in a hosted test bundle would fire a real update check), so
/// the tests cover the pure contract rather than the framework bridge.
@MainActor
struct UpdaterChannelTests {
    @Test
    func updater_starts_only_for_distributed_release_builds() {
        let realKey = "real-release-public-key"

        #expect(UpdaterAvailability.shouldStart(
            isDebug: false, isBenchmark: false, publicKey: realKey
        ))
        #expect(!UpdaterAvailability.shouldStart(
            isDebug: true, isBenchmark: false, publicKey: realKey
        ))
        #expect(!UpdaterAvailability.shouldStart(
            isDebug: false, isBenchmark: true, publicKey: realKey
        ))
        #expect(!UpdaterAvailability.shouldStart(
            isDebug: false,
            isBenchmark: false,
            publicKey: UpdaterAvailability.placeholderPublicKey
        ))
        #expect(!UpdaterAvailability.shouldStart(
            isDebug: false, isBenchmark: false, publicKey: nil
        ))
    }

    @Test
    func placeholder_public_key_matches_the_build_and_release_contracts() throws {
        let placeholder = UpdaterAvailability.placeholderPublicKey
        let root = repoRoot()
        let project = try String(
            contentsOf: root.appendingPathComponent("project.yml"),
            encoding: .utf8
        )
        let buildScript = try String(
            contentsOf: root.appendingPathComponent("scripts/build.sh"),
            encoding: .utf8
        )
        // Both release workflows build through the one recipe, and the
        // recipe refuses the placeholder for a build that ships.
        let buildRecipe = try String(
            contentsOf: root.appendingPathComponent(".github/actions/build-release/action.yml"),
            encoding: .utf8
        )
        let releaseWorkflows = try [".github/workflows/release.yml", ".github/workflows/release-tip.yml"].map {
            try String(contentsOf: root.appendingPathComponent($0), encoding: .utf8)
        }

        #expect(project.contains("SPARKLE_ED_PUBLIC_KEY: \(placeholder)"))
        #expect(buildScript.contains(
            #"SPARKLE_ED_PUBLIC_KEY="${SPARKLE_ED_PUBLIC_KEY:-\#(placeholder)}""#
        ))
        #expect(buildRecipe.contains(
            "\"$SPARKLE_ED_PUBLIC_KEY\" == \"\(placeholder)\""
        ))
        for workflow in releaseWorkflows {
            #expect(workflow.contains("uses: ./.github/actions/build-release"))
            #expect(!workflow.contains("distribute: \"false\""))
        }
    }

    /// The feed's ORIGIN is a wire contract in the same way a channel name is,
    /// and a worse one to get wrong: `SUFeedURL` is baked into each shipped
    /// `Info.plist`, so an installed app polls whatever it was built with
    /// forever. If the app's origin and the publisher's diverge, the app checks
    /// a URL nobody writes to and reports "up to date" for the rest of its life
    /// — silently, since a feed that 404s surfaces nothing on a scheduled check.
    ///
    /// That is not hypothetical: this feed used to live on GitHub Pages, and
    /// taking that site down stranded every install pinned to it. The files
    /// below cannot import each other, so this pins them together. The site
    /// itself (its `SITE_URL` and the Caddyfile's proxy of the feed) is in the
    /// macterm/website repository, whose `check-feed.mjs` pins it to the same
    /// names in main. The `website/` folder of this branch is not the site
    /// any more.
    @Test
    func the_update_feed_and_the_website_name_one_origin() throws {
        let root = repoRoot()
        let infoPlist = try String(
            contentsOf: root.appendingPathComponent("Macterm/Info.plist"),
            encoding: .utf8
        )
        let publishScript = try String(
            contentsOf: root.appendingPathComponent("scripts/publish-appcast.sh"),
            encoding: .utf8
        )

        // The website's own canonical origin is the authority; the app fetches
        // from it and the publisher writes URLs against it.
        let siteURL = "https://macterm.thdxg.dev"
        #expect(infoPlist.contains("<string>\(siteURL)/appcast.xml</string>"))
        #expect(publishScript.contains("SITE_URL=\"\(siteURL)\""))

        // The notes URL keeps its `.html`, which the website's Caddyfile
        // exempts from the redirect that strips the extension everywhere
        // else.
        #expect(publishScript.contains(#"NOTES_REL_PATH="notes/${TAG}.html""#))

        // The repository behind that proxy is the store that the publisher
        // writes and the tip workflow's "already published?" gate reads. Both
        // name it by hand, so a rename on one side either publishes into a
        // branch nobody serves or gates against one nobody writes. Before
        // 2026-11 it was the `appcast` branch of this repository, which is
        // deleted: a push there makes a new branch that nobody serves.
        let tipWorkflow = try String(
            contentsOf: root.appendingPathComponent(".github/workflows/release-tip.yml"),
            encoding: .utf8
        )
        #expect(publishScript.contains(#"FEED_REPOSITORY="macterm/appcast""#))
        #expect(publishScript.contains(#"FEED_BRANCH="main""#))
        #expect(publishScript.contains("github.com/${FEED_REPOSITORY}.git"))
        #expect(tipWorkflow.contains("git fetch --depth=1 https://github.com/macterm/appcast.git main"))
        // The tip channel is main's: a run of this file from the v1 branch
        // would replace main's one tip item in the shared feed.
        #expect(tipWorkflow.contains("github.ref == 'refs/heads/main'"))
    }

    /// v1 is universal and is the only update that an Intel Mac can take after
    /// version 2 (Apple silicon only, `<sparkle:hardwareRequirements>arm64`
    /// in main's items). An item of v1 with that element would strand every
    /// Intel Mac on its installed version.
    @Test
    func the_items_of_v1_name_no_hardware() throws {
        let script = try String(
            contentsOf: repoRoot().appendingPathComponent("scripts/publish-appcast.sh"),
            encoding: .utf8
        )
        #expect(!script.contains("<sparkle:hardwareRequirements>"))
    }

    /// main numbers its tips from the newest tag of any kind, and
    /// v1.34.0-beta.2 is such a tag: a tip of version 2 is `1.34.0-tip.N`
    /// (1.34.0.2.N). A v1 release 1.34.0 (1.34.0.9999) would outrank it, and
    /// an Apple silicon Mac on that tip would get v1 as an update. So no item
    /// of v1 may sort at or above an item of version 2 (an item with
    /// `<sparkle:hardwareRequirements>arm64`).
    @Test(arguments: [
        // v1 version, versions of version 2 in the feed, refused
        ("1.34.0", ["1.34.0.2.1470"], true),
        ("1.34.0-beta.3", ["1.34.0.2.1470"], false),
        ("1.34.0-beta.3", ["1.34.0.2.1470", "1.34.0.3.1471"], true),
        ("1.33.3", ["1.34.0.2.1470"], false),
        ("1.34.0", ["2.0.0.9999", "2.0.1.9999.12"], false),
        ("1.35.0", [], false),
    ])
    func a_v1_item_never_outranks_version_2(v1: String, version2: [String], refused: Bool) throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("v1-floor-\(v1)-\(version2.count)", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func item(_ version: String, arm64: Bool) -> String {
            let hardware = arm64 ? "      <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>\n" : ""
            return "    <item>\n      <sparkle:version>\(version)</sparkle:version>\n" + hardware + "    </item>\n"
        }
        // A v1 item far above the rest: items with no hardware never count.
        let items = [item("9.9.9.9999", arm64: false)] + version2.map { item($0, arm64: true) }
        let feed = folder.appendingPathComponent("appcast.xml")
        try ("<rss>\n  <channel>\n" + items.joined() + "  </channel>\n</rss>\n")
            .write(to: feed, atomically: true, encoding: .utf8)

        let lib = repoRoot().appendingPathComponent("scripts/_lib.sh").path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [
            "-c",
            #"source "$0"; refuse_v1_above_version_2 "$1" "$(sparkle_comparison_version "$2")""#,
            lib, feed.path, v1,
        ]
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        #expect((process.terminationStatus != 0) == refused)
    }

    /// A stable release of v1 bumps the Homebrew cask only while the cask is
    /// on v1 and older. After version 2, the cask stays on version 2: a v1
    /// release that set it back would take version 2 from every Homebrew user.
    /// The cask files here are copies of the shape of `Casks/macterm.rb` in
    /// macterm/homebrew-tap.
    @Test(arguments: [
        // cask version, release version, expected result, expected cask version
        ("1.33.2", "1.34.0", "bumped", "1.34.0"),
        ("1.9.0", "1.10.0", "bumped", "1.10.0"),
        ("1.34.0", "1.34.0", "unchanged", "1.34.0"),
        ("1.34.0", "1.33.3", "unchanged", "1.34.0"),
        ("2.0.0", "1.34.0", "unchanged", "2.0.0"),
        ("2.1.0", "1.35.0", "unchanged", "2.1.0"),
    ])
    func a_v1_release_never_moves_the_cask_off_version_2(
        cask: String, release: String, result: String, after: String
    ) throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("bump-cask-\(cask)-\(release)", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("macterm.rb")
        let oldSHA = String(repeating: "a", count: 64)
        let newSHA = String(repeating: "b", count: 64)
        let arch = cask.hasPrefix("2.") ? "  depends_on arch: :arm64\n" : ""
        try """
        cask "macterm" do
          version "\(cask)"
          sha256 "\(oldSHA)"

          url "https://github.com/macterm/macterm/releases/download/v#{version}/Macterm-#{version}.dmg"
        \(arch)  depends_on macos: :sonoma
        end

        """.write(to: file, atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [
            repoRoot().appendingPathComponent("scripts/bump-cask.sh").path,
            file.path, release, newSHA,
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        let lastLine = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n").last
        #expect(lastLine == result)

        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains("  version \"\(after)\"\n"))
        #expect(text.contains(result == "bumped" ? newSHA : oldSHA))
        // The script never adds or removes the arm64 line.
        #expect(text.contains("depends_on arch: :arm64") == cask.hasPrefix("2."))
    }

    /// `publish-appcast.sh` no longer hardcodes a channel name — it interpolates
    /// `$CHANNEL`, which its callers supply: `release.yml` leaves it unset (so
    /// the script derives `beta` from `PRERELEASE`) and `release-tip.yml` passes
    /// `tip`. So the wire contract is pinned at those two seams instead of at
    /// the item template.
    @Test
    func channel_names_match_the_workflow_literals() throws {
        let script = try String(
            contentsOf: repoRoot().appendingPathComponent("scripts/publish-appcast.sh"),
            encoding: .utf8
        )
        // The item template interpolates the channel rather than naming one.
        #expect(script.contains("<sparkle:channel>'\"${CHANNEL}\"'</sparkle:channel>"))
        // …and beta is the script's own default for a prerelease.
        #expect(script.contains("CHANNEL=\"\(betaUpdateChannel)\""))

        let tipWorkflow = try String(
            contentsOf: repoRoot().appendingPathComponent(".github/workflows/release-tip.yml"),
            encoding: .utf8
        )
        #expect(tipWorkflow.contains("CHANNEL: \(tipUpdateChannel)"))
        // A rolling channel MUST replace its items; appending one per commit to
        // main would grow the feed every updater downloads without bound, and
        // leave items naming DMGs the release has since pruned.
        #expect(tipWorkflow.contains("ROLLING: \"true\""))
    }

    /// Sparkle restricts channel names to letters, numbers, dashes,
    /// underscores, and periods. An invalid name is silently ignored.
    @Test(arguments: [betaUpdateChannel, tipUpdateChannel])
    func channel_name_is_a_valid_sparkle_channel(name: String) {
        let allowed = CharacterSet.alphanumerics
            .union(CharacterSet(charactersIn: "-_."))
        #expect(!name.isEmpty)
        #expect(name.unicodeScalars.allSatisfy { allowed.contains($0) })
    }

    /// With no stored preference the channel comes from the BUILD
    /// (`UpdateChannel.bundleDefault`), and for every build but a tip one that
    /// is stable — so a fresh install of a stable or beta DMG must never see a
    /// prerelease. A wrong default here would push every user onto prereleases
    /// at the next background check.
    @Test
    func update_channel_defaults_to_the_builds_own_channel() throws {
        let defaults = try #require(UserDefaults(suiteName: "macterm.updater-channel-tests.\(UUID().uuidString)"))
        #expect(defaults.string(forKey: Preferences.Keys.updateChannel.name) == nil)
        // Mirrors Preferences.init's read for an unset key.
        let value = defaults.string(forKey: Preferences.Keys.updateChannel.name)
            .flatMap(UpdateChannel.init(rawValue:)) ?? UpdateChannel.bundleDefault
        #expect(value == UpdateChannel.bundleDefault)
        // The test bundle is not a tip build, so that resolves to stable — which
        // also proves an absent/unsubstituted Info.plist value can't strand a
        // user on a prerelease channel.
        #expect(value == .stable)
    }

    /// `MactermUpdateChannel` is written by scripts/build.sh from the version
    /// string via `macterm_update_channel`. Only a tip build stamps `tip`;
    /// a beta stamps `stable`, because a beta sorts BELOW the stable release of
    /// the same X.Y.Z and so can never dead-end the way a tip would.
    @Test(arguments: [
        ("1.24.2", "stable"),
        ("1.24.2-beta.3", "stable"),
        ("1.24.2-tip.7", "tip"),
        ("0.0.0", "stable"),
    ])
    func bundle_channel_stamp_is_tip_only_for_tip_builds(version: String, expected: String) throws {
        #expect(try runLibHelper("macterm_update_channel", version) == expected)
        #expect(UpdateChannel(rawValue: expected) != nil)
    }

    /// An unrecognized persisted value (hand-edited defaults, or a case removed
    /// in a later version) must fall back rather than stranding the user on a
    /// channel that no longer exists.
    @Test
    func unknown_persisted_channel_falls_back() {
        #expect((UpdateChannel(rawValue: "nightly") ?? .stable) == .stable)
    }

    @Test
    func selecting_a_channel_round_trips() {
        let prior = Preferences.shared.updateChannel
        defer { Preferences.shared.updateChannel = prior }

        for channel in UpdateChannel.allCases {
            Preferences.shared.updateChannel = channel
            #expect(Preferences.shared.updateChannel == channel)
        }
    }

    /// The picker persists `rawValue`, and `beta`'s raw value doubles as the
    /// Sparkle channel name — so a case rename would silently change both the
    /// stored preference and the wire value.
    @Test
    func channel_raw_values_are_the_persisted_and_wire_contract() {
        #expect(UpdateChannel.stable.rawValue == "stable")
        #expect(UpdateChannel.beta.rawValue == "beta")
        #expect(UpdateChannel.tip.rawValue == "tip")
        #expect(betaUpdateChannel == UpdateChannel.beta.rawValue)
        #expect(tipUpdateChannel == UpdateChannel.tip.rawValue)
        // Three channels ship; adding one needs a publisher passing its CHANNEL
        // and a `sparkle_comparison_version` mapping that orders it.
        #expect(UpdateChannel.allCases.count == 3)
    }

    /// Stable items must carry NO channel element — an item tagged with any
    /// channel is invisible to default updaters, so accidentally channel-tagging
    /// a stable release would silently cut off every user on the default
    /// channel. The script refuses that combination outright.
    @Test
    func publish_script_tags_only_prereleases() throws {
        let script = try String(
            contentsOf: repoRoot().appendingPathComponent("scripts/publish-appcast.sh"),
            encoding: .utf8
        )
        // A channel on a non-prerelease is a hard error, not a silent tag.
        #expect(script.contains(#"if [[ -n "$CHANNEL" && "$PRERELEASE" != "true" ]]; then"#))
        // The channel element is emitted only when a channel is actually set…
        #expect(script.contains(#"if [[ -n "$CHANNEL" ]]; then"#))
        // …and the item template interpolates it rather than hardcoding it.
        #expect(script.contains("${CHANNEL_LINE}"))
    }

    // MARK: - Version ordering

    /// `sparkle_comparison_version` (scripts/_lib.sh) maps a marketing version
    /// to the 4-component string Sparkle actually ORDERS by. The mapping is
    /// exercised through the real shell helper — a Swift reimplementation here
    /// would pass while the shipped script drifted.
    ///
    /// Why the mapping exists at all: `SUStandardVersionComparator` treats a
    /// `-beta.N` suffix as insignificant, ranking `0.9.0-beta.1 == 0.9.0`. Left
    /// raw, beta→beta and beta→stable updates would silently never appear.
    @Test(arguments: [
        ("1.8.0", "1.8.0.9999"),
        ("0.9.0-beta.1", "0.9.0.1"),
        ("0.9.0-beta.10", "0.9.0.10"),
        ("0.0.0", "0.0.0.9999"),
        // Tip keeps the stable sentinel and appends the commit count, so it
        // sorts ABOVE the stable release it was built on top of.
        ("1.24.2-tip.1", "1.24.2.9999.1"),
        ("1.24.2-tip.42", "1.24.2.9999.42"),
    ])
    func comparison_version_mapping(input: String, expected: String) throws {
        #expect(try runComparisonHelper(input) == expected)
    }

    /// The ordering the whole scheme exists to produce, asserted through
    /// Sparkle's own comparator rather than by eyeballing the strings.
    @Test
    func betas_sort_below_their_stable_and_among_themselves() throws {
        let cmp = SUStandardVersionComparator()
        func version(_ v: String) throws -> String {
            try runComparisonHelper(v)
        }

        // beta 1 < beta 2 < beta 10 < stable 0.9.0 < stable 1.0.0
        let ordered = try [
            version("0.9.0-beta.1"),
            version("0.9.0-beta.2"),
            version("0.9.0-beta.10"),
            version("0.9.0"),
            version("1.0.0"),
        ]
        for (lower, higher) in zip(ordered, ordered.dropFirst()) {
            #expect(
                cmp.compareVersion(lower, toVersion: higher) == .orderedAscending,
                "\(lower) should sort below \(higher)"
            )
        }
    }

    /// The sentinel must not be `.0`: the comparator ranks `0.9.0.0.9 > 0.9.0`,
    /// so padding stable with fewer components than beta inverts the order.
    /// Guards against someone "simplifying" 9999 away.
    @Test
    func stable_sentinel_outranks_every_beta_component() throws {
        let cmp = SUStandardVersionComparator()
        let stable = try runComparisonHelper("0.9.0")
        let highestBeta = try runComparisonHelper("0.9.0-beta.9998")
        #expect(cmp.compareVersion(highestBeta, toVersion: stable) == .orderedAscending)
    }

    /// The ordering the tip channel depends on, asserted through Sparkle's own
    /// comparator rather than by eyeballing the strings.
    ///
    /// A tip build must rank ABOVE the stable release it sits on top of (it is
    /// strictly newer code), and BELOW the next stable — otherwise a tip
    /// follower is offered a downgrade to older code, or never leaves tip.
    @Test
    func tip_sorts_above_its_base_stable_and_below_the_next() throws {
        let cmp = SUStandardVersionComparator()
        func version(_ v: String) throws -> String {
            try runComparisonHelper(v)
        }

        // stable 1.24.2 < tip.1 < tip.2 < tip.10 < stable 1.25.0 < its tip.1
        let ordered = try [
            version("1.24.2"),
            version("1.24.2-tip.1"),
            version("1.24.2-tip.2"),
            version("1.24.2-tip.10"),
            version("1.25.0"),
            version("1.25.0-tip.1"),
        ]
        for (lower, higher) in zip(ordered, ordered.dropFirst()) {
            #expect(
                cmp.compareVersion(lower, toVersion: higher) == .orderedAscending,
                "\(lower) should sort below \(higher)"
            )
        }
    }

    /// The base-bump case, called out separately because it is the one that
    /// makes the whole scheme monotonic: the commit count RESTARTS at 1 under a
    /// higher base, and that restarted count must still outrank a large count
    /// under the previous base. It holds only because X.Y.Z is compared first.
    @Test
    func a_restarted_tip_count_still_outranks_the_previous_base() throws {
        let cmp = SUStandardVersionComparator()
        let old = try runComparisonHelper("1.24.2-tip.9998")
        let new = try runComparisonHelper("1.25.0-tip.1")
        #expect(cmp.compareVersion(old, toVersion: new) == .orderedAscending)
    }

    // MARK: - Tip version derivation

    /// `macterm_tip_version` must pick the newest `vX.Y.Z` tag as its base — and
    /// the two tags it MUST ignore are exactly the ones a naive `git describe`
    /// or `--sort=-v:refname` would hand back: the rolling `tip` tag (which
    /// release-tip.yml force-moves onto HEAD, so it is always the *closest* tag)
    /// and a `vX.Y.Z-beta.N` prerelease. Either would make the version
    /// unparseable by `sparkle_comparison_version` or non-monotonic.
    @Test
    func tip_version_ignores_the_tip_tag_and_beta_tags() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("macterm-tip-version-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let lib = repoRoot().appendingPathComponent("scripts/_lib.sh").path
        // The runner's own git configuration (signing, hooks, a default
        // branch) must not reach this repository. A real git comes first in
        // PATH: /usr/bin/git is the xcrun shim, and it fails when the selected
        // Xcode and xcode-select disagree (the xcode-27 runner image).
        let script = """
        set -e
        for dir in /opt/homebrew/bin /usr/local/bin "${DEVELOPER_DIR:-/nonexistent}/usr/bin"; do
            if [ -x "$dir/git" ]; then PATH="$dir:$PATH"; break; fi
        done
        export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
        export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t
        export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
        git init -q -b main .
        git commit -q --allow-empty -m one
        git tag v1.9.0
        git commit -q --allow-empty -m two
        git tag v1.10.0
        git commit -q --allow-empty -m three
        git commit -q --allow-empty -m four
        # Both of these are newer and closer than v1.10.0, and both must lose.
        git tag v1.11.0-beta.1
        git tag -f tip
        source \(lib)
        macterm_tip_version
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", script]
        process.currentDirectoryURL = dir
        let pipe = Pipe()
        process.standardOutput = pipe
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let errorText = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let version = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // A thrown error reaches the CI log in full, where a comment on
        // #expect does not.
        if process.terminationStatus != 0 {
            throw ScriptFailure(text: "exit \(process.terminationStatus): \(errorText)")
        }
        // v1.10.0 (not v1.9.0 — version sort, not lexical) plus the two commits
        // on top of it.
        #expect(version == "1.10.0-tip.2")
        // And the result must round-trip through the comparison mapping.
        #expect(try runComparisonHelper(version) == "1.10.0.9999.2")
    }

    private struct ScriptFailure: Error, CustomStringConvertible {
        let text: String
        var description: String { text }
    }

    /// Runs the real `sparkle_comparison_version` from scripts/_lib.sh.
    private func runComparisonHelper(_ version: String) throws -> String {
        try runLibHelper("sparkle_comparison_version", version)
    }

    @Test
    func each_channel_says_what_following_it_gets() {
        let summaries = UpdateChannel.allCases.map(\.summary)
        #expect(Set(summaries).count == UpdateChannel.allCases.count, "the caption changes with the picker")
        #expect(UpdateChannel.tip.summary.contains("get no release tests"))
    }

    /// Runs a function from the real scripts/_lib.sh, so a test can never pass
    /// against a Swift reimplementation while the shipped script drifts.
    private func runLibHelper(_ function: String, _ argument: String) throws -> String {
        let lib = repoRoot().appendingPathComponent("scripts/_lib.sh").path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", "source \(lib); \(function) \(argument)"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func repoRoot() -> URL {
        // #filePath is <repo>/MactermTests/App/UpdaterChannelTests.swift
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }
}
