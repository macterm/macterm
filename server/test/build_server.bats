#!/usr/bin/env bats
# A folder of scripts/build-server.sh holds the build of one key. A stale
# build next to the new one made setup's tar wait on stdin (issue 1069).
# These tests need no Zig: they make small fake builds.

BUILD_SERVER="$BATS_TEST_DIRNAME/../../scripts/build-server.sh"

setup() {
  DIR="$(mktemp -d "${TMPDIR:-/tmp}/build-server.XXXXXX")"
}

teardown() {
  rm -rf "$DIR"
}

# Writes a fake build of key $1 into $DIR: one tarball for each target, with
# a `zmx` that holds the key, and the manifest.
fake_build() {
  local key="$1" target work
  work="$(mktemp -d "${TMPDIR:-/tmp}/build-server-work.XXXXXX")"
  for target in $("$BUILD_SERVER" targets); do
    printf 'zmx of %s for %s\n' "$key" "$target" > "$work/zmx"
    tar -c -z -f "$DIR/macterm-$key-$target.tar.gz" -C "$work" zmx
  done
  rm -rf "$work"
  python3 -I - "$DIR" "$key" $("$BUILD_SERVER" targets) <<'PY'
import hashlib, json, os, sys
folder, key, targets = sys.argv[1], sys.argv[2], sys.argv[3:]
files = {}
for target in targets:
    name = f"macterm-{key}-{target}.tar.gz"
    with open(os.path.join(folder, name), "rb") as f:
        files[target] = {"file": name, "sha256": hashlib.sha256(f.read()).hexdigest()}
with open(os.path.join(folder, f"macterm-{key}-server.json"), "w") as f:
    json.dump({"key": key, "targets": targets, "files": files}, f)
PY
}

# Runs a command with stdin open and never closed, as in a terminal, and
# kills it after 10 s. Exit 142 (SIGALRM) means that it waited. Stdin is a
# FIFO that this shell holds open for writing and never writes.
with_open_stdin() {
  local status=0
  mkfifo "$DIR/stdin"
  exec 5<>"$DIR/stdin"
  perl -e 'alarm 10; exec @ARGV or die' "$@" < "$DIR/stdin" || status=$?
  exec 5>&-
  return "$status"
}

@test "one build verifies and unpacks" {
  fake_build new
  run "$BUILD_SERVER" verify "$DIR" new
  [ "$status" -eq 0 ]
  [ "$output" = "new" ]
  run with_open_stdin "$BUILD_SERVER" unpack "$DIR" universal-macos
  [ "$status" -eq 0 ]
  [ "$output" = "zmx of new for universal-macos" ]
}

@test "a stale build next to the new one fails verify, also for the new key" {
  fake_build stale
  fake_build new
  run "$BUILD_SERVER" verify "$DIR" new
  [ "$status" -ne 0 ]
  [[ "$output" == *"has 2 server manifests, not 1"* ]]
  run "$BUILD_SERVER" verify "$DIR"
  [ "$status" -ne 0 ]
}

@test "unpack fails at once with two builds, and does not read stdin" {
  fake_build stale
  fake_build new
  run with_open_stdin "$BUILD_SERVER" unpack "$DIR" universal-macos
  [ "$status" -ne 0 ]
  [ "$status" -ne 142 ]
  [[ "$output" == *"has 2 server manifests, not 1"* ]]
}

@test "unpack fails at once with no build" {
  run with_open_stdin "$BUILD_SERVER" unpack "$DIR" universal-macos
  [ "$status" -ne 0 ]
  [ "$status" -ne 142 ]
  [[ "$output" == *"has 0 server manifests, not 1"* ]]
}

@test "unpack of a target with no build fails with its name" {
  fake_build new
  run "$BUILD_SERVER" unpack "$DIR" riscv64-linux
  [ "$status" -ne 0 ]
  [[ "$output" == *"has no build for riscv64-linux"* ]]
}

# A `$(…)` in an argument of tar does not stop the script when it fails, and
# tar then reads stdin. Setup and the workflows use `unpack`.
@test "no script or workflow gives tar the output of file" {
  run grep -rnE 'tar .*\$\([^)]*build-server\.sh file' \
    "$BATS_TEST_DIRNAME/../../scripts" "$BATS_TEST_DIRNAME/../../.github"
  [ "$status" -eq 1 ]
}

@test "verify of another key fails" {
  fake_build stale
  run "$BUILD_SERVER" verify "$DIR" new
  [ "$status" -ne 0 ]
}
