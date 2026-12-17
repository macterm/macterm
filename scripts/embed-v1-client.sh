#!/usr/bin/env bash
# Embed the session client of v1.33.2 (zmx 0.8.1) into the app bundle at
# Contents/Resources/v1/macterm-v1, with the zmx licence notice beside it.
#
# Runs as a project.yml post-compile build phase. The client attaches to the
# v1 local panes that keep running after the update from 1.33.2 (research
# 0983). It is not in Contents/Resources/bin, so it is not on the PATH of a
# pane. Its name is not `zmx`, because `V1Sessions` finds v1 daemons by that
# name.
set -euo pipefail

srcroot="${SRCROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# The client that setup.sh downloaded and checked by SHA-256.
client_source="${srcroot}/Macterm/Resources/v1/macterm-v1"

if [[ -z "${TARGET_BUILD_DIR:-}" || -z "${UNLOCALIZED_RESOURCES_FOLDER_PATH:-}" ]]; then
  echo "error: embed-v1-client.sh must run in an Xcode build phase (TARGET_BUILD_DIR is not set)" >&2
  exit 1
fi

if [[ ! -x "${client_source}" ]]; then
  echo "error: ${client_source} is not there. Run 'mise run setup' to get it." >&2
  exit 1
fi

client_dir="${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}/v1"
destination="${client_dir}/macterm-v1"
rm -rf "${client_dir}"
mkdir -p "${client_dir}"
cp -cp "${client_source}" "${destination}" 2>/dev/null || cp -p "${client_source}" "${destination}"
chmod +x "${destination}"

# Sign the copy as embed-server.sh signs the server: with the certificate and
# the bundle identifier of the app. If this client starts a v1 session, macOS
# then gives that session the name and the grants of the app.
signing_identity="${EXPANDED_CODE_SIGN_IDENTITY:-${CODE_SIGN_IDENTITY:--}}"
codesign --force --sign "${signing_identity}" --identifier "${PRODUCT_BUNDLE_IDENTIFIER}" \
  --timestamp=none "${destination}"

# The binary must be zmx 0.8.1, the build of v1.33.2.
client_version="$("${destination}" version 2>/dev/null | awk '$1 == "zmx" { print $2 }' || true)"
if [[ "${client_version}" != "0.8.1" ]]; then
  echo "error: ${client_source} is not zmx 0.8.1 (it is ${client_version:-unknown}). Run 'mise run setup' to get it." >&2
  exit 1
fi

# The MIT licence of zmx needs its notice with every copy.
license_source="${srcroot}/server/LICENSE"
if [[ ! -s "${license_source}" ]]; then
  echo "error: ${license_source} is not there. The zmx licence notice must ship with the app." >&2
  exit 1
fi
cp -p "${license_source}" "${client_dir}/LICENSE"
echo "✓ embedded the v1 session client → ${destination} (signed as ${PRODUCT_BUNDLE_IDENTIFIER}: ${signing_identity})"
