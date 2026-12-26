#!/usr/bin/env bash
# Shared helpers for macterm scripts

# Spinner that runs a command with a loading message.
# Output is hidden on success. On failure, stderr is printed.
# Usage: run_step "Building release..." swift build -c release
run_step() {
  local msg="$1"
  shift
  local frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
  local i=0 pid logfile

  logfile=$(mktemp)
  "$@" > "$logfile" 2>&1 &
  pid=$!

  while kill -0 "$pid" 2>/dev/null; do
    printf "\r  %s %s" "${frames[i++ % ${#frames[@]}]}" "$msg"
    sleep 0.08
  done

  # Capture the child's exit status errexit-safely: a bare `wait "$pid"`
  # followed by `$?` would trip `set -e` on a nonzero status BEFORE the
  # log-printing failure branch below runs, so the diagnostic never appears.
  local status=0
  wait "$pid" || status=$?
  if [[ $status -eq 0 ]]; then
    printf "\r  ✓ %s\n" "$msg"
  else
    printf "\r  ✗ %s\n" "$msg"
    cat "$logfile"
  fi
  rm -f "$logfile"
  [[ $status -eq 0 ]] || exit $status
}

# Print a step header without spinner (for interactive commands).
step() {
  printf "  → %s\n" "$1"
}

# Map a stable or beta marketing version to the version Sparkle ORDERS updates
# by (CFBundleVersion / <sparkle:version>). Display strings keep the human form
# via CFBundleShortVersionString / <sparkle:shortVersionString>.
#
#   1.8.0          -> 1.8.0.9999        (stable)
#   0.9.0-beta.1   -> 0.9.0.1           (beta)
#
# WHY, measured against the real SUStandardVersionComparator (not assumed): it
# splits on character-type boundaries and treats a `-` suffix as insignificant,
# so `0.9.0-beta.1 == 0.9.0 == 0.9.0-beta.2`. Feeding the raw beta string to
# Sparkle would mean beta->beta updates never appear ("You're up to date") and
# the eventual stable 0.9.0 never lands for testers. Encoding the beta number as
# a 4th component fixes both, and the 9999 sentinel keeps every beta of Z below
# stable Z while preserving X.Y.Z ordering across versions.
#
# The sentinel is NOT ".0": the comparator ranks `0.9.0.0.9 > 0.9.0`, so padding
# a stable version with fewer components than a beta inverts the order.
#
# A TIP name (`1.34.0-tip.1177`) is refused: it does not say whether the tip
# is built on a beta or on the stable release of 1.34.0, and the two sort on
# different sides of that stable release. macterm_tip_version gives a tip's
# comparison version with its name.
#
# This is deliberately NOT ghostty's scheme. Ghostty makes CFBundleVersion a
# bare `git rev-list --count HEAD` integer on BOTH channels, which is simpler
# and gets cross-channel ordering for free — but adopting it here would mean
# every already-installed Macterm (carrying `X.Y.Z.9999`) re-orders against a
# bare integer, and it throws away the semver ordering the stable and beta
# channels are already built and tested on.
#
# Both scripts that emit a version MUST agree — a mismatch between the app's
# CFBundleVersion and the appcast's sparkle:version silently breaks updates.
sparkle_comparison_version() {
  local version="$1"
  if [[ "$version" =~ -tip\. ]]; then
    echo "error: $version is a tip; its comparison version comes from macterm_tip_version" >&2
    return 1
  elif [[ "$version" =~ ^([0-9]+\.[0-9]+\.[0-9]+)-beta\.([0-9]+)$ ]]; then
    printf '%s.%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
  else
    printf '%s.9999\n' "$version"
  fi
}

# Which update channel a build belongs to, derived from its marketing version.
# Baked into the app bundle (see build.sh / Info.plist's MactermUpdateChannel)
# so a tip DMG downloaded by hand defaults to following tip.
#
# Beta deliberately reports `stable`: a beta's comparison version sorts BELOW
# the stable release of the same X.Y.Z, so a hand-installed beta still gets
# offered that stable release and can never dead-end. A tip on the newest
# stable release sorts ABOVE every stable release, so without this a
# hand-installed tip would see "You're up to date" until the next stable
# release — that asymmetry is the whole reason this function exists.
macterm_update_channel() {
  local version="$1"
  if [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+-tip\.[0-9]+$ ]]; then
    printf 'tip\n'
  else
    printf 'stable\n'
  fi
}

# The marketing version and the comparison version of a tip build of the
# current checkout, on one line: `1.34.0-tip.1177 1.34.0.2.1177`.
#
#   newest release      name              comparison version
#   v1.34.0-beta.2      1.34.0-tip.1177   1.34.0.2.1177
#   v1.34.0             1.34.0-tip.1190   1.34.0.9999.1190
#
# The name is X.Y.Z of the newest release tag, then `-tip.` and N. It has no
# beta in it (Ethan, 2026-12-02). Thus the comparison version cannot be read
# back from the name. It comes from the same tag state, here, once. A caller
# passes it on (build.sh's BUILD_NUMBER, publish-appcast.sh's
# COMPARISON_VERSION).
#
# The comparison version is the comparison version of the newest release,
# then N. A tip therefore sorts above the release it is built on and below
# the next release: `1.34.0.2 < 1.34.0.2.1177 < 1.34.0.3 < 1.34.0.9999`.
# - A beta user who selects Tip gets the tip. A stable-only base gave
#   `1.33.2.9999.N`, below `1.34.0.2` (2026-12-02).
# - A tip user who selects Stable or Beta gets the next stable or beta.
# - The base is the newest tag of all, not of HEAD's history. Thus a hotfix
#   tag off a side branch raises the base too.
# - N is `git rev-list --count HEAD`. It never restarts, so a version names
#   one commit (release-tip.yml's duplicate check needs this). The base only
#   goes up as tags are added, so the tip is monotonic on main.
#
# Only `vX.Y.Z` and `vX.Y.Z-beta.N` tags count. `git describe` would return
# the rolling `tip` tag (release-tip.yml force-moves it onto HEAD). Git's
# version sort ranks `v1.34.0-beta.2` above `v1.34.0`, so the tags are ordered
# by their comparison versions.
#
# Requires full history and tags (`fetch-depth: 0`). A shallow clone is
# refused, because its count is wrong.
macterm_tip_version() {
  local base count
  if [[ "$(git rev-parse --is-shallow-repository)" == "true" ]]; then
    echo "error: shallow clone; cannot count the commits of a tip version" >&2
    return 1
  fi
  base=$(git tag --list 'v*' \
    | sed -nE 's/^v([0-9]+\.[0-9]+\.[0-9]+(-beta\.[0-9]+)?)$/\1/p' \
    | while read -r version; do
      printf '%s\t%s\n' "$(sparkle_comparison_version "$version")" "$version"
    done \
    | LC_ALL=C sort -t "$(printf '\t')" -k1,1V | tail -1 | cut -f2)
  if [[ -z "$base" ]]; then
    echo "error: no vX.Y.Z or vX.Y.Z-beta.N tag found; cannot derive a tip version" >&2
    return 1
  fi
  count=$(git rev-list --count HEAD) || return 1
  if [[ ! "$count" =~ ^[0-9]+$ ]]; then
    echo "error: cannot count the commits of HEAD" >&2
    return 1
  fi
  printf '%s-tip.%s %s.%s\n' "${base%%-*}" "$count" "$(sparkle_comparison_version "$base")" "$count"
}

# Whether the appcast has an item with the comparison version $1.
# Returns 0 when it has one, 1 when it has none, and 2 when the appcast does
# not read. A caller that publishes must stop on 2 (release-tip.yml).
appcast_has_version() {
  local feed
  git fetch --depth=1 https://github.com/macterm/appcast.git main || return 2
  feed=$(git show FETCH_HEAD:appcast.xml) || return 2
  grep -qF "<sparkle:version>$1</sparkle:version>" <<< "$feed"
}
