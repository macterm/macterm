#!/bin/bash
# 05-program-status.sh: demo 5 of design 012 §5. Program status: a script
# reports its state to Macterm (OSC 7501), and the badge on the tab icon in the
# sidebar and the pill in the pane show it. Three states that read in 10 s:
# working (the spinner, with a percent), done (a check, unseen in a tab that
# nobody looks at), and needs permission (the hand). Keys only.
#
#   scripts/record-demos/vm/05-program-status.sh <path/to/Macterm Debug.app> <out folder>
#
# Writes <out>/take.mov (the guest's full screen), <out>/take.focus.jsonl,
# <out>/clip.mp4 and <out>/strip.png (six frames of the zoomed clip). A take
# starts from a fresh clone, so it is the same each time. TAKE_SPARE= (empty)
# lets the take use the second slot, when a user agent already holds the first.
APP=${1:?05-program-status.sh <path/to/X.app> <out folder>}
OUT=${2:?05-program-status.sh <path/to/X.app> <out folder>}
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$(dirname "$0")/lib.sh"
mkdir -p "$OUT"
export TAKE_FAIL_PNG="$OUT/fail.png"

# The program of the demo. It tells Macterm what it does with OSC 7501
# (state, id, app, progress, msg as base64) and waits at the end, as a
# program that asks the user does. The pause between the steps is the pace of
# the program, not a wait of the take: the take waits for its output.
DEPLOY='#!/bin/sh
report() { printf "\033]7501;%s\033\\\\" "$1"; }
msg() { printf %s "$1" | base64; }
echo "deploy: building"
for p in 20 50 80; do
  report "state=working:id=deploy:app=deploy:progress=$p:msg=$(msg Building)"
  sleep 0.8
done
report "state=blocked:kind=permission:id=deploy:app=deploy:msg=$(msg "Deploy to production?")"
echo "deploy: waiting for permission"
read answer
sleep 1.5
report "state=done:id=deploy:app=deploy:msg=$(msg Deployed)"
echo "deploy: finished"
'

dump_has() { take_cli pane dump "${@:2}" 2>/dev/null | grep -qF "$1"; }
until_dump() { # <text> [pane dump selectors...]
  take_until 60 dump_has "$@" && return 0
  take_vm shot "$TAKE_FAIL_PNG" || true
  take_die "the pane never showed: $1 (screen: $TAKE_FAIL_PNG)"
}
tab_active() { take_cli tab list --json | python3 -c 'import json, sys; sys.exit(0 if [t for t in json.load(sys.stdin)["tabs"] if t.get("active") and t["index"] == int(sys.argv[1])] else 1)' "$1"; }
shot() { [ -z "${TAKE_SHOTS:-}" ] || take_vm shot "$OUT/$1.png"; }

take_begin
take_clean_guest
take_close_finder_window
take_grant
take_app "$APP"
take_log "server: $(take_cli status | tr '\n' ' ')"
printf '%s' "$DEPLOY" | take_ssh 'cat > ~/deploy.sh'
# The first launch of a clone shows a notification banner that stays on the
# screen. A second launch shows none: quit and open again before the take.
app_gone() { ! take_ssh "pgrep -f '[${TAKE_APP_NAME:0:1}]${TAKE_APP_NAME:1}.app/Contents/MacOS/' >/dev/null"; }
take_vm key cmd-q
take_until 30 app_gone || take_die "the app did not quit"
# LaunchServices can still answer -600 for a moment after a quit: try again.
take_until 20 take_ssh "open \"\$HOME/Applications/$TAKE_APP_NAME.app\"" 2>/dev/null || take_die "the app did not open again"
take_wait_front
take_wait_prompt
sleep 3 # the window settles

take_rec_start 40
take_focus full
sleep 1.8 # a beat on the first picture (a hold of 1.2 s after the ease, zoom.py)

# One tab runs the program. A second tab is where the user looks, so that the
# first tab shows its status on its icon, and its result stays unseen. (While
# a command runs, the spinner wins over a done mark: the done badge shows when
# the program has ended.)
# shellcheck disable=SC2086 # a rect is four words
take_focus ${FOCUS_TAB:-100 30 720 450}
take_vm type "sh deploy.sh" --enter
until_dump "deploy: building"
shot working
take_vm key cmd-t
take_wait_prompt --tab 2
until_dump "waiting for permission" --tab 1
shot blocked-tab
# Back to the tab: its pane shows the pill that says what it needs.
take_vm key ctrl-[
take_until 15 tab_active 1 || take_die "tab 1 is not the selected tab"
# shellcheck disable=SC2086
take_focus ${FOCUS_PILL:-620 30 720 450}
sleep 1.2 # a beat on the pill
shot blocked-pill
# The answer, and away to the other tab before the program ends: its result is
# then unseen, and the tab icon shows a check.
take_vm type "y" --enter
take_vm key ctrl-]
take_until 15 tab_active 2 || take_die "tab 2 is not the selected tab"
# shellcheck disable=SC2086
take_focus ${FOCUS_TAB:-100 30 720 450}
until_dump "deploy: finished" --tab 1
sleep 1.6 # a beat on the check
shot done
take_focus full
sleep 1

take_rec_stop
take_fetch "$OUT/take.mov"
take_end

# The clip is the take from its first frame to the last beat. The recorder
# runs its whole -V time (take_rec_stop), so the end is where the steps ended.
# The last focus is the move back to the whole frame: it ends 0.6 s later.
end=$(perl -ne '$t = $1 if /"t": ([0-9.]+)/; END { printf "%.1f", $t + 1.2 }' "$OUT/take.focus.jsonl")
# The first focus is set when the app is in front again, after the recorder's
# Terminal: the clip starts there, so no frame shows that Terminal.
start=$(perl -ne 'if (/"t": ([0-9.]+)/) { printf "%.1f", $1 + 0.2; last }' "$OUT/take.focus.jsonl")
take_encode "$OUT/take.mov" "$OUT/clip.mp4" "$start" "$end" "${TAKE_CROP:-2880:1800:0:0}"
frames=$(ffprobe -v error -count_frames -select_streams v -show_entries stream=nb_read_frames -of csv=p=0 "$OUT/clip.mp4")
sel=""
for i in 0 1 2 3 4 5; do sel+="${sel:+"+"}eq(n\\,$((i * (frames - 1) / 5)))"; done
ffmpeg -nostdin -loglevel error -y -i "$OUT/clip.mp4" -vf "select='$sel',scale=640:-2,tile=3x2" -frames:v 1 "$OUT/strip.png"
dur=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$OUT/clip.mp4")
take_log "clip $OUT/clip.mp4: $dur s, $(($(stat -f %z "$OUT/clip.mp4") / 1024)) KB, $frames frames (30 fps: $(perl -e 'printf "%d", $ARGV[0] * 30' "$dur") expected)"
