#!/usr/bin/env bash
# Draw the app icon's fixed color themes again: Macterm/AppIconThemes/.
#
# Run this script after a change to Macterm/AppIcon.icon, to the colors in
# scripts/app-icon/themes.swift or to IconRenderer/main.swift, and commit the
# new images and sources.sha256. AppIconThemesTests fails until then.
#
# The images are real Liquid Glass: the Debug build's macterm-icon-renderer
# draws them from the compiled icon. The script therefore builds Debug first,
# and it needs macOS 26 or later on Apple silicon, as the adaptive icon does.
#
# The script always builds first, because the stamp hashes the sources in the
# tree: images from an older build would get a stamp that they do not match.
#
# Usage: scripts/app-icon/themes.sh
set -euo pipefail

if [[ $# -ne 0 ]]; then
  echo "Usage: scripts/app-icon/themes.sh" >&2
  exit 2
fi

PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$PROJECT_ROOT"
DERIVED_DATA="$PROJECT_ROOT/build/DerivedData"
APP="$DERIVED_DATA/Build/Products/Debug/Macterm Debug.app"

"$PROJECT_ROOT/scripts/setup.sh"
xcodegen generate --spec "$PROJECT_ROOT/project.yml" >/dev/null
xcodebuild \
  -project Macterm.xcodeproj \
  -scheme Macterm \
  -configuration Debug \
  -derivedDataPath "$DERIVED_DATA" \
  build \
  | (xcbeautify --quiet 2>/dev/null || cat)

HELPER="$APP/Contents/Helpers/macterm-icon-renderer"
CATALOG="$APP/Contents/Resources/Assets.car"
if [[ ! -x "$HELPER" || ! -f "$CATALOG" ]]; then
  echo "The Debug build at $APP has no icon helper or no asset catalog." >&2
  exit 1
fi

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

# The script uses the helper's own request type. With two files, only a
# file named main.swift can have top-level code.
cp "$PROJECT_ROOT/scripts/app-icon/themes.swift" "$WORK_DIR/main.swift"
swiftc -O -o "$WORK_DIR/themes" \
  "$WORK_DIR/main.swift" \
  "$PROJECT_ROOT/Macterm/App/AdaptiveIconRequest.swift"
"$WORK_DIR/themes" "$PROJECT_ROOT" "$HELPER" "$CATALOG"
