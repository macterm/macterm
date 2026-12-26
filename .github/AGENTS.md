# CI, releases and the website

This file loads when you work in `.github/`. The root `AGENTS.md` has the build, the architecture and the conventions.

## Runners and required checks

Every macOS job that builds the app runs on `xcode-27` (macOS 27), except `Test / Smoke`. `Measure Session Layer (macOS)` runs on `macos-26`, because it builds nothing and `macos-15` runners are often not available. The server jobs (`server-build.yml`, `Test (macOS)` of `server.yml`) run on `macos-26` with Xcode 26.3, because zig cannot link with Xcode 26.4 or later (zig#31658). **Runners are chosen by cost.** Every macOS job runs on GitHub-hosted runners, which are free for this public repository. Blacksmith bills a macOS minute 20 times a 2 vCPU Linux minute and has no macOS runner under 6 vCPU: Unit, End-to-End and Release Build there cost about $900 a month at the volume of 2026-11 (about 300 full Test runs a week), for checks about twice as fast. Linux jobs run on Blacksmith's 2 vCPU runners, except the two Linux server tests (4 vCPU, because Zig uses every core) and Measure Session Layer (Linux) (GitHub, for netem). The ghostty fork runs on GitHub-hosted runners.

**Format and Lint run on Linux** (issue 1242), on Blacksmith's 2 vCPU runners. They build nothing, and a job that waits for an `xcode-27` runner is cancelled after 15 minutes. Each job installs only its own tool (`install_args` of `mise-action`, `MISE_TASK_RUN_AUTO_INSTALL=false`), because `mise.toml` also has tools for the Mac only. The two tasks set `shell = "bash -c -o errexit"`, because mise runs a task with `sh`, and that is dash on Ubuntu.

- **Lint runs in the `swift` image of the Swift of the pinned Xcode** (`container:` of the job). SwiftLint on Linux needs the SourceKit of a Swift toolchain, and with no SourceKit it stops with a fatal error. Change the image when the pinned Xcode changes its Swift.
- **The two systems find the same faults** (measured 2026-12-26, SwiftLint 0.63.3, SwiftFormat 0.61.1, Swift 6.4.4): the triggering examples of each enabled SwiftLint rule gave the same 1,679 findings, and the examples of the SwiftFormat rules gave the same 535.
- **One difference: `ignores_urls` of `line_length`.** On macOS, the URL detector of Foundation (NSDataDetector) also reads text such as `binding.id` as a URL (`.id` is a domain), and the rule leaves that text out of the count. Linux counts it. Thus Linux finds some long lines that the Mac does not find. We found no case of the opposite.

`Release Build`, `Smoke (macos-26)` and `Smoke (macos-15)` are required checks on main, next to `Format`, `Lint` and `Unit`. **`Release Build` and the Smoke checks run only on a push to main.** On a pull request they skip, and a skipped job passes a required check. A Release failure therefore shows after the merge, and `release-tip.yml` does not ship that commit, because it gates on the Test run of the commit. **The Smoke checks are two jobs, not a matrix.** A matrix job that its `if:` skips reports its unexpanded name (`Smoke (${{ matrix.runner }})`). A required check with the expanded name then never reports, and a pull request can never merge. The server checks of `server.yml` (`Test (macOS)`, `Test (Linux x86_64)` and `Test (Linux aarch64)`) are required on main only, in the ruleset `Main Checks`, because `v1` has no `server.yml`. They are a matrix, so they skip at step level. The workflow starts on every pull request, and the Linux job `Detect Changes` finds the server changes. When no server file changed, each step of a Test job skips, and the job runs on a 2 vCPU Linux runner. Thus a pull request with no server change takes no macOS runner for the server checks. `server-build.yml` takes no macOS runner when the `server-prebuilt` release has the build of the key.

**`End-to-End` runs on a push to main that changes the app, and on a pull request that changes the suite** (the `e2e` area of `.github/path-areas`: `scripts/e2e/`, `scripts/_harness.py`, `scripts/e2e.sh` and `test.yml`). Thus a new or changed e2e test runs before it merges. **It is a required check on main**, in the ruleset `Main Checks`. It is not in `Branch Rules`, because that ruleset also covers `v1`, where the job is `End-to-end`. A failure stops the merge. A pull request that skips it passes the check. A pull request that changes only the app skips it: the job takes one more `xcode-27` runner for about 5 minutes (2026-11-30). An app change that breaks e2e shows in the run of the push, and `release-tip.yml` does not ship that commit.

**One table decides what a commit changed.** `.github/path-areas` lists the path areas (`app`, `extensions`, `e2e`, `style`, `server`, `bench`, `docs`, `vm`), and `scripts/changed-areas.sh` reads it in every workflow: the merge commit against its first parent on a pull request, and every area for any other event. On a push to `main`, the base is the commit of the newest run of the same workflow that passed, not the commit before the push. Thus the run of the next commit also checks the changes of a cancelled commit. Two API calls find that base (`actions: read` on the job `Detect Changes`). If no run passed, if a call fails or if the base is not an ancestor, every area is set. A change to the table or the script sets every area. Do not add a `paths:` trigger or a filter of a workflow's own. **Every job that builds the app starts with `.github/actions/app-setup`**: mise, the pinned Xcode, the GhosttyKit cache, the `server` artifact and setup.

## The website

The site at `macterm.thdxg.dev` (landing page, docs, changelog, and the proxy of the update feed) is the `macterm/website` repository. This repository keeps what the site renders and serves:

- `assets/`: the JSON schemas and the icons. The demo clips are in `macterm/website`.
  - **The schemas are served at `https://macterm.thdxg.dev/schemas/<name>.schema.json`.** That is the `$id`, and the `$schema` line that the app writes. The website build copies the files from here, so this folder stays their one source and the unit tests keep reading it.
  - **The old address `https://raw.githubusercontent.com/macterm/macterm/main/assets/<name>.schema.json` must keep answering.** Files that users and the extensions of the repository wrote name it. Never delete or rename a schema file here. `panels.schema.json` stays for the `panels.yaml` files of the time before cards (issue 0964), next to `cards.schema.json`. The extensions keep the old line, because a change to a file of an extension makes each installed copy look outdated.

The docs pages (`docs/*.md`) are in `macterm/website`, with the site that renders them. The site build checks out this repository at `main` and reads `assets/` from it.

- **A feature and its docs are two PRs.** The docs PR goes to `macterm/website`, and you file it with the feature PR. The feature PR names the docs PR, and the docs PR names the feature PR. A feature that needs no docs change says so in its PR text. Merge the docs PR with the feature PR.
- **Three unit test suites read the docs pages**: `DocsLinkTests` (each Settings help button finds its heading), `TextFileDefaultsTests` (the table of file types) and `CustomPaletteFileTests` (each captioned example reads through the validator). They read `docs/` of a checkout of `macterm/website` (`WebsiteDocs`): `MACTERM_WEBSITE_DIR`, else `./website` in this checkout (git ignores it). **Without a checkout, a test is off with a message. On CI (`CI` is set) it fails**, so a missing checkout never passes. A local run without `./website` therefore does not cover the docs checks. The Unit job of `test.yml` checks out the website branch with the name of the PR branch if there is one, else `main`. A PR in the website repository calls `docs-tests.yml` with its own commit and an `app_ref` (the branch of the app change that goes with it, default `main`), which runs only these three suites. Use the same branch name in both repositories.

- **`website-dispatch.yml` starts the site build.** It sends a `repository_dispatch` (`macterm-content`) to `macterm/website` on a push to `main` that changes `assets/**`, and on a release that a person publishes, edits or deletes. Events that `GITHUB_TOKEN` raises start no runs, so a release that a workflow publishes does not start a build. The dispatch uses a token of the org's `macterm-ci` GitHub App (org variable `MACTERM_APP_CLIENT_ID`, org secret `MACTERM_APP_PRIVATE_KEY`), for `macterm/website` only.
- **`Docs / Site Build` runs the site build on a pull request that changes `assets/**`**, against `macterm/website` at `main`. An asset that breaks the build fails here, before it reaches `main`.

## The GhosttyKit pin

A weekly auto-PR changes the GhosttyKit pin (`.github/workflows/bump-ghosttykit.yml`). It opens the PR with a token of the org's `macterm-ci` GitHub App (org variable `MACTERM_APP_CLIENT_ID`, org secret `MACTERM_APP_PRIVATE_KEY`), so that CI runs on it. It attaches an API review from `scripts/ghosttykit-api-diff.sh`. Read the section "renumbered enum constants" in that report. Swift imports enum constants by name, so a new constant in the middle of an enum compiles with no error.

## Releasing

Macterm updates itself with Sparkle. `SUFeedURL` is `https://macterm.thdxg.dev/appcast.xml`. The Caddyfile of the `macterm/website` repository serves it straight from the `main` branch of the `macterm/appcast` repository, which is a store and not a site. `FEED_REPOSITORY` and `FEED_BRANCH` in `scripts/publish-appcast.sh`, the fetch in `release-tip.yml` and the proxy rewrite in the Caddyfile name it. The feed lived on the orphan `appcast` branch of this repository until 2026-11. That branch was deleted on 2026-12-11, after the tip releases had published to the new repository for a month. `UpdaterChannelTests` pins the two files in this repository, and `check-feed.mjs` of macterm/website pins its Caddyfile and `SITE_URL` to them. A build that a pushed tag starts releases through `release.yml`. `release.yml`, `release-tip.yml` and `Test / Release Build` share one build recipe, `.github/actions/build-release`.

Secrets:

- `SPARKLE_ED_PUBLIC_KEY` and `SPARKLE_ED_PRIVATE_KEY`.
- The org secret `MACTERM_APP_PRIVATE_KEY` and the org variable `MACTERM_APP_CLIENT_ID` of the `macterm-ci` GitHub App. The jobs that write to another repository (the cask bump to `macterm/homebrew-tap`, the GhosttyKit bump PR, the website dispatch). The push of `publish-appcast.sh` to `macterm/appcast` uses it too, so the app is the commit author. These jobs take a short-lived token of it from `actions/create-github-app-token`, for the repositories that they write (`macterm` and `appcast` for a publish). No workflow uses a personal access token.
- `MACTERM_SIGNING_CERT_P12` and `MACTERM_SIGNING_CERT_PASSWORD`. This is a stable self-signed certificate. It keeps TCC grants across updates. **Back up the private key and the certificate**. If you lose either one, users are stranded.

The release notes come from the generator of GitHub (`.github/release.yml`). A person chooses the version number. The `/release` skill walks through the ceremony. The recipe for the certificate is in the git history of the root `AGENTS.md`.

- **The website's `/changelog` shows the notes of every stable release** (`releases.mjs` of macterm/website, rendered by its `build-docs.mjs`). The GitHub release is the only copy of the notes. An edit there reaches the page at the next site build. `website-dispatch.yml` starts that build for each release that a person publishes, edits or deletes. The page links `#123` and `@user` itself and drops HTML comments, so write the notes in the same Markdown as before.

- **There are three Sparkle channels and one feed**. A prerelease item carries `<sparkle:channel>beta|tip</sparkle:channel>`. Settings → Updates → Channel opts in (`Preferences.updateChannel`, the raw values are the wire names). A channel on an item that is not a prerelease is a hard error in `publish-appcast.sh`. Homebrew stays stable-only.
- **Read the prerelease flag live** (the job `flag`, through `gh release view`). Never read it from `github.event.release.prerelease`. The payload is frozen at dispatch, and an edit does not fire the event again. Job outputs are strings. Compare with `== 'false'`.
- **Version ordering** (`sparkle_comparison_version` in `_lib.sh`):
  - `0.9.0-beta.1` becomes `0.9.0.1`.
  - Stable `1.8.0` becomes `1.8.0.9999`.
  - `build.sh` and `publish-appcast.sh` must both use it.
  - It refuses a tip name. A tip's comparison version comes from `macterm_tip_version`.
- **The tip version** (`macterm_tip_version` in `_lib.sh`) gives the name and the comparison version of a tip on one line.
  - `release-tip.yml` and `Test / Release Build` pass the comparison version to `build.sh` as `BUILD_NUMBER`, through the `build-number` input of `build-release`. That action checks that `CFBundleVersion` is the same value.
  - `release-tip.yml` also passes it to `publish-appcast.sh` as `COMPARISON_VERSION`.
  - The base is the newest release tag of any kind (`vX.Y.Z` or `vX.Y.Z-beta.N`). A tip that has the commits of a beta must sort above that beta. Otherwise a beta user who selects Tip gets no update (2026-12-02).
  - The name is X.Y.Z of the base, then `-tip.` and `git rev-list --count HEAD`: `1.34.0-tip.1177`. It has no beta in it (Ethan, 2026-12-02).
  - The comparison version is the comparison version of the base, then N: `1.34.0.2.1177` on `v1.34.0-beta.2`, `1.34.0.9999.1190` on `v1.34.0`. A tip sorts above its base and below the next release, so a tip user who selects Stable or Beta gets the next release of that channel.
  - N is the count of all commits, not the count since the base. It never restarts, so the tip never goes down at a beta tag or at the stable cut.
  - The tags are ordered by their comparison versions. The rolling `tip` tag breaks `git describe`. Git's version sort puts `v1.34.0-beta.2` above `v1.34.0`.
- **Tip channel** (`release-tip.yml`).
  - `test.yml`, `checks.yml` and `server.yml` group a push by its ref, with `cancel-in-progress: true`. A push to main therefore cancels the runs of older main commits, as on a pull request.
  - A commit gets a tip build when its Test run passed and its Checks run passed (Checks polled). An older commit gets one only when its Test run passed before the next push. A cancelled Checks run skips the commit.
  - The build publishes to ONE permanent prerelease that Macterm edits in place.
  - The rolling `tip` tag moves **last**, as the commit point.
  - The build job is in one concurrency group with `cancel-in-progress: true`. A newer commit that passed the gate replaces an older build. The setting is at job level, so that a commit that is red, or that only changes docs, cannot cancel a good build. The gate skips a commit when a newer commit already passed Test and Checks, because Test runs finish out of order.
  - There is one tip item in the appcast. Macterm keeps the newest 3 DMGs.
  - The check for staleness asks if the `tip` tag is an ancestor of the built commit. It never compares against HEAD of main.
  - **Macterm never builds a version again that is already in the appcast**. A run whose tag push failed has shipped everything else. A re-run for the same commit would `--clobber` the DMG with new bytes, while `publish-appcast.sh` keeps the old signature for the equal version. The build job therefore first reads `appcast.xml` from `macterm/appcast`. If the version is there, it only moves the tag.
  - `build.sh` bakes `MactermUpdateChannel` into `Info.plist`. A tip build that you install by hand therefore uses the tip channel by default. Beta stamps `stable`.
- `release.yml` skips itself for `ref_name == 'tip'`.
- **GitHub Pages is retired, and the `gh-pages` branch with it**. The feed was at thdxg.github.io/macterm/appcast.xml before 1.26.0. An install from before that version asks that URL for ever, gets a 404 and reports no update. Such an install updates only by hand.
- **Never delete `macterm/appcast` or its `main` branch**. `publish-appcast.sh` creates a missing `main` again as an empty orphan (it cannot make a missing repository), and the feed then names only the one release that it publishes. Every other channel is empty until its next publish. The 2026-10-29 deletion of `gh-pages` lost every item in this way, and the branch was rebuilt from a local clone.
