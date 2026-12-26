#!/bin/bash
# 01-nested-projects.sh: demo 1 of design 012 §5, on the desktop. Nested
# projects: one real mouse drag of a project onto another project's header,
# and the sidebar tree grows. The projects are set up before the take, off
# camera. The pointer waits over the pane, so that no tab preview and no help
# text shows before the drag.
#
#   scripts/record-demos/desktop/01-nested-projects.sh <path/to/Macterm Debug.app>
#
# Writes take.mov, take.focus.jsonl, clip.mp4 and strip.png to DESK_OUT, and
# prints the facts of the ui-review entry. Positions are points of the screen.
APP=${1:?01-nested-projects.sh <path/to/X.app>}
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$(dirname "$0")/lib.sh"

# The frame of the clip (the take window) and the places of the drag.
FX=${FX:-420} FY=${FY:-120} FW=${FW:-1120} FH=${FH:-700}
# The row of notes (picked up), the header of acme (the drop).
NOTES_X=${NOTES_X:-490} NOTES_Y=${NOTES_Y:-388}
ACME_X=${ACME_X:-490} ACME_Y=${ACME_Y:-292}
# Where the pointer waits, over the pane.
PARK_X=${PARK_X:-$((FX + FW - 200))} PARK_Y=${PARK_Y:-$((FY + FH - 100))}
# The region that the zoom shows: the sidebar, around the two rows.
ZX=${ZX:-$FX} ZY=${ZY:-$((FY + 60))} ZW=${ZW:-560} ZH=${ZH:-350}

# The project list has a line that matches. Columns: id, marker, name, parent.
listed() { desk_cli project list 2>/dev/null | grep -Eq "$1"; }
until_listed() { take_until 30 listed "$1" || take_die "project list has no line that matches: $1"; }

desk_begin 01-nested-projects
desk_app "$APP"
take_log "server: $(desk_cli status | tr '\n' ' ')"

# The seed: acme with api inside it, and notes at the top level.
mkdir -p "$DESK_DIR/home/dev/acme/api" "$DESK_DIR/home/dev/notes"
desk_cli project create "$DESK_DIR/home/dev/acme" --name acme >/dev/null
desk_cli project create "$DESK_DIR/home/dev/acme/api" --name api --parent acme >/dev/null
desk_cli project create "$DESK_DIR/home/dev/notes" --name notes >/dev/null
until_listed ' acme '
until_listed ' notes '
until_listed ' api +acme '
desk_cli project select acme >/dev/null
desk_cli tab select 1 --project acme >/dev/null # the shell, not the project screen
desk_wait_prompt
desk_window "$FX" "$FY" "$FW" "$FH"
desk_cli pane run --project acme clear >/dev/null # no welcome text of the shell
sleep 2 # the window settles
if [ -n "${TRIAL:-}" ]; then
  screencapture -x "$DESK_OUT/trial.png"
  take_log "trial picture: $DESK_OUT/trial.png"
  exit 0
fi
desk_preflight
desk_mouse move "$PARK_X" "$PARK_Y"
desk_rec_start
sleep 1.5 # a beat on the first picture
START=$(perl -e 'printf "%.2f", $ARGV[0] - $ARGV[1]' "$(take_now)" "$TAKE_REC_MARK")

# One real drag: notes is picked up from its row and dropped on the header of
# acme. The zoom goes to the two rows before the drag.
take_focus "$ZX" "$ZY" "$ZW" "$ZH"
sleep 1.8 # the zoom arrives
desk_mouse drag "$NOTES_X" "$NOTES_Y" "$ACME_X" "$ACME_Y" 1.4
until_listed ' notes +acme '
sleep 1.5 # a beat on the grown tree
take_focus full
sleep 2 # the zoom out arrives and holds
END=$(perl -e 'printf "%.2f", $ARGV[0] - $ARGV[1]' "$(take_now)" "$TAKE_REC_MARK")
take_log "$(desk_cli project list | tr '\n' ';')"

desk_rec_stop
desk_end
desk_encode "$START" "$END"
