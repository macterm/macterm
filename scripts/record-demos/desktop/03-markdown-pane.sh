#!/bin/bash
# 03-markdown-pane.sh: the Markdown Pane clip of What's New, on the
# desktop. A pick in the Files palette opens a Markdown pane beside the shell,
# the document scrolls past an image, and the outline goes to a heading.
#
# A Command-click on a path does not do this for a local file: it opens the
# default app of the file. So the take starts from Files.
#
#   scripts/record-demos/desktop/03-markdown-pane.sh <path/to/Macterm Debug.app>
#
# Writes take.mov, take.focus.jsonl, clip.mp4 and strip.png to DESK_OUT, and
# prints the facts of the ui-review entry. Positions are points of the screen.
APP=${1:?03-markdown-pane.sh <path/to/X.app>}
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$(dirname "$0")/lib.sh"

# The frame of the clip (the take window). At this width, half of the window
# is wide enough for the outline.
FX=${FX:-420} FY=${FY:-120} FW=${FW:-1280} FH=${FH:-800}
# In the Markdown pane: the point that scrolls, the lines of the outline, and
# the name "Harvest" in the open outline.
SX=${SX:-$((FX + 1010))} SY=${SY:-$((FY + 450))}
OX=${OX:-$((FX + 757))} OY=${OY:-$((FY + 80))}
HX=${HX:-$((FX + 820))} HY=${HY:-$((FY + 150))}
# The two views of the zoom (2x): the palette, then the Markdown pane.
ZW=${ZW:-640} ZH=${ZH:-400}

now_s() { perl -e 'printf "%.2f", $ARGV[0] - $ARGV[1]' "$(take_now)" "$TAKE_REC_MARK"; }
pane_count() { [ "$(desk_cli pane list 2>/dev/null | grep -c "$1")" -ge 1 ]; }
shot() { [ -z "${TAKE_SHOTS:-}" ] || screencapture -x "$DESK_OUT/$1.png"; }

desk_begin 03-markdown-pane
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
desk_activate

# Off camera: a plain shell with a short prompt.
desk_line "/bin/zsh -f"
sleep 1
desk_line "export PROMPT='%1~ %# ' && clear"
desk_wait_prompt
desk_line "ls docs"
desk_wait_prompt
sleep 1

desk_preflight
desk_rec_start
sleep 0.8 # a beat on the first picture
START=$(now_s)

# Command-P, Files, then the name of the file. Return opens its pane.
desk_key 35 command # p
sleep 0.4
desk_type "files"
sleep 0.5
desk_key 36
sleep 0.5
desk_type "guide"
sleep 0.9
shot palette
desk_key 36
take_until 15 pane_count "guide.md" || take_die "no pane shows guide.md"
sleep 0.6

# Zoom to the Markdown pane, and scroll past the image.
take_focus $((FX + FW - ZW)) "$FY" "$ZW" "$ZH"
sleep 1.9 # the zoom in arrives
shot open
osascript -l JavaScript "$DESK_LIB_DIR/../scroll.js" "$SX" "$SY" -260 60 1.6 >/dev/null
sleep 1.0
shot scrolled

# The outline: the pointer on its lines opens the names; a click goes there.
desk_mouse move "$OX" "$OY" 0.8
sleep 0.9
shot outline
desk_mouse move "$HX" "$HY" 0.6
desk_mouse click "$HX" "$HY"
sleep 0.5
desk_mouse move "$SX" "$SY" 0.7
sleep 1.2
shot heading
take_focus full
sleep 1.7 # the zoom out arrives and holds
END=$(now_s)

desk_rec_stop
desk_end
desk_encode "$START" "$END"
