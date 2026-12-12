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

# The frame of the clip (the take window).
FX=${FX:-420} FY=${FY:-110} FW=${FW:-1240} FH=${FH:-800}
# The region that the zoom shows: the trailing side of the window, where the
# panel is. The panel is about 380 pt wide.
ZW=${ZW:-480} ZH=${ZH:-600}
ZX=${ZX:-$((FX + FW - ZW))} ZY=${ZY:-$((FY + 40))}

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
desk_line clear
sleep 1
desk_wait_prompt
take_log "memory: $(desk_cli project memory orbit-api 2>&1 | tr '\n' ';' | cut -c1-600)"
sleep 2
if [ -n "${TRIAL:-}" ]; then
  screencapture -x "$DESK_OUT/trial.png"
  take_log "trial picture: $DESK_OUT/trial.png"
  exit 0
fi
desk_preflight
desk_rec_start
sleep 1.5 # a beat on the first picture
START=$(perl -e 'printf "%.2f", $ARGV[0] - $ARGV[1]' "$(take_now)" "$TAKE_REC_MARK")

# Command-I opens the panel. The zoom goes to it as the summary streams in.
desk_key 34 command # i
sleep 1
take_focus "$ZX" "$ZY" "$ZW" "$ZH"
summary_done() { desk_cli project memory orbit-api 2>/dev/null | grep -Eq '^summary\[done\]: .{40}'; }
take_until 90 summary_done || take_die "the summary did not finish in 90 s"
sleep 3 # a beat to read it
take_log "memory: $(desk_cli project memory orbit-api 2>&1 | tr '\n' ';' | cut -c1-900)"
take_focus full
sleep 2.2 # the zoom out arrives and holds
END=$(perl -e 'printf "%.2f", $ARGV[0] - $ARGV[1]' "$(take_now)" "$TAKE_REC_MARK")

desk_rec_stop
desk_end
desk_encode "$START" "$END"
