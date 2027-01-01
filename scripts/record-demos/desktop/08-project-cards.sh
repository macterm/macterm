#!/bin/bash
# 08-project-cards.sh: demo 8 of design 012 §5, on the desktop. Project
# cards: Customize, a card from the gallery, a drag that moves the other cards
# aside, a new size from the menu of a card, and Done. The screen is full
# before the take (cards.yaml): the cards of four extensions (GitHub, Claude
# Code, Docker, Git) and CPU and Network, with 40 s of history. The extension
# cards read made-up data of one project (cards/): stub commands on the copy's
# PATH, a fixture repository, and made-up Claude sessions. Before the resize,
# the worker container comes up and a third file changes, so the Containers
# and Status cards change when the size change runs them again.
#
#   scripts/record-demos/desktop/08-project-cards.sh <path/to/Macterm Debug.app>
#
# TRIAL=<n> records nothing: it runs the first n steps with a picture of the
# frame after each, to check the points of the clicks.
# Writes take.mov, take.focus.jsonl, clip.mp4 and strip.png to DESK_OUT, and
# prints the facts of the ui-review entry. Positions are points of the screen.
APP=${1:?08-project-cards.sh <path/to/X.app>}
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$(dirname "$0")/lib.sh"

# The frame of the clip (the take window).
FX=${FX:-420} FY=${FY:-120} FW=${FW:-1120} FH=${FH:-700}
# The points of the steps, from the trial pictures.
ROW_X=${ROW_X:-$((FX + 70))} ROW_Y=${ROW_Y:-$((FY + 76))}
CUSTOMIZE_X=${CUSTOMIZE_X:-$((FX + 1055))} BAR_Y=${BAR_Y:-$((FY + 668))}
PLUS_X=${PLUS_X:-$((FX + 1016))} DONE_X=${DONE_X:-$((FX + 1072))}
# In the gallery: the Add button of Memory, and Done.
ADD_X=${ADD_X:-$((FX + 482))} ADD_Y=${ADD_Y:-$((FY + 88))}
SHEET_DONE_X=${SHEET_DONE_X:-$((FX + 918))} SHEET_DONE_Y=${SHEET_DONE_Y:-$((FY + 580))}
# Memory goes under CPU, and the drag puts it at the place of CPU.
FROM_X=${FROM_X:-$((FX + 524))} FROM_Y=${FROM_Y:-$((FY + 490))}
TO_X=${TO_X:-$FROM_X} TO_Y=${TO_Y:-$((FY + 344))}
# CPU, now the last card, gets Small: no other card has to move. The point is
# high in the card, so that the menu stays in the frame.
SIZE_X=${SIZE_X:-$FROM_X} SIZE_Y=${SIZE_Y:-$((FY + 440))}
# Small, in the menu of that card.
MENU_X=${MENU_X:-$((SIZE_X + 48))} MENU_Y=${MENU_Y:-$((SIZE_Y + 40))}
FIXTURE=/tmp/macterm-take-fixture
REPO=$FIXTURE/acme-api
CARDS=$DESK_LIB_DIR/cards

# Where the pointer is, and where the take left it: another place means that
# someone is at the desk, and the take stops.
pointer() {
  osascript -l JavaScript -e 'ObjC.import("CoreGraphics"); const p = $.CGEventGetLocation($.CGEventCreate(null)); Math.round(p.x) + " " + Math.round(p.y)'
}
idle_seconds() {
  osascript -l JavaScript -e 'ObjC.import("CoreGraphics"); Math.floor($.CGEventSourceSecondsSinceLastEventType(1, 0xFFFFFFFF))'
}
LEFT=""
still_mine() {
  [ -z "$LEFT" ] || [ "$(pointer)" = "$LEFT" ] || { TAKEN=1; take_die "the pointer moved: someone is at the desk"; }
}
mouse() { still_mine; desk_mouse "$@"; LEFT=$(pointer); }
go() { mouse move "$1" "$2" "${3:-0.55}"; }
press() { go "$1" "$2"; sleep 0.15; mouse click "$1" "$2"; }

# A zoom of the clip. A trial has no recording, so it has no timeline.
focus() { [ -n "${TRIAL:-}" ] || take_focus "$@"; }

STEP=0
# Ends a trial after step TRIAL, with a picture of the frame after each step.
step() {
  STEP=$((STEP + 1))
  [ -n "${TRIAL:-}" ] || return 0
  sleep 1
  screencapture -x -R "$FX,$FY,$FW,$FH" "$DESK_OUT/step$STEP.png"
  take_log "step $STEP: $DESK_OUT/step$STEP.png"
  [ "$STEP" -lt "$TRIAL" ] || exit 0
}

[ "$(idle_seconds)" -ge "${IDLE:-20}" ] || { echo "someone is at the desk: no take" >&2; exit 1; }
HOME_POINTER=$(pointer)
HOME_SPACE=$(aerospace list-workspaces --focused 2>/dev/null || true)

desk_begin 08-project-cards
# Gives back the space of AeroSpace and the pointer, one time. A pointer that someone
# else moved stays where it is.
restore() {
  [ -z "$HOME_SPACE" ] || aerospace workspace "$HOME_SPACE" >/dev/null 2>&1 || true
  # shellcheck disable=SC2086 # two words: x and y
  [ -n "${TAKEN:-}" ] || osascript -l JavaScript "$DESK_LIB_DIR/../mouse.js" move $HOME_POINTER 0.3 >/dev/null || true
  RESTORED=1
}
RESTORED=""
leave() {
  set +e
  desk_end
  rm -rf "$FIXTURE"
  [ -n "$RESTORED" ] || restore
}
trap leave EXIT
# An empty space of AeroSpace.
[ -z "$HOME_SPACE" ] || aerospace workspace "${SPACE:-macterm-take}" >/dev/null

mkdir -p "$DESK_DIR/home/.config/macterm/extensions" "$FIXTURE"
"$CARDS/fixture.sh" "$REPO" "$DESK_DIR/home" || take_die "cannot make the fixture"
# The stubs, first on the copy's PATH. The copy has no login of gh and no
# token, also when a real gh is found.
MADE_UP_DIR=$DESK_DIR/made-up
mkdir -p "$DESK_DIR/bin" "$MADE_UP_DIR"
cp "$CARDS"/bin/* "$DESK_DIR/bin/"
cp -R "$CARDS/gh-data" "$MADE_UP_DIR/"
STUB_PATH=$DESK_DIR/bin:/usr/bin:/bin:/usr/sbin:/sbin
DESK_ENV+=(--env "PATH=$STUB_PATH" --env "MADE_UP_DIR=$MADE_UP_DIR"
  --env "GH_CONFIG_DIR=$DESK_DIR/home/.config/gh" --env GH_TOKEN= --env GITHUB_TOKEN=)
# A card command starts in the login shell of the user, with its rc files
# (CustomPaletteRunner). Each stub must win there, or a real program of this
# Mac shows real data.
shell=$(dscl . -read "/Users/$(id -un)" UserShell | awk '{print $2}')
case "$shell" in */zsh | */bash) flags="-i -l -c" ;; *) flags="-l -c" ;; esac
for b in gh docker claude; do
  # shellcheck disable=SC2086 # the flags are words
  got=$(cd "$REPO" && env -i HOME="$DESK_DIR/home" XDG_CONFIG_HOME="$DESK_DIR/home/.config" PATH="$STUB_PATH" \
    MADE_UP_DIR="$MADE_UP_DIR" "$shell" $flags "$b --made-up" </dev/null 2>/dev/null | tail -n 1)
  [ "$got" = made-up ] || take_die "the login shell $shell does not find the stub of $b"
done
# The extensions of this checkout, as an install from Settings puts them.
for e in claude-code docker git github; do
  cp -R "$DESK_LIB_DIR/../../../extensions/$e" "$DESK_DIR/home/.config/macterm/extensions/"
done
# One row is 61 pt, and a card is 1 or 2 columns of the 4 (CardLattice). The
# last row has room for Memory at the right of CPU. seen has every card, so
# that Macterm adds none.
cat >"$DESK_DIR/home/.config/macterm/cards.yaml" <<'YAML'
screen:
  - {card: macterm/project, size: wide, column: 0, row: 0}
  - {card: github/Pull Requests, size: large, column: 0, row: 1}
  - {card: claude-code/Sessions, size: large, column: 2, row: 1}
  - {card: docker/Containers, size: medium, column: 0, row: 5}
  - {card: git/Status, size: small, column: 2, row: 5}
  - {card: macterm/network, size: small, column: 3, row: 5}
  - {card: macterm/cpu, size: medium, column: 0, row: 7}
seen: [macterm/project, macterm/shortcuts, macterm/cpu, macterm/memory, macterm/network, macterm/disk, macterm/ports,
  github/Pull Requests, github/Issues, claude-code/Sessions, docker/Containers, git/Status, git/Branches, git/Worktrees]
YAML
desk_app "$APP"
take_log "server: $(desk_cli status | tr '\n' ' ')"
desk_cli project create "$REPO" --name acme-api >/dev/null
# Only acme-api in the sidebar: not the two things of a first launch.
# A closed pinned tab keeps its row, so the Welcome tab goes with home.
desk_cli tab move 1 --project Pinned --to-project home >/dev/null || take_die "cannot move the Welcome tab"
desk_cli project remove home --force >/dev/null || take_die "cannot remove the home project"
desk_window "$FX" "$FY" "$FW" "$FH"
# The window has the default look, so it is see-through: a plain backdrop is
# behind it, wider than the frame for the blur. It runs from the take folder,
# so desk_end stops it.
swiftc -O -o "$DESK_DIR/backdrop" "$DESK_LIB_DIR/backdrop.swift" 2>/dev/null || take_die "cannot compile backdrop.swift"
"$DESK_DIR/backdrop" $((FX - 100)) $((FY - 100)) $((FW + 200)) $((FH + 200)) >/dev/null 2>&1 &
BACKDROP_PID=$!
sleep 0.5
kill -0 "$BACKDROP_PID" 2>/dev/null || take_die "the backdrop did not start"
desk_activate
sleep 1
desk_preflight
LEFT=""
# The setup sends no input, so input since the start is someone at the desk.
[ "$(idle_seconds)" -ge "${IDLE:-20}" ] || { TAKEN=1; take_die "someone is at the desk: no take"; }
press "$ROW_X" "$ROW_Y" # the project screen of acme-api
step                    # 1
# The charts need their history.
[ -n "${TRIAL:-}" ] || sleep "${HISTORY:-40}"
still_mine
go $((FX + FW - 200)) $((FY + FH - 90))
[ -n "${TRIAL:-}" ] || desk_rec_start
sleep 0.5

press "$CUSTOMIZE_X" "$BAR_Y"
sleep 0.6
step # 2
press "$PLUS_X" "$BAR_Y"
sleep 0.9
step # 3
press "$ADD_X" "$ADD_Y" # Memory
sleep 0.5
step # 4
press "$SHEET_DONE_X" "$SHEET_DONE_Y"
sleep 0.7
step # 5
# Close on the grid, with room for the menu under the last card.
focus $((FX + 290)) $((FY + 250)) 704 440
go "$FROM_X" "$FROM_Y"
sleep 0.6
mouse drag "$FROM_X" "$FROM_Y" "$TO_X" "$TO_Y" 1.4
sleep 0.7
step # 6
# The worker comes up, and a third file changes: the size change runs the
# cards again, so the Containers and Status cards show it.
touch "$MADE_UP_DIR/worker-up"
printf 'changed\n' >>"$REPO/src/webhooks.go"
go "$SIZE_X" "$SIZE_Y" 0.5
mouse click "$SIZE_X" "$SIZE_Y" right
sleep 0.6
step # 7
press "$MENU_X" "$MENU_Y"
sleep 0.9
step # 8
focus full
sleep 1.1
press "$DONE_X" "$BAR_Y"
sleep 0.4
go $((FX + FW - 200)) $((FY + FH - 90))
sleep 1
step # 9

END=$(perl -e 'printf "%.2f", $ARGV[0] - $ARGV[1]' "$(take_now)" "${TAKE_REC_MARK:-0}")
desk_rec_stop
desk_end
restore # not after the encode: someone can be back by then
desk_encode "${START:-0.3}" "$END"
