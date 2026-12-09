#!/usr/bin/env bash
set -euo pipefail

# Extra arguments go to xcodebuild, for example -only-testing:MactermTests/DocsLinkTests.
PROJECT_ROOT="$PWD"

# Xcode passes only TEST_RUNNER_ variables to the test host. WebsiteDocs reads
# MACTERM_WEBSITE_DIR, so pass it on.
if [[ -n "${MACTERM_WEBSITE_DIR:-}" ]]; then
  export TEST_RUNNER_MACTERM_WEBSITE_DIR="$MACTERM_WEBSITE_DIR"
fi
# CLIContractTests writes its golden files again when this is 1.
if [[ -n "${MACTERM_UPDATE_GOLDEN:-}" ]]; then
  export TEST_RUNNER_MACTERM_UPDATE_GOLDEN="$MACTERM_UPDATE_GOLDEN"
fi
DERIVED_DATA="$PROJECT_ROOT/build/DerivedData"

# Ensure GhosttyKit + bundled resources (themes, shell-integration) are present
# before xcodegen resolves the folder references. Idempotent and fast when they
# already exist.
"$PROJECT_ROOT/scripts/setup.sh"

xcodegen generate --spec "$PROJECT_ROOT/project.yml" >/dev/null

status=0
xcodebuild \
  -project Macterm.xcodeproj \
  -scheme Macterm \
  -configuration Debug \
  -derivedDataPath "$DERIVED_DATA" \
  -destination 'platform=macOS,arch=arm64' \
  test "$@" \
  | (xcbeautify --quiet 2>/dev/null || cat) || status=$?

# xcbeautify prints only the names of the failed tests. Print the text of
# each failure from the newest result bundle.
if [[ $status -ne 0 ]]; then
  bundle=$(ls -td "$DERIVED_DATA"/Logs/Test/*.xcresult 2>/dev/null | head -1 || true)
  if [[ -n "$bundle" ]]; then
    python3 "$PROJECT_ROOT/scripts/test-failures.py" "$bundle" || true
  fi
fi
exit "$status"
