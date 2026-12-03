#!/bin/bash
# 00-stub.sh: a take with the stub recorder, to test lib.sh and the step mode
# of vnc.py before the guest can record (issue 0755).
#
#   scripts/record-demos/vm/00-stub.sh <path/to/Macterm Debug.app> <out folder>
#
# It opens two more tabs, holds Control through two presses of Tab (the
# tab switcher) on one VNC connection, takes a screenshot while Control is
# down, and checks with `tab list` that the selected tab changed.
APP=${1:?00-stub.sh <path/to/X.app> <out folder>}
OUT=${2:?00-stub.sh <path/to/X.app> <out folder>}
TAKE_RECORDER="$(cd "$(dirname "$0")" && pwd)/stub-recorder.sh"
export TAKE_RECORDER
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$(dirname "$0")/lib.sh"
mkdir -p "$OUT"

ffmpeg -nostdin -loglevel error -y -f lavfi -i testsrc=size=1440x900:rate=30 -t 6 \
  -c:v libx264 -pix_fmt yuv420p "$OUT/stub-source.mov"

take_begin
take_app "$APP"
take_ssh 'cat > /tmp/stub.mov' <"$OUT/stub-source.mov"
take_rec_start 600

before=$(take_cli tab list)
take_vm key cmd-t
take_wait_prompt --tab 2
take_vm key cmd-t
take_wait_prompt --tab 3
selected() { take_cli tab list --json | python3 -c 'import json, sys; print([t["index"] for t in json.load(sys.stdin)["tabs"] if t.get("active")])'; }
first=$(selected)
take_vm steps <<STEPS
down ctrl
key tab
wait 0.4
key tab
wait 0.6
shot $OUT/held.png
up ctrl
STEPS
second=$(selected)
take_log "selected tab: $first, then $second"
[ "$first" != "$second" ] || take_die "the selected tab did not change"

take_rec_stop
take_fetch "$OUT/take.mov"
take_end
take_encode "$OUT/take.mov" "$OUT/take.mp4" 1 4
take_log "done: $OUT/take.mp4, $OUT/held.png"
take_log "tabs before: $before"
