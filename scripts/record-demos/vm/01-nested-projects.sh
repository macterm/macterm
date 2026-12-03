#!/bin/bash
# 01-nested-projects.sh: demo 1 of design 012 §5. Nested projects: one real
# mouse drag of a project onto another project's header, and the sidebar tree
# grows. The projects are set up before the take, off camera.
#
#   scripts/record-demos/vm/01-nested-projects.sh <path/to/Macterm Debug.app> <out folder>
#
# Writes <out>/take.mov (the guest's full screen), <out>/clip.mp4 and
# <out>/strip.png (six frames). A take starts from a fresh clone, so it is the
# same each time.
APP=${1:?01-nested-projects.sh <path/to/X.app> <out folder>}
OUT=${2:?01-nested-projects.sh <path/to/X.app> <out folder>}
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$(dirname "$0")/lib.sh"
mkdir -p "$OUT"
export TAKE_FAIL_PNG="$OUT/fail.png"

# The project list has a line that matches. Columns: id, marker, name, parent.
listed() { take_cli project list 2>/dev/null | grep -Eq "$1"; }
until_listed() {
  take_until 30 listed "$1" && return 0
  take_vm shot "$TAKE_FAIL_PNG" || true
  take_die "project list has no line that matches: $1 (screen: $TAKE_FAIL_PNG)"
}
# [M] keeps pgrep from matching its own command line.
app_gone() { ! take_ssh "pgrep -f '[${TAKE_APP_NAME:0:1}]${TAKE_APP_NAME:1}.app/Contents/MacOS/' >/dev/null"; }
# LaunchServices can still answer -600 for a moment after a quit: try again.
reopen() { take_until 20 take_ssh "open \"\$HOME/Applications/$TAKE_APP_NAME.app\"" 2>/dev/null; }

take_begin
take_clean_guest
take_close_finder_window
take_grant
take_app "$APP"
take_log "server: $(take_cli status | tr '\n' ' ')"

# The seed: acme with api inside it, and notes at the top level. The sidebar of
# a fresh clone has only the home project.
take_ssh 'mkdir -p ~/dev/acme/api ~/dev/notes'
take_cli project create '~/dev/acme' --name acme >/dev/null
take_cli project create '~/dev/acme/api' --name api --parent acme >/dev/null
take_cli project create '~/dev/notes' --name notes >/dev/null
until_listed ' acme '
until_listed ' notes '
until_listed ' api +acme '
# The first launch of a clone shows a notification banner that stays on the
# screen. A second launch shows none: quit and open again before the take.
take_vm key cmd-q
take_until 30 app_gone || take_die "the app did not quit"
reopen || take_die "the app did not open again"
take_wait_front
take_wait_prompt
take_cli project select acme >/dev/null
take_cli tab select 1 --project acme >/dev/null # the shell, not the project screen
take_wait_prompt
sleep 3 # the window settles

take_vm steps <<'STEPS'
move 200 298
STEPS
take_rec_start 30
sleep 2 # a beat on the first picture: the clip starts here

# One real drag with the mouse: notes is picked up from its row and dropped on
# the header of acme (the blue pill shows where it goes). The camera sees the
# drag and the tree that grows. Positions are points of the guest screen
# (1440x900) for the clean clone: the row of notes, the header of acme.
take_vm steps <<'STEPS'
move 200 298
wait 0.8
mdown
move 200 290 0.3
move 200 205 1.2
wait 0.8
mup
STEPS
until_listed ' notes +acme '
sleep 1.5 # a beat on the finished tree
ended=$((SECONDS - TAKE_REC_T0))
take_log "clean picture from $(take_rec_offset) s, steps end at $ended s"
take_log "$(take_cli project list | tr '\n' ';')"

take_rec_stop
take_fetch "$OUT/take.mov"
take_end

# The clip: from the clean picture to the end of the last beat. The recorder
# records the whole screen (1440x900 points, 2x): the crop is
# the window, with its corners (2404x1584 px at 238,56).
start=$(take_rec_offset) # the first key comes about 0.5 s after it
end=$ended
take_encode "$OUT/take.mov" "$OUT/clip.mp4" "$start" "$end" "${TAKE_CROP:-2404:1584:238:56}"
dur=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$OUT/clip.mp4")
# Six frames: five evenly spaced, and the last frame (the finished tree).
frames=$(ffprobe -v error -count_frames -select_streams v -show_entries stream=nb_read_frames -of csv=p=0 "$OUT/clip.mp4")
sel="eq(n\\,9)+eq(n\\,$((frames / 5)))+eq(n\\,$((frames * 2 / 5)))+eq(n\\,$((frames * 3 / 5)))+eq(n\\,$((frames * 4 / 5)))+eq(n\\,$((frames - 3)))"
ffmpeg -nostdin -loglevel error -y -i "$OUT/clip.mp4" -vf "select='$sel',scale=640:-2,tile=3x2" -frames:v 1 "$OUT/strip.png"
take_log "clip $OUT/clip.mp4: $dur s, $(($(stat -f %z "$OUT/clip.mp4") / 1024)) KB, trimmed $start to $end s"
