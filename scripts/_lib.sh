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
# current checkout, on one line: `1.34.0-tip.1177 1.34.0.5000.1177`.
#
# The name is X.Y.Z of the newest release tag (stable or beta), then `-tip.`
# and `git rev-list --count HEAD`. It has no beta in it (Ethan, 2026-12-02), so
# the comparison version cannot be read back from it: it comes from the same
# tag state, here, once. A caller passes both on (build.sh's BUILD_NUMBER,
# publish-appcast.sh's COMPARISON_VERSION) and never derives one from the other.
#
#   newest release      name              comparison version
#   v1.34.0-beta.2      1.34.0-tip.1177   1.34.0.5000.1177
#   v1.34.0             1.34.0-tip.1190   1.34.0.9999.1190
#
# A tip must rank above every release whose code it has, and it must never go
# down on main:
#
# - The base is the newest release of ANY kind, by comparison version. A tip
#   built after `v1.34.0-beta.2` has the beta's commits, so it must rank above
#   the beta. A stable-only base gave `1.33.2.9999.N`, below `1.34.0.2`, and a
#   beta user who picked Tip got no update (2026-12-02).
# - A tip on a beta of X.Y.Z is `X.Y.Z.5000.N`: above every beta of X.Y.Z (a
#   beta number below 5000) and below the stable X.Y.Z (`X.Y.Z.9999`). Thus a
#   tip user who goes back to Stable still gets the stable X.Y.Z. A tip on the
#   stable X.Y.Z is `X.Y.Z.9999.N`, above that stable release.
# - The base is chosen among all tags, not only the ones HEAD contains. Thus a
#   hotfix tag off a side branch raises the base too, and the tip stays above
#   every release that a tip follower can see.
# - N is `git rev-list --count HEAD`, not the count since the base. It goes up
#   by one for each commit on main and never restarts, so a version still
#   names exactly one commit (release-tip.yml's duplicate guard relies on
#   that). The base only goes up as tags are added (5000 to 9999 at the stable
#   cut, a higher X.Y.Z at a bump), so the tip is monotonic across a beta tag,
#   the stable cut and a base bump.
#
# Only `vX.Y.Z` and `vX.Y.Z-beta.N` tags are eligible as the base. `git describe`
# is not used: it would return the rolling `tip` tag itself (which
# release-tip.yml force-moves onto HEAD, so it is ALWAYS the closest tag). The
# order is not git's version sort either: by default it ranks `v1.34.0-beta.2`
# ABOVE `v1.34.0`. The tags are ordered by their comparison versions.
#
# Requires full history and tags — the caller must check out with
# `fetch-depth: 0`. A shallow clone is refused: its count is wrong.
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
  count=$(git rev-list --count HEAD)
  if [[ "$base" =~ ^([0-9]+\.[0-9]+\.[0-9]+)-beta\.([0-9]+)$ ]]; then
    if (( BASH_REMATCH[2] >= 5000 )); then
      echo "error: beta number ${BASH_REMATCH[2]} is not below 5000; a tip on it cannot sort above it" >&2
      return 1
    fi
    printf '%s-tip.%s %s.5000.%s\n' "${BASH_REMATCH[1]}" "$count" "${BASH_REMATCH[1]}" "$count"
  else
    printf '%s-tip.%s %s.9999.%s\n' "$base" "$count" "$base" "$count"
  fi
}
