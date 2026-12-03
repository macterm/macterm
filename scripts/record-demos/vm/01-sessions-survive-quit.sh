#!/bin/bash
# 01-sessions-survive-quit.sh: demo 1 of design 012 §5. A counter runs in a
# pane, Cmd-Q, open the app again, and the counter kept running.
#
#   scripts/record-demos/vm/01-sessions-survive-quit.sh <path/to/Macterm Debug.app> <out folder>
#
# Writes <out>/take.mov (the guest's full screen). The take is the same each
# time: a fresh clone. take-encode.sh (or the commands in the review) makes
# the clip and the strip.
APP=${1:?01-sessions-survive-quit.sh <path/to/X.app> <out folder>}
OUT=${2:?01-sessions-survive-quit.sh <path/to/X.app> <out folder>}
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$(dirname "$0")/lib.sh"
mkdir -p "$OUT"
export TAKE_FAIL_PNG="$OUT/fail.png"

# The last "tick N" of the active pane (0 when there is none).
last_tick() { take_cli pane dump 2>/dev/null | grep -o 'tick [0-9]*' | tail -1 | cut -d' ' -f2 || true; }
tick_at_least() { [ "$(last_tick)" -ge "$1" ] 2>/dev/null; }
# [M] keeps pgrep from matching its own command line.
app_gone() { ! take_ssh "pgrep -f '[${TAKE_APP_NAME:0:1}]${TAKE_APP_NAME:1}.app/Contents/MacOS/' >/dev/null"; }

# LaunchServices can still answer -600 for a moment after a quit: try again.
reopen() {
  take_until 20 take_ssh "open \"\$HOME/Applications/$TAKE_APP_NAME.app\"" 2>/dev/null
}

take_begin
take_clean_guest
take_close_finder_window
take_grant
take_app "$APP"
# The server of the app: its build key must be the PR's. The review checks it.
take_log "server: $(take_cli status | tr '\n' ' ')"
# The first launch of a clone shows a notification banner that stays on the
# screen (macOS asks for notifications; no agent answers it). A second launch
# shows none, so the app starts once, quits and starts again before the take.
take_vm key cmd-q
take_until 30 app_gone || take_die "the app did not quit"
reopen || take_die "the app did not open again"
take_wait_front
take_wait_prompt
sleep 3 # the window settles

take_rec_start 22
sleep 2 # a beat on the prompt: the clip starts here
take_vm type 'for i in {1..999}; do echo tick $i; sleep 1; done' --enter
take_until 30 tick_at_least 3 || take_die "the counter did not reach 3"
before=$(last_tick)
take_vm key cmd-q
take_until 30 app_gone || take_die "the app did not quit"
sleep 3 # a beat on the empty desktop: the viewer sees the app gone
reopen || take_die "the app did not open again"
take_wait_front
take_until 60 tick_at_least $((before + 3)) || take_die "the counter did not keep running (was $before)"
after=$(last_tick)
sleep 2
ended=$((SECONDS - TAKE_REC_T0))
take_log "clean picture from ${TAKE_REC_OFFSET:-$(take_rec_offset)} s"
take_log "counter: $before before the quit, $after after the reopen"
take_rec_stop
take_fetch "$OUT/take.mov"
take_end

# The clip: from the clean picture to 1 s after the counter ran again.
# (The recorder starts about 0.7 s after take_rec_start; the marks are in
# seconds of the take, so the trim is checked on the strip.)
start=$(take_rec_offset)
end=$((ended + 1))
take_encode "$OUT/take.mov" "$OUT/clip.mp4" "$start" "$end"
# Six frames, evenly spaced, one image.
dur=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$OUT/clip.mp4")
ffmpeg -nostdin -loglevel error -y -i "$OUT/clip.mp4" -vf "fps=6/$dur,scale=640:-2,tile=3x2" -frames:v 1 "$OUT/strip.png"
take_log "clip $OUT/clip.mp4: $dur s, $(($(stat -f %z "$OUT/clip.mp4") / 1024)) KB, trimmed $start to $end s"
