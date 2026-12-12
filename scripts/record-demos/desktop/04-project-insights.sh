#!/bin/bash
# 04-project-insights.sh: demo 4 of design 012 §5, on the desktop. Project
# Insights: the panel opens over a project that has a Git history, some
# uncommitted work and a failed command, and Apple Intelligence writes the
# summary. The summary text varies between takes.
#
#   scripts/record-demos/desktop/04-project-insights.sh <path/to/Macterm Debug.app>
#
# The fixture repository is in the take folder (/tmp/mdt.*), outside every
# repository, so it has no project settings of its own. The take app has its
# own HOME, so no real host, path or name of the user is in it. Writes
# take.mov, take.focus.jsonl, clip.mp4 and strip.png to DESK_OUT, and prints
# the facts of the ui-review entry. Positions are points of the screen.
APP=${1:?04-project-insights.sh <path/to/X.app>}
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$(dirname "$0")/lib.sh"

# The prompt of nushell is followed by a line with a zero-width mark: look
# for its character in the last lines.
desk_prompt_now() {
  { desk_cli pane dump 2>/dev/null || true; } | tail -n 3 | grep -q '❯'
}

desk_wait_prompt() {
  take_until 60 desk_prompt_now || { take_log "screen: $(desk_cli pane dump | tail -n 8)"; take_die "no prompt after 60 s"; }
}

summary_done() { desk_cli project memory orbit-api 2>/dev/null | grep -Eq '^summary\[done\]: .{40}'; }

# The frame of the clip (the take window).
FX=${FX:-420} FY=${FY:-110} FW=${FW:-1240} FH=${FH:-800}
# The two views of the zoom (2x). The panel is as tall as the window, so one
# view cannot hold it at this zoom. The first view is its top (the summary
# and the failure card), the second is its bottom (Suggested, Git, Recent).
# Both views have the aspect of the frame and the trailing edge of it.
ZW=${ZW:-620} ZH=${ZH:-400}
ZX=${ZX:-$((FX + FW - ZW))}
ZY1=${ZY1:-$((FY + 50))} ZY2=${ZY2:-$((FY + FH - ZH))}
# The summary takes the time that Apple Intelligence needs. The wait is
# played this many times faster (the zoom moves stay at normal speed).
SPEED=${SPEED:-3}

# now_s: seconds of the master, the same time base as the focus timeline.
now_s() { perl -e 'printf "%.2f", $ARGV[0] - $ARGV[1]' "$(take_now)" "$TAKE_REC_MARK"; }

# speed_up <from s> <to s> <k>: play the master from..to k times faster, and
# move the focus timeline and the trim with it. The master is kept as
# take.orig.mov.
speed_up() {
  local from=$1 to=$2 k=$3 orig="$DESK_OUT/take.orig.mov"
  mv "$DESK_MASTER" "$orig"
  ffmpeg -nostdin -loglevel error -y -i "$orig" -filter_complex \
    "[0:v]trim=0:$from,setpts=PTS-STARTPTS[a];[0:v]trim=$from:$to,setpts=(PTS-STARTPTS)/$k[b];[0:v]trim=start=$to,setpts=PTS-STARTPTS[c];[a][b][c]concat=n=3:v=1:a=0,fps=$DESK_FPS[o]" \
    -map '[o]' -c:v libx264 -crf 12 -preset veryfast -pix_fmt yuv420p "$DESK_MASTER"
  python3 - "$TAKE_FOCUS" "$from" "$to" "$k" <<'PY'
import json, sys
path, a, b, k = sys.argv[1], *map(float, sys.argv[2:])
def remap(t):
    if t <= a: return t
    if t <= b: return a + (t - a) / k
    return t - (b - a) * (1 - 1 / k)
rows = [json.loads(l) for l in open(path) if l.strip()]
for r in rows: r["t"] = round(remap(r["t"]), 3)
open(path, "w").write("".join(json.dumps(r) + "\n" for r in rows))
PY
}

desk_begin 04-project-insights
desk_pref macterm.sidebar.outline -bool true
desk_pref macterm.memory.enabled -bool true
DESK_ENV=(--env GIT_PAGER=cat)
desk_app "$APP"
take_log "server: $(desk_cli status | tr '\n' ' ')"

# The fixture: three commits and some uncommitted work. A fixed identity, no
# global git config (HOME is the take folder).
REPO=$DESK_DIR/home/dev/orbit-api
mkdir -p "$REPO"
g() { git -C "$REPO" -c user.name="Alex Rivera" -c user.email=alex@example.com -c commit.gpgsign=false "$@"; }
g init -q -b main
printf 'def add(cart, item, qty=1):\n    cart[item] = cart.get(item, 0) + qty\n    return cart\n' >"$REPO/cart.py"
g add cart.py
GIT_AUTHOR_DATE="2026-12-09T10:00:00" GIT_COMMITTER_DATE="2026-12-09T10:00:00" g commit -q -m "Add the cart module"
printf '\ndef total(cart, prices):\n    return sum(prices[i] * q for i, q in cart.items())\n' >>"$REPO/cart.py"
g add cart.py
GIT_AUTHOR_DATE="2026-12-09T15:30:00" GIT_COMMITTER_DATE="2026-12-09T15:30:00" g commit -q -m "Add order totals to the cart"
printf 'from cart import add, total\n\nprices = {"book": 12, "pen": 3}\ncart = add({}, "book", 2)\nassert total(cart, prices) == 24\nassert total(add(cart, "pen"), prices) == 27\nassert total(cart, prices, code="SAVE10") == 22\n' >"$REPO/test_cart.py"
g add test_cart.py
GIT_AUTHOR_DATE="2026-12-10T09:15:00" GIT_COMMITTER_DATE="2026-12-10T09:15:00" g commit -q -m "Add a test for the cart totals"
# The uncommitted work: a discount code, half done.
printf '\nDISCOUNTS = {"SAVE10": 0.10}\n\n\ndef discounted(total_price, code):\n    return total_price * (1 - DISCOUNTS[code])\n' >>"$REPO/cart.py"

desk_cli project create "$REPO" --name orbit-api >/dev/null
take_until 30 bash -c "'$DESK_CLI' project list --socket '$DESK_SOCKET' 2>/dev/null | grep -q ' orbit-api '" || take_die "no project"
desk_cli project select orbit-api >/dev/null
desk_cli tab select 1 --project orbit-api >/dev/null
sleep 8 # the shell of the new project starts
desk_wait_prompt

# The history, off camera: real commands that finish in the project.
desk_window "$FX" "$FY" "$FW" "$FH"
desk_activate
desk_wait_prompt
for c in "git log --oneline" "git status -s" "python3 test_cart.py"; do
  desk_line "$c"
  sleep 1.5
  desk_wait_prompt
done
# Ctrl-L clears the screen, and is no command that Recent would list.
desk_key 37 control # l
sleep 1
desk_wait_prompt
take_log "memory: $(desk_cli project memory orbit-api 2>&1 | tr '\n' ';' | cut -c1-600)"
sleep 2
if [ -n "${TRIAL:-}" ]; then
  screencapture -x "$DESK_OUT/trial.png"
  take_log "trial picture: $DESK_OUT/trial.png"
  if [ "$TRIAL" = 2 ]; then
    desk_preflight
    desk_key 34 command # i
    sleep 1.5
    screencapture -x "$DESK_OUT/trial-panel-0.png"
    take_until 90 summary_done || take_die "the summary did not finish in 90 s"
    sleep 1
    screencapture -x "$DESK_OUT/trial-panel.png"
  fi
  exit 0
fi
desk_preflight
desk_rec_start
sleep 0.4 # a beat on the first picture
START=$(perl -e 'printf "%.2f", $ARGV[0] - $ARGV[1]' "$(take_now)" "$TAKE_REC_MARK")

# Command-I opens the panel. The zoom goes to its top as the summary streams
# in, then to its bottom, then out.
desk_key 34 command # i
sleep 0.5
take_focus "$ZX" "$ZY1" "$ZW" "$ZH"
sleep 1.8 # the zoom in arrives
RAMP_FROM=$(now_s)
take_until 90 summary_done || take_die "the summary did not finish in 90 s"
RAMP_TO=$(now_s)
sleep 1.5 # a beat to read it
take_log "memory: $(desk_cli project memory orbit-api 2>&1 | tr '\n' ';' | cut -c1-900)"
take_focus "$ZX" "$ZY2" "$ZW" "$ZH"
sleep 2.6 # the pan arrives, and a beat on Suggested and Recent
take_focus full
sleep 1.7 # the zoom out arrives and holds
END=$(now_s)

desk_rec_stop
desk_end
# The wait for the summary, faster. The cut stays inside the held zoom.
RAMP_TO=$(perl -e 'print $ARGV[0] + 0' "$RAMP_TO")
if perl -e 'exit !($ARGV[1] - $ARGV[0] > 1.0)' "$RAMP_FROM" "$RAMP_TO"; then
  speed_up "$RAMP_FROM" "$RAMP_TO" "$SPEED"
  END=$(perl -e 'printf "%.2f", $ARGV[0] - ($ARGV[2] - $ARGV[1]) * (1 - 1 / $ARGV[3])' "$END" "$RAMP_FROM" "$RAMP_TO" "$SPEED")
fi
desk_encode "$START" "$END"
