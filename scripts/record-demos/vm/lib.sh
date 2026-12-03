# shellcheck shell=bash
# lib.sh: one take of a demo in the macterm VM (design 012 §2 and §3).
# A demo script in this folder sources it and calls, in this order:
#
#   take_begin                  claim a slot (only when the other stays free)
#   take_app <path/to/X.app>    install, open, wait for a prompt
#   take_rec_start <seconds>    start the recorder in the guest
#   ... the steps: take_vm key/type/steps, take_wait_prompt ...
#   take_rec_stop               stop the recorder
#   take_fetch <out.mov>        copy the recording to the host
#   take_end                    vm down, at once (an EXIT trap also does it)
#   take_encode <in.mov> <out.mp4> [<start s> <end s>] [<crop w:h:x:y>]
#
# The whole script runs under `timeout` (TAKE_LIMIT, 45 minutes): when the
# script sources this file, the script starts again under `timeout`. When
# the limit ends the take, the EXIT trap stops and deletes the clone.
#
# TAKE_RECORDER is the program that records in the guest. The default is
# screencapture, which needs the Screen Recording grant for Terminal in
# macterm-base (issue 0755). A path on the host is copied to the guest and
# runs in its place, with the same arguments (-v -V <seconds> <out.mov>):
# stub-recorder.sh is the stub for a test of this file.

TAKE_LIMIT=${TAKE_LIMIT:-2700}
# The script starts again under `timeout`, so the limit covers all of it.
# -f: only the script gets the signal, and its EXIT trap stops the clone.
if [ -z "${TAKE_TIMED:-}" ]; then
  TAKE_TIMED=1 exec timeout -f -s TERM "$TAKE_LIMIT" "$0" "$@"
fi

set -euo pipefail

TAKE_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VM="${MACTERM_VM:-$TAKE_LIB_DIR/../../vm/vm}"
TAKE_RECORDER=${TAKE_RECORDER:-screencapture}
TAKE_OWNER="take-$$-$RANDOM"
TAKE_SLOT=""
TAKE_APP_NAME=""
TAKE_CLI=""
GUEST_MOV=/tmp/take.mov
GUEST_PID=/tmp/take-rec.pid

take_die() { echo "take: $*" >&2; exit 1; }
take_log() { echo "take: $*" >&2; }

# A poll with a deadline: take_until <seconds> <command...>
take_until() {
  local limit=$1 start=$SECONDS; shift
  until "$@"; do
    [ $((SECONDS - start)) -lt "$limit" ] || return 1
    sleep 0.5
  done
}

take_vm() { "$VM" -s "$TAKE_SLOT" "$@"; }
take_ssh() { take_vm ssh "$@"; }

take_begin() {
  local out rc=0
  trap take_end EXIT
  trap 'exit 143' TERM
  trap 'exit 130' INT
  # Design 012 §3: a take claims a slot only when the other slot stays free,
  # so a user agent always finds one (vm fresh --spare).
  # Exit 3: a slot is in use; start the take again later.
  out=$(VM_OWNER=$TAKE_OWNER "$VM" fresh --spare) || rc=$?
  [ "$rc" = 0 ] || exit "$rc"
  TAKE_SLOT=$(sed -n 's/^slot \([0-9]\) up .*/\1/p' <<<"$out")
  [ -n "$TAKE_SLOT" ] || take_die "vm fresh: $out"
  take_log "slot $TAKE_SLOT"
}

# vm down, at once. When vm fresh did not end (a failure, the limit), the
# slot comes from the owner of its claim.
take_end() {
  if [ -z "$TAKE_SLOT" ]; then
    TAKE_SLOT=$("$VM" slots 2>/dev/null | sed -n "s/^slot \([0-9]\) claimed .* by $TAKE_OWNER\$/\1/p")
  fi
  [ -n "$TAKE_SLOT" ] || return 0
  "$VM" -s "$TAKE_SLOT" down >&2 || true
  TAKE_SLOT=""
}

# Run the app's own CLI in the guest: take_cli pane list
take_cli() {
  local args="" a
  for a in "$@"; do args+=" $(printf '%q' "$a")"; done
  take_ssh "$TAKE_CLI$args"
}

take_app() {
  local app=${1:?take_app <path/to/X.app>}
  TAKE_APP_NAME=$(basename "$app" .app)
  TAKE_CLI="\"\$HOME\"/$(printf '%q' "Applications/$TAKE_APP_NAME.app/Contents/Resources/bin/macterm")"
  take_vm install "$app" >&2
  take_vm open "$TAKE_APP_NAME"
  take_wait_front
  # shellcheck disable=SC2119 # the active pane
  take_wait_prompt
}

take_front_now() {
  # shellcheck disable=SC2016 # the guest expands it
  take_ssh 'lsappinfo info -only name "$(lsappinfo front)"' 2>/dev/null | grep -qF "\"$TAKE_APP_NAME\""
}

# Keys go to the frontmost app. Call it before keys after anything that can
# take the front (the recorder's Terminal does).
take_wait_front() {
  take_until 30 take_front_now || take_die "$TAKE_APP_NAME is not the frontmost app after 30 s"
}

# Does the pane show a shell prompt now? Its last line that is not empty
# ends in the prompt character of zsh or sh (the guest's shell is zsh).
# Output that ends in one of these also passes: a demo waits after a command
# that it typed, on a pane that it knows.
take_prompt_now() {
  local last
  last=$( { take_cli pane dump "$@" 2>/dev/null || true; } | awk 'NF {l = $0} END {print l}')
  case "$last" in
    *'%'|*'% '|*'$'|*'$ '|*'#'|*'# ') return 0 ;;
  esac
  return 1
}

# take_wait_prompt [pane dump selectors...]: wait for a prompt, never for a
# delay (scripts/record-demos/AGENTS.md). Fails after 90 s.
# shellcheck disable=SC2120 # a demo passes the selectors
take_wait_prompt() {
  take_until 90 take_prompt_now "$@" || take_die "no prompt after 90 s ($*)"
}

# A clone starts with stray windows of the base (Finder, System Settings,
# Terminal) that show through the app and the desktop. Plain commands close
# them: macOS gates osascript behind an Automation question, and no agent
# answers it (issue 0756). The restore state is off, so nothing opens again.
take_clean_guest() {
  take_ssh 'defaults write -g NSQuitAlwaysKeepsWindows -bool false
    defaults write com.apple.Terminal NSQuitAlwaysKeepsWindows -bool false
    find "$HOME/Library/Saved Application State" -mindepth 1 -delete 2>/dev/null
    killall Terminal "System Settings" Safari 2>/dev/null
    killall Finder 2>/dev/null
    n=0; while pgrep -x Terminal >/dev/null && [ $n -lt 40 ]; do sleep 0.25; n=$((n + 1)); done
    sleep 2
    true' >&2
}

# killall Finder makes Finder open its saved window (Utilities). It is the
# frontmost app then: Cmd-W closes it (VNC key, as a user would).
take_close_finder_window() {
  take_until 30 take_ssh 'lsappinfo info -only name "$(lsappinfo front)" | grep -q "\"Finder\""' || take_die "Finder is not frontmost after 30 s"
  sleep 5 # Finder opens its saved window a few seconds after it starts
  take_vm key cmd-w
  sleep 1
}

# Pixel (x, y) of a PNG as "r g b".
take_pixel() {
  ffmpeg -nostdin -loglevel error -i "$1" -vf "crop=1:1:$2:$3" -f rawvideo -pix_fmt rgb24 - | od -An -tu1 | tr -s ' '
}

# The screen-recording question (design 012 §1): the first screencapture -v
# in a clone makes Terminal ask once. Ethan allowed agents to click Allow in
# a clone (2026-12-03, inbox, choice B). Never click anything else, never
# type a password: any other question stops the take.
take_grant() {
  local png rgb r g b
  png=$(mktemp -t take-grant).png
  printf '#!/bin/sh\nscreencapture -v -V 1 /tmp/warm.mov\n' |
    take_ssh 'rm -f /tmp/warm.mov && cat > /tmp/warm.command && chmod +x /tmp/warm.command && open -a Terminal /tmp/warm.command'
  # The question has no state to read except its pixels: poll for them. The
  # recorder is alive while the question shows (it waits for the answer).
  local i
  for i in 1 2 3 4 5 6 7 8; do
    sleep 2
    take_vm shot "$png"
    rgb=$(take_pixel "$png" 1438 912)
    read -r r g b <<<"$rgb"
    if [ "${r:-0}" -gt 100 ] && [ "${g:-0}" -gt 100 ] && [ "${b:-0}" -gt 100 ]; then
      take_log "screen-recording question showing: clicking Allow"
      take_vm click 719 456
      break
    fi
  done
  rm -f "$png"
  take_until 60 take_ssh 'test -s /tmp/warm.mov' 2>/dev/null || {
    take_vm shot "${TAKE_FAIL_PNG:-/tmp/take-grant-fail.png}"
    take_die "no recording after the warm-up: another question? (see ${TAKE_FAIL_PNG:-/tmp/take-grant-fail.png})"
  }
  # Terminal stays running: a new Terminal process asks the question again.
}

take_recorder() {  # prints alive or gone; nothing when ssh fails
  take_ssh "if [ -f $GUEST_PID ] && kill -0 \$(cat $GUEST_PID) 2>/dev/null; then echo alive; else echo gone; fi" 2>/dev/null || true
}
take_recorder_gone() { [ "$(take_recorder)" = gone ]; }
# screencapture writes the .mov only when it ends (issue 0755), so a take is
# running when the recorder process is alive.
take_recording() { [ "$(take_recorder)" = alive ]; }

take_rec_start() {
  local seconds=${1:?take_rec_start <seconds>} recorder=screencapture
  if [ "$TAKE_RECORDER" != screencapture ]; then
    take_ssh 'cat > /tmp/take-recorder && chmod +x /tmp/take-recorder' <"$TAKE_RECORDER"
    recorder=/tmp/take-recorder
  fi
  # sshd has no Screen Recording grant: the recorder runs from Terminal.app
  # (design 012 §1). The pid file lets take_rec_stop stop it.
  TAKE_REC_T0=$SECONDS
  printf '#!/bin/sh\necho $$ > %s\nexec %s -v -V %d %s\n' "$GUEST_PID" "$recorder" "$seconds" "$GUEST_MOV" |
    take_ssh "rm -f $GUEST_MOV $GUEST_PID && cat > /tmp/take-rec.command && chmod +x /tmp/take-rec.command && open -a Terminal /tmp/take-rec.command"
  take_until 30 take_recording || take_die "the recorder did not start in 30 s"
  # Terminal is in front now. Hide it (Cmd-H), so that its window shows
  # neither behind the app nor on the desktop, then bring the app back.
  take_until 15 take_ssh 'lsappinfo info -only name "$(lsappinfo front)" | grep -q "\"Terminal\""' || take_die "Terminal is not frontmost after 15 s"
  take_vm key cmd-h
  if [ -n "$TAKE_APP_NAME" ]; then
    take_ssh "open \"\$HOME\"/$(printf '%q' "Applications/$TAKE_APP_NAME.app")"
    take_wait_front
  fi
  TAKE_REC_READY=$SECONDS
}

# SIGINT does not finish a screencapture -v file (measured in the pilot, issue
# 0756: no .mov appeared), so the recorder runs its whole -V time. A demo gives
# take_rec_start the seconds that its steps need, and the encode trims the end.
# Seconds of the .mov before the picture is clean: the recorder starts about
# 0.7 s after the command, and the app comes to the front after that.
take_rec_offset() { echo $((TAKE_REC_READY - TAKE_REC_T0)); }

take_rec_stop() {
  [ "$(take_recorder)" = alive ] || take_die "the recorder stopped before take_rec_stop: give take_rec_start more seconds"
  take_until 120 take_recorder_gone || take_die "the recorder did not end in 120 s"
}

take_fetch() {
  local out=${1:?take_fetch <out.mov>} size
  # The file shows a few seconds after the recorder ended.
  take_until 60 take_ssh "test -s $GUEST_MOV" 2>/dev/null || take_die "no recording in the guest after 60 s"
  size=$(take_ssh "stat -f %z $GUEST_MOV")
  take_ssh "cat $GUEST_MOV" >"$out"
  [ "$(stat -f %z "$out")" = "$size" ] || take_die "$out has $(stat -f %z "$out") bytes, the guest has $size"
}

# H.264 MP4, 1120 px wide, 30 fps, CRF 28, no audio, faststart (design 012 §4).
# start and end are seconds of the input. The crop is w:h:x:y in pixels of
# the input (2x the points of the guest screen).
take_encode() {
  local in=${1:?take_encode <in.mov> <out.mp4> [start end] [crop]} out=${2:?} trim=() filters=""
  if [ $# -ge 4 ]; then trim=(-ss "$3" -to "$4"); fi
  if [ $# -ge 5 ]; then filters="crop=$5,"; fi
  filters+="scale=1120:-2,fps=30"
  ffmpeg -nostdin -loglevel error -y -i "$in" ${trim[@]+"${trim[@]}"} -vf "$filters" \
    -c:v libx264 -crf 28 -preset slow -pix_fmt yuv420p -an -movflags +faststart "$out"
}
