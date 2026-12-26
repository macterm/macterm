#!/bin/bash
# 07-pinch-zoom.sh: the Pinch to zoom clip of What's New, on the desktop. A
# full-screen program with small text gets a zoom in at the pointer, a move
# over the picture and a zoom out. Then a Markdown pane beside it gets the
# same zoom. `pane pinch` of a Debug build sends the pinch in small steps.
#
#   scripts/record-demos/desktop/07-pinch-zoom.sh <path/to/Macterm Debug.app>
#
# Writes take.mov, take.focus.jsonl, clip.mp4 and strip.png to DESK_OUT, and
# prints the facts of the ui-review entry. Positions are points of the screen.
# TRIAL=1 stops after the frame is set, with a picture for the positions.
# MARKDOWN= (empty) leaves the Markdown part out, for the size budget.
# The camera does not zoom: the pinch is the only zoom in the clip.
APP=${1:?07-pinch-zoom.sh <path/to/X.app>}
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$(dirname "$0")/lib.sh"

# The frame of the clip (the take window).
FX=${FX:-420} FY=${FY:-120} FW=${FW:-1280} FH=${FH:-800}
# The top left corners of the two panes, and the point of each pinch.
AX=${AX:-$((FX + 200))} AY=${AY:-$((FY + 52))}
BX=${BX:-$((FX + 740))} BY=${BY:-$((FY + 52))}
PAX=${PAX:-$((AX + 220))} PAY=${PAY:-$((AY + 220))}
PBX=${PBX:-$((BX + 220))} PBY=${PBY:-$((BY + 220))}
MARKDOWN=${MARKDOWN-1}
# 24 steps of 1.03 make 2x. The second value is 1 / 1.03.
STEPS=24 IN=1.03 OUT=0.970874

now_s() { perl -e 'printf "%.2f", $ARGV[0] - $ARGV[1]' "$(take_now)" "$TAKE_REC_MARK"; }
shot() { [ -z "${TAKE_SHOTS:-}" ] || screencapture -x "$DESK_OUT/$1.png"; }
pinch() { # <pane index> <factor> <x in the pane> <y in the pane>
  local i
  for ((i = 0; i < STEPS; i++)); do
    desk_cli pane pinch "$2@$3,$4" --project garden --pane "pane:$1" >/dev/null ||
      take_die "pane $1 takes no pinch"
    sleep 0.02
  done
}

desk_begin 07-pinch-zoom
desk_pref macterm.terminal.fontSize -int 11
desk_app "$APP"
take_log "server: $(desk_cli status | tr '\n' ' ')"

# The fixture, in the take folder: neutral files only.
REPO=$DESK_DIR/home/dev/garden
mkdir -p "$REPO"
cp -R "$DESK_LIB_DIR/garden/." "$REPO/"
desk_cli project create "$REPO" --name garden >/dev/null
desk_cli project select garden >/dev/null
desk_cli tab select 1 --project garden >/dev/null
sleep 3 # the shell of the new project starts
desk_wait_prompt
desk_window "$FX" "$FY" "$FW" "$FH"
if [ -n "$MARKDOWN" ]; then
  desk_cli preview open "$REPO/docs/guide.md" --project garden --no-focus --direction right >/dev/null
fi
desk_activate
desk_line "clear && sh tools/map.sh"
sleep 1.5 # the map is drawn
desk_mouse move "$PAX" "$PAY" 0.3
if [ -n "${TRIAL:-}" ]; then
  screencapture -x "$DESK_OUT/trial.png"
  take_log "trial picture: $DESK_OUT/trial.png"
  exit 0
fi

desk_preflight
desk_rec_start
sleep 1.0 # a beat on the first picture
START=$(now_s)

# In at the pointer, move over the picture, out.
pinch 1 "$IN" $((PAX - AX)) $((PAY - AY))
sleep 0.8
shot zoomed
osascript -l JavaScript "$DESK_LIB_DIR/../scroll.js" "$PAX" "$PAY" -200 60 1.4 >/dev/null
sleep 0.8
shot moved
pinch 1 "$OUT" $((PAX - AX)) $((PAY - AY))
desk_cli pane pinch reset --project garden --pane pane:1 >/dev/null
sleep 1.0

if [ -n "$MARKDOWN" ]; then
  desk_mouse move "$PBX" "$PBY" 0.8
  pinch 2 "$IN" $((PBX - BX)) $((PBY - BY))
  sleep 1.0
  shot markdown
  pinch 2 "$OUT" $((PBX - BX)) $((PBY - BY))
  desk_cli pane pinch reset --project garden --pane pane:2 >/dev/null
  sleep 1.2
fi
END=$(now_s)

desk_rec_stop
desk_end
desk_encode "$START" "$END"
