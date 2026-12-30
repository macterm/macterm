#!/usr/bin/env bash
# Set the version and the sha256 of the Macterm cask, for a stable release of
# the v1 branch.
#
# Version 2 (main) runs on Apple silicon only, and its release adds
# `depends_on arch: :arm64` to the cask. An Intel Mac then keeps the installed
# v1, and an Apple silicon Mac gets version 2. A release of v1 must never set
# the cask back to v1: that would take version 2 from every Homebrew user. So
# this script changes the cask only when the cask is on version 1 and the new
# version is higher. Otherwise it changes nothing and exits 0.
#
# Usage: bump-cask.sh <cask file> <version> <sha256>
# Prints "bumped" or "unchanged" as its last line.

set -euo pipefail

CASK="$1"
VERSION="$2"
SHA256="$3"

if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "error: '$VERSION' is not a stable version X.Y.Z" >&2
  exit 1
fi
if ! [[ "$SHA256" =~ ^[0-9a-f]{64}$ ]]; then
  echo "error: '$SHA256' is not a sha256" >&2
  exit 1
fi

CURRENT=$(sed -nE 's/^ *version "([^"]*)".*/\1/p' "$CASK" | head -1)
if [[ -z "$CURRENT" ]]; then
  echo "error: no 'version \"...\"' line in $CASK" >&2
  exit 1
fi

if [[ "${CURRENT%%.*}" != "1" ]]; then
  echo "The cask is on ${CURRENT}. A release of v1 (${VERSION}) does not change it."
  echo "unchanged"
  exit 0
fi
NEWEST=$(printf '%s\n%s\n' "$CURRENT" "$VERSION" | LC_ALL=C sort -V | tail -1)
if [[ "$VERSION" == "$CURRENT" || "$NEWEST" != "$VERSION" ]]; then
  echo "The cask is on ${CURRENT}, which is not lower than ${VERSION}. No change."
  echo "unchanged"
  exit 0
fi

sed -i.bak -E "s/^( *version )\".*\"/\1\"${VERSION}\"/" "$CASK"
sed -i.bak -E "s/^( *sha256 )\".*\"/\1\"${SHA256}\"/" "$CASK"
rm -f "$CASK.bak"
echo "The cask goes from ${CURRENT} to ${VERSION}."
echo "bumped"
