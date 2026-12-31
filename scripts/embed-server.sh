#!/usr/bin/env bash
# Embed the server into the app bundle at Contents/Resources/bin/macterm, and
# the gzip server builds for every host target at Contents/Resources/server.
#
# Runs as a project.yml post-compile build phase. The one binary is the
# session server (LocalServer.bundled) and the `macterm` CLI: the app puts
# Contents/Resources/bin on the PATH of each pane (EnvironmentSetup).
set -euo pipefail

# Prefer Xcode's SRCROOT (build-phase env); fall back to the repo root so the
# script is runnable standalone.
srcroot="${SRCROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# The server that setup.sh built from server/ or downloaded as its prebuilt.
server_source="${srcroot}/Macterm/Resources/server/macterm"

if [[ -z "${TARGET_BUILD_DIR:-}" || -z "${UNLOCALIZED_RESOURCES_FOLDER_PATH:-}" ]]; then
  echo "error: embed-server.sh must run in an Xcode build phase (TARGET_BUILD_DIR is not set)" >&2
  exit 1
fi

if [[ ! -x "${server_source}" ]]; then
  echo "error: ${server_source} is not there. Run 'mise run setup' to get it." >&2
  exit 1
fi

resources="${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}"
# The folder of the server before the CLI swap (issue 0236). A Debug build
# over an older bundle must not keep it: the server that runs from it would
# count as another app's, and the app would never replace it
# (LocalServer.shouldReplace).
rm -rf "${resources}/zmx"
destination="${resources}/bin/macterm"
mkdir -p "${resources}/bin"
# -c clones (copy-on-write) when possible; -p preserves the executable bit.
cp -cp "${server_source}" "${destination}" 2>/dev/null || cp -p "${server_source}" "${destination}"
chmod +x "${destination}"

# Sign the copy as the APP: the same certificate Xcode signs the bundle with
# (ad-hoc in a local build, the identity that Configs/Local.xcconfig names in a
# Debug build that has one, the stable release certificate in CI) and, more
# importantly, the app's own bundle identifier. Each session daemon
# disclaims the app at spawn and becomes the *responsible process* for every
# program in its session (see the fork's daemonize.zig and server/AGENTS.md), and
# macOS identifies a responsible process by its code signature's identifier:
# with Macterm's, the daemon resolves to Macterm's name, usage descriptions
# and existing Local Network / TCC grants, so pane programs are covered by the
# one grant the user already made. Anything else — the release download's
# linker-signed identity, or a separate one — names a second thing in
# the prompt and needs a second grant. Xcode never re-signs a Mach-O it merely
# copies into Resources/, hence doing it here.
signing_identity="${EXPANDED_CODE_SIGN_IDENTITY:-${CODE_SIGN_IDENTITY:--}}"
codesign --force --sign "${signing_identity}" --identifier "${PRODUCT_BUNDLE_IDENTIFIER}" \
  --timestamp=none "${destination}"
echo "✓ embedded the server → ${destination} (signed as ${PRODUCT_BUNDLE_IDENTIFIER}: ${signing_identity})"

# The server builds for an install on a host with no download, one gzip file
# for each target, named for the build key: macOS universal from the signed
# copy above, the Linux builds as setup.sh made them. The app's own signature
# seals them, as every file in Contents/Resources.
# The key is the one of the build that setup installed (its manifest). The app
# reads it back from these names (`ServerBuilds.bundledKey`).
manifest="${srcroot}/Macterm/Resources/server/server.json"
if ! key="$(plutil -extract key raw -o - "${manifest}" 2>/dev/null)" || [[ -z "${key}" ]]; then
  echo "error: ${manifest} is not there. Run 'mise run setup' to get it." >&2
  exit 1
fi
# The binary must be the build of the manifest. The app reads its keys from
# the manifest (the file names below and `session-key`), not from the binary.
# A binary that someone copied in by hand would give the app the keys of
# another build, and the app would then mark the wrong sessions as older.
binary_version="$("${destination}" version 2>/dev/null | awk '$1 == "macterm" { print $2 }')"
if [[ "${binary_version}" != *"+thdxg.${key}" ]]; then
  echo "error: ${server_source} is not the build of ${manifest} (key ${key}, binary ${binary_version:-unknown})." >&2
  echo "       Run 'mise run setup' to install the server and its manifest together." >&2
  exit 1
fi
server_dir="${resources}/server"
rm -rf "${server_dir}"
mkdir -p "${server_dir}"
gzip -n -9 -c "${destination}" > "${server_dir}/macterm-${key}-universal-macos.gz"
for target in $("${srcroot}/scripts/build-server.sh" targets); do
  [[ "${target}" == universal-macos ]] && continue
  linux_build="${srcroot}/Macterm/Resources/server/macterm-${key}-${target}.gz"
  if [[ ! -f "${linux_build}" ]]; then
    echo "error: ${linux_build} is not there. Run 'mise run setup' to get it." >&2
    exit 1
  fi
  cp -p "${linux_build}" "${server_dir}/"
done
# The MIT licence of zmx needs its notice with every copy of the server. The
# app ships the server, so the notice goes with the server builds.
license_source="${srcroot}/server/LICENSE"
if [[ ! -s "${license_source}" ]]; then
  echo "error: ${license_source} is not there. The zmx licence notice must ship with the app." >&2
  exit 1
fi
cp -p "${license_source}" "${server_dir}/LICENSE"
# The session key of the build (`build-server.sh session-key`), from the same
# manifest. The app reads it from this file (`ServerBuilds.bundledSessionKey`)
# and marks a running session as older only when its session key differs. A
# manifest with no session key writes no file, and the app compares build
# keys.
session_key="$(plutil -extract session_key raw -o - "${manifest}" 2>/dev/null || true)"
if [[ -n "${session_key}" ]]; then
  printf '%s\n' "${session_key}" > "${server_dir}/session-key"
fi
echo "✓ embedded the server builds ${key} → ${server_dir}"
