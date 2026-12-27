#!/bin/bash
# 06-tab-previews.sh: the Tab previews clip of What's New, on the desktop.
# The pointer rests on a tab whose program draws, so that the preview changes
# live. Then it goes down over two more tabs, and the preview slides from row
# to row. The last tab has a Markdown pane.
#
#   scripts/record-demos/desktop/06-tab-previews.sh <path/to/Macterm Debug.app>
#
# Writes take.mov, take.focus.jsonl, clip.mp4 and strip.png to DESK_OUT, and
# prints the facts of the ui-review entry. Positions are points of the screen.
# TRIAL=1 stops after the frame is set, with a picture for the positions.
APP=${1:?06-tab-previews.sh <path/to/X.app>}
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$(dirname "$0")/lib.sh"

# The frame of the clip (the take window).
FX=${FX:-420} FY=${FY:-120} FW=${FW:-1280} FH=${FH:-800}
# The sidebar rows of the three tabs that get a preview, and a point in the
# pane, away from the rows.
RX=${RX:-$((FX + 100))} RY=${RY:-$((FY + 236))} RH=${RH:-32}
AX=${AX:-$((FX + 900))} AY=${AY:-$((FY + 600))}
# The view of the zoom: the rows and the preview beside them.
ZW=${ZW:-800} ZH=${ZH:-500}

now_s() { perl -e 'printf "%.2f", $ARGV[0] - $ARGV[1]' "$(take_now)" "$TAKE_REC_MARK"; }
shot() { [ -z "${TAKE_SHOTS:-}" ] || screencapture -x "$DESK_OUT/$1.png"; }

desk_begin 06-tab-previews
desk_app "$APP"
take_log "server: $(desk_cli status | tr '\n' ' ')"

# The fixture, in the take folder: neutral files only. Tab 1 is a shell and is
# the shown tab, which has no preview.
REPO=$DESK_DIR/home/dev/garden
mkdir -p "$REPO"
cp -R "$DESK_LIB_DIR/garden/." "$REPO/"
desk_cli project create "$REPO" --name garden >/dev/null
desk_cli project select garden >/dev/null
desk_cli tab select 1 --project garden >/dev/null
sleep 3 # the shell of the new project starts
desk_wait_prompt
desk_cli tab new --project garden --no-focus --run "sh tools/watch.sh" >/dev/null
desk_cli tab new --project garden --no-focus --run "clear; ls docs tools" >/dev/null
desk_cli tab new --project garden --no-focus --run "cat docs/beds.svg" >/dev/null
sleep 3 # the shells of the new tabs start
desk_cli pane split --project garden --tab 3 --no-focus --direction down --run "clear; ls docs" >/dev/null
desk_cli preview open "$REPO/docs/guide.md" --project garden --tab 4 --no-focus --direction right >/dev/null
desk_cli tab rename 1 shell --project garden >/dev/null
desk_cli tab rename 2 moisture --project garden >/dev/null
desk_cli tab rename 3 files --project garden >/dev/null
desk_cli tab rename 4 guide --project garden >/dev/null
desk_window "$FX" "$FY" "$FW" "$FH"
# The window and the card have the default look, so they are see-through: a
# plain backdrop is behind them, wider than the frame for the blur. It runs
# from the take folder, so desk_end stops it.
swiftc -O -o "$DESK_DIR/backdrop" "$DESK_LIB_DIR/backdrop.swift" 2>/dev/null || take_die "cannot compile backdrop.swift"
"$DESK_DIR/backdrop" $((FX - 100)) $((FY - 100)) $((FW + 200)) $((FH + 200)) >/dev/null 2>&1 &
BACKDROP_PID=$!
sleep 0.5
kill -0 "$BACKDROP_PID" 2>/dev/null || take_die "the backdrop did not start"
desk_activate
# Off camera: show the Markdown tab one time, because a Markdown pane that was
# never shown has no picture for its preview. Then clear the shell.
desk_cli tab select 4 --project garden >/dev/null
sleep 2
desk_cli tab select 1 --project garden >/dev/null
sleep 1
desk_cli pane run --project garden clear >/dev/null
desk_mouse move "$AX" "$AY" 0.3
sleep 3 # the background tabs take the size of the pane area
if [ -n "${TRIAL:-}" ]; then
  desk_mouse move "$RX" "$RY" 0.5
  sleep 2
  screencapture -x "$DESK_OUT/trial.png"
  take_log "trial picture: $DESK_OUT/trial.png"
  exit 0
fi

desk_preflight
desk_rec_start
sleep 0.8 # a beat on the first picture
START=$(now_s)

# Zoom to the rows. Rest on the tab that draws, then go down two rows.
take_focus "$FX" "$FY" "$ZW" "$ZH"
sleep 1.6 # the zoom in arrives
desk_mouse move "$RX" "$RY" 0.8
sleep 2.2 # the card opens, and its picture moves
shot live
desk_mouse move "$RX" $((RY + RH)) 0.4
sleep 1.4
shot split
desk_mouse move "$RX" $((RY + 2 * RH)) 0.4
sleep 1.8
shot markdown
desk_mouse move "$AX" "$AY" 0.7
take_focus full
sleep 1.7 # the zoom out arrives and holds
END=$(now_s)

desk_rec_stop
desk_end
desk_encode "$START" "$END"
