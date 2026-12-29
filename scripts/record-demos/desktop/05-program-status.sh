#!/bin/bash
# 05-program-status.sh: demo 5 of design 012 §5, on the desktop. Program
# status with the real Claude Code CLI (no script prints an OSC): the spinner
# and the Running pill while it works, the hand and the approve pill when it
# asks permission, and a check on the tab icon when it is done in a tab that
# nobody looks at. Keys only for the Macterm side.
#
#   scripts/record-demos/desktop/05-program-status.sh <path/to/Macterm Debug.app>
#
# Writes to $DESK_OUT (default ~/Desktop/macterm-takes/05-program-status-<time>):
# take.mov (the master), take.focus.jsonl, clip.mp4 and strip.png.
#
# Before you run it:
#   - Run it in an empty AeroSpace space: the
#     preflight refuses another window in the focused space.
#   - `claude auth status` must say loggedIn. The take spends one short prompt
#     of the model Haiku.
#   - The folder FIXTURE is outside any git folder and has no project
#     settings, so Claude Code asks permission. Its trust question is answered
#     one time by hand (the answer is kept in ~/.claude.json): the take stops
#     when it sees the question and never answers it on camera.
APP=${1:?05-program-status.sh <path/to/X.app>}
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$(dirname "$0")/lib.sh"

readonly FIXTURE=/tmp/macterm-take-fixture
readonly PROMPT_TEXT="Run this shell command: printf done > done.txt"
# The frame (points) and the two views of the zoom, in points of the screen.
readonly FX=440 FY=160 FW=1280 FH=800
readonly TAB_VIEW="$FX $((FY + 60)) 640 400"   # the tab icon, top left
readonly PILL_VIEW="$((FX + 640)) $FY 640 400" # the pill, top right

dump_has() { desk_cli pane dump 2>/dev/null | grep -qF "$1"; }
until_dump() { # <text> [seconds]
  take_until "${2:-60}" dump_has "$1" || take_die "the pane never showed: $1"
}
pane_done() { desk_cli pane list --json | grep -q '"state" : "done"'; }
shot() { [ -z "${TAKE_SHOTS:-}" ] || screencapture -x -R"$FX,$FY,$FW,$FH" "$DESK_OUT/$1.png"; }

desk_begin 05-program-status
rm -rf "$FIXTURE"
mkdir -p "$FIXTURE"
desk_app "$APP"
desk_window "$FX" "$FY" "$FW" "$FH"
desk_preflight
# The take uses keys only: the pointer waits at the right of the frame.
osascript -l JavaScript "$DESK_LIB_DIR/../mouse.js" move $((FX + FW + 40)) $((FY + FH / 2)) 0.3 >/dev/null

# Off camera: a plain shell with a short prompt, no Claude variable of this
# session, Claude Code in the manual permission mode with only the project's
# settings, and the fixture folder.
desk_line "/bin/zsh -f"
sleep 1
desk_line "export HOME=$HOME PROMPT='%1~ %# '"
# shellcheck disable=SC2016
desk_line 'for v in $(env | grep -o "^\(CLAUDE\|ANTHROPIC\)[A-Z_0-9]*"); do unset $v; done'
# No promo line of Claude Code on its welcome screen.
desk_line "export CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1"
desk_line "alias claude='claude --setting-sources project --model haiku --permission-mode default'"
desk_line "cd $FIXTURE && clear"
desk_wait_prompt

desk_rec_start
take_focus full
sleep 1.8 # a beat on the first picture

# The tab icon is where the status shows first: zoom there while the program
# starts and while the prompt goes in.
# shellcheck disable=SC2086 # a rect is four words
take_focus $TAB_VIEW
desk_line "claude"
until_dump "Claude Code v" 30
dump_has "trust" && take_die "Claude Code asks to trust $FIXTURE: answer it by hand once, then take again"
sleep 0.6
desk_type "$PROMPT_TEXT"
sleep 0.3
desk_key 36 # Return: the work starts, the spinner shows on the icon
shot working

# The program asks permission: the hand on the icon, the pill at the right.
until_dump "1. Yes" 60
# shellcheck disable=SC2086
take_focus $PILL_VIEW
sleep 2.9 # the zoom eases (1.4 s), then a hold of 1.2 s on the pill (zoom.py)
shot blocked

# Answer yes (the first choice), and open a new tab at once: the tab of the
# program is then not in front, and its icon gets the check when it ends.
# shellcheck disable=SC2086
take_focus $TAB_VIEW
desk_key 36
desk_key 17 command # Command-T
take_until 60 pane_done || take_die "no pane reached the state done"
sleep 1.6 # a beat on the check
shot done
take_focus full
sleep 1.8

desk_rec_stop
desk_end

# The clip is the take from its first frame to the last beat: the last focus
# is the move back to the whole frame, and it ends 1.4 s later, so the clip ends 1.6 s after it.
end=$(perl -ne '$t = $1 if /"t": ([0-9.]+)/; END { printf "%.1f", $t + 1.6 }' "$TAKE_FOCUS")
desk_encode 0.2 "$end"
