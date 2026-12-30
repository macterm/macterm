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
        // recipe refuses the placeholder.
        let buildRecipe = try String(
            contentsOf: root.appendingPathComponent(".github/actions/build-release/action.yml"),
            encoding: .utf8
        )
        let releaseWorkflows = try [".github/workflows/release.yml", ".github/workflows/tip-build.yml"].map {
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
    /// macterm/website repository, whose `check-feed.mjs` pins it to these
    /// same files.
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
        // else. check-feed.mjs of macterm/website reads this line.
        #expect(publishScript.contains(#"NOTES_REL_PATH="notes/${TAG}.html""#))

        // The repository behind that proxy is the store the publisher writes and
        // the tip channel's "already published?" check reads. All three name
        // it by hand, so a rename on one side either publishes into a branch
        // nobody serves or gates against one nobody writes.
        let library = try String(contentsOf: root.appendingPathComponent("scripts/_lib.sh"), encoding: .utf8)
        #expect(publishScript.contains(#"FEED_REPOSITORY="macterm/appcast""#))
        #expect(publishScript.contains(#"FEED_BRANCH="main""#))
        #expect(library.contains("git fetch --depth=1 https://github.com/macterm/appcast.git main"))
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

    /// The main program of the app is arm64 only, so an Intel Mac must never
    /// get the update.
    /// Sparkle on an Intel Mac skips an item that has this limit (issue 1437).
    /// While the project builds for arm64 only, every item needs it: the one
    /// template serves stable, beta and tip.
    @Test
    func the_appcast_keeps_an_arm64_app_from_intel_macs() throws {
        let root = repoRoot()
        let project = try String(contentsOf: root.appendingPathComponent("project.yml"), encoding: .utf8)
        #expect(project.contains("\n    ARCHS: arm64\n"))
        let script = try String(
            contentsOf: root.appendingPathComponent("scripts/publish-appcast.sh"),
            encoding: .utf8
        )
        let items = script.components(separatedBy: "    <item>\n").dropFirst()
        #expect(items.count == 1)
        for item in items {
            let end = try #require(item.range(of: "    </item>\n"))
            #expect(item[..<end.lowerBound].contains("\n      <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>\n"))
        }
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
    func update_channel_defaults_to_the_builds_own_channel() {
        let defaults = IsolatedDefaults.make()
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
        ("1.34.0-tip.1177", "tip"),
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
    ])
    func comparison_version_mapping(input: String, expected: String) throws {
        #expect(try runComparisonHelper(input) == expected)
    }

    /// A tip name does not say if the tip is built on a beta, so the helper
    /// refuses it (no output): a tip's comparison version comes only from
    /// `macterm_tip_version`.
    @Test(arguments: ["1.34.0-tip.1177", "1.24.2-tip.7"])
    func comparison_version_refuses_a_tip_name(input: String) throws {
        let lib = repoRoot().appendingPathComponent("scripts/_lib.sh").path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", "source \(lib) && sparkle_comparison_version \(input)"]
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let printed = output.fileHandleForReading.readDataToEndOfFile()
        let errorText = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 1)
        #expect(printed.isEmpty)
        #expect(errorText.contains("is a tip"))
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

    // MARK: - Tip version derivation

    /// `macterm_tip_version` against the tag states of real releases, built
    /// one commit at a time in a scratch repository. Each line is the name and
    /// the comparison version of HEAD at that point.
    ///
    /// The base is the newest release of ANY kind by comparison version: the
    /// tags it must not pick are the rolling `tip` tag (release-tip.yml
    /// force-moves it onto HEAD, so `git describe` returns it), `v1.9.0`
    /// (lexically above `v1.33.2`) and `v1.34.0-beta.2` once `v1.34.0` exists
    /// (git's version sort ranks a `-beta` suffix above the bare version).
    @Test
    func tip_version_follows_the_newest_release_of_any_kind() throws {
        let tips = try tipScenario()
        #expect(tips.map(\.name) == [
            "1.33.2-tip.3",
            "1.34.0-tip.4",
            "1.34.0-tip.5",
            "1.34.0-tip.6",
            "1.34.1-tip.7",
        ])
        #expect(tips.map(\.comparison) == [
            "1.33.2.9999.3",
            "1.34.0.2.4",
            "1.34.0.2.5",
            "1.34.0.9999.6",
            "1.34.1.9999.7",
        ])
        for tip in tips {
            #expect(try runLibHelper("macterm_update_channel", tip.name) == "tip")
        }
    }

    /// The order across those tag states, through Sparkle's own comparator,
    /// with the real comparison versions of the tips. Each tip is above every
    /// release whose code it has, and the tips never go down on main.
    /// `1.33.2.9999.360` is the tip that was installed when the base was the
    /// newest stable release only: it must update to the first tip on the beta.
    @Test
    func tips_stay_monotonic_across_a_beta_the_stable_cut_and_a_hotfix() throws {
        let tips = try tipScenario().map(\.comparison)
        let ordered = try [
            runComparisonHelper("1.33.2"),
            tips[0],
            "1.33.2.9999.360",
            runComparisonHelper("1.34.0-beta.2"),
            tips[1],
            tips[2],
            runComparisonHelper("1.34.0-beta.3"),
            runComparisonHelper("1.34.0"),
            tips[3],
            runComparisonHelper("1.34.1"),
            tips[4],
            runComparisonHelper("1.35.0-beta.1"),
        ]
        let cmp = SUStandardVersionComparator()
        for (lower, higher) in zip(ordered, ordered.dropFirst()) {
            #expect(
                cmp.compareVersion(lower, toVersion: higher) == .orderedAscending,
                "\(lower) should sort below \(higher)"
            )
        }
    }

    /// A user on a tip built on a beta who goes back to the Stable or the
    /// Beta channel must be offered the next release of that channel.
    @Test
    func a_tip_on_a_beta_sorts_below_the_next_beta_and_its_stable() throws {
        let tipOnBeta = try tipScenario()[2].comparison
        let cmp = SUStandardVersionComparator()
        for next in ["1.34.0-beta.3", "1.34.0"] {
            #expect(try cmp.compareVersion(tipOnBeta, toVersion: runComparisonHelper(next)) == .orderedAscending)
        }
    }

    /// The comparison version of a tip reaches the bundle and the appcast from
    /// the one call in each workflow, never from the name.
    @Test
    func the_tip_comparison_version_reaches_the_bundle_and_the_appcast() throws {
        func read(_ path: String) throws -> String {
            try String(contentsOf: repoRoot().appendingPathComponent(path), encoding: .utf8)
        }
        let tipWorkflow = try read(".github/workflows/release-tip.yml")
        let tipBuild = try read(".github/workflows/tip-build.yml")
        #expect(tipBuild.contains(#"TIP="$(macterm_tip_version)""#))
        #expect(tipBuild.contains(#"read -r VERSION COMPARISON <<< "$TIP""#))
        #expect(tipBuild.contains("build-number: ${{ steps.version.outputs.comparison }}"))
        #expect(tipWorkflow.contains("COMPARISON_VERSION: ${{ needs.build.outputs.comparison }}"))
        let recipe = try read(".github/actions/build-release/action.yml")
        #expect(recipe.contains("BUILD_NUMBER: ${{ inputs.build-number }}"))
        #expect(try read("scripts/build.sh").contains(#"CURRENT_PROJECT_VERSION="$BUILD_NUMBER""#))
        #expect(try read("scripts/publish-appcast.sh").contains("<sparkle:version>${COMPARISON_VERSION}</sparkle:version>"))
    }

    /// The two Smoke jobs test the DMG of the tip build, and the publish does
    /// not wait for them (issue 1439). A run that uploaded no DMG skips them.
    @Test
    func the_smoke_jobs_test_the_tip_dmg_and_hold_back_no_publish() throws {
        func read(_ path: String) throws -> String {
            try String(contentsOf: repoRoot().appendingPathComponent(path), encoding: .utf8)
        }
        let workflow = try read(".github/workflows/release-tip.yml")
        for runner in ["macos-26", "macos-15"] {
            let parts = workflow.components(separatedBy: "\n  smoke-\(runner):\n")
            try #require(parts.count == 2)
            let job = try #require(parts[1].components(separatedBy: "\n  smoke-").first)
            #expect(job.contains("name: Smoke (\(runner))"))
            #expect(job.contains("needs: build\n    if: needs.build.outputs.dmg == 'true'"))
            #expect(job.contains("runs-on: \(runner)"))
            #expect(job.contains("name: dmg"))
            #expect(job.contains("run: scripts/older-macos-smoke.sh build/Macterm.app"))
            #expect(!job.contains("concurrency:"))
        }
        let publish = try #require(workflow.components(separatedBy: "\n  publish:\n").last?
            .components(separatedBy: "\n  smoke-").first)
        #expect(publish.contains("needs: build\n"))
        let tipBuild = try read(".github/workflows/tip-build.yml")
        #expect(tipBuild.contains("value: ${{ jobs.build.outputs.dmg }}"))
        #expect(tipBuild.contains("dmg: ${{ steps.upload.outcome == 'success' }}"))
        // No pull request builds the Release app.
        #expect(try !read(".github/workflows/test.yml").contains("build-release"))
    }

    /// A newer push cancels a tip build and never a publish. A cancel between
    /// the upload of the DMG and the push of the appcast leaves a DMG that the
    /// feed does not name.
    @Test
    func a_newer_push_cancels_a_tip_build_and_never_a_publish() throws {
        let workflow = try String(
            contentsOf: repoRoot().appendingPathComponent(".github/workflows/release-tip.yml"),
            encoding: .utf8
        )
        let parts = workflow.components(separatedBy: "\n  publish:\n")
        try #require(parts.count == 2)
        #expect(parts[0].contains(
            "group: release-tip-build\n      cancel-in-progress: ${{ github.run_attempt == 1 }}"
        ))
        #expect(parts[1].contains("group: release-tip\n      cancel-in-progress: false\n      queue: max"))
        #expect(!workflow.contains("\nconcurrency:"))
        // The check that counts is in the publish job, and an appcast that does
        // not read (status 2) stops it.
        #expect(parts[1].contains(#"appcast_has_version "$COMPARISON" || status=$?"#))
        #expect(parts[1].contains("could not read the appcast; publishing nothing\" >&2\n              exit 1"))
    }

    private struct TipVersion {
        let name: String
        let comparison: String
    }

    /// A beta of a newer minor, the stable cut of that minor, and a hotfix tag
    /// off a side branch, with the tip version after each.
    private func tipScenario() throws -> [TipVersion] {
        try runTipVersionScenario("""
        git commit -q --allow-empty -m 1
        git tag v1.9.0
        git commit -q --allow-empty -m 2
        git tag v1.33.2
        git commit -q --allow-empty -m 3
        macterm_tip_version
        # A beta of a newer minor.
        git commit -q --allow-empty -m 4
        git tag v1.34.0-beta.2
        git tag -f tip >/dev/null
        macterm_tip_version
        git commit -q --allow-empty -m 5
        macterm_tip_version
        # The stable cut of that minor.
        git commit -q --allow-empty -m 6
        git tag v1.34.0
        macterm_tip_version
        # A hotfix tag off a side branch: main does not contain it.
        git checkout -q -b hotfix v1.34.0
        git commit -q --allow-empty -m hotfix
        git tag v1.34.1
        git checkout -q main
        git commit -q --allow-empty -m 7
        macterm_tip_version
        """).map { line in
            let parts = line.split(separator: " ").map(String.init)
            return TipVersion(name: parts.first ?? "", comparison: parts.count == 2 ? parts[1] : "")
        }
    }

    /// Runs `script` with the real scripts/_lib.sh sourced, in a new git
    /// repository, and returns its output lines.
    private func runTipVersionScenario(_ scenario: String) throws -> [String] {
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
        source \(lib)
        \(scenario)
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

        // A thrown error reaches the CI log in full, where a comment on
        // #expect does not.
        if process.terminationStatus != 0 {
            throw ScriptFailure(text: "exit \(process.terminationStatus): \(errorText)")
        }
        return String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .map(String.init)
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
