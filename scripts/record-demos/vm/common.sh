# shellcheck shell=bash
# common.sh: what vm/lib.sh and desktop/lib.sh share: the log, the poll and
# the focus timeline of a take, for the zoom pass (zoom.py). The file that
# sources it sets TAKE_REC_MARK (the start mark, seconds since the epoch)
# and TAKE_FOCUS (the timeline file) when the recorder starts.
#
# TAKE_FOCUS_DX and TAKE_FOCUS_DY are the point of the screen at the
# top-left corner of the master (desktop/lib.sh records a region of the
# screen). A rect of take_focus is in points of the screen; the timeline has
# it in points of the master.

take_die() { echo "take: $*" >&2; exit 1; }
take_log() { echo "take: $*" >&2; }

# A poll with a deadline: take_until <seconds> <command...>
take_until() {
  local limit=$1 start=$SECONDS; shift
  until "$@"; do
    [ $((SECONDS - start)) -lt "$limit" ] || return 1
    sleep 0.25
  done
}

TAKE_REC_MARK=${TAKE_REC_MARK:-}
TAKE_FOCUS=${TAKE_FOCUS:-}
TAKE_FOCUS_DX=${TAKE_FOCUS_DX:-0}
TAKE_FOCUS_DY=${TAKE_FOCUS_DY:-0}

# Seconds since the epoch, to the millisecond (the host and the guest have perl).
TAKE_NOW='perl -MTime::HiRes=time -e "printf q(%.3f), time"'
take_now() { eval "$TAKE_NOW"; }
# Is it a number that is not negative?
take_number() { [[ "$1" =~ ^[0-9]+(\.[0-9]+)?$ ]]; }
# a - b, as perl prints it (10 - 0 is 10, 20.5 - 0 is 20.5).
take_minus() { perl -e 'print $ARGV[0] - $ARGV[1]' "$1" "$2"; }

# take_focus full | <x> <y> <w> <h> [ease]: from now, the clip moves its view
# to the region that matters (points of the screen), or back to the
# whole frame. Call it in the step list, just before the step that it is for.
# Then a change of the steps moves the focus with them. The time comes from
# the start mark, never from a delay. zoom.py has the rules (ease, hold,
# "full" at the end) and checks them at the encode.
take_focus() {
  [ -n "$TAKE_REC_MARK" ] || take_die "take_focus before take_rec_start"
  local t rect ease a
  for a in "$@"; do
    [ "$a" = full ] || take_number "$a" || take_die "take_focus: not a number: $a"
  done
  t=$(perl -e 'printf "%.3f", $ARGV[0] - $ARGV[1]' "$(take_now)" "$TAKE_REC_MARK")
  take_number "$t" || take_die "take_focus at $t s, before the start mark: wait for the recorder"
  if [ "${1:-}" = full ] && [ $# -le 2 ]; then
    rect='"full"'; ease=${2:-}
  elif [ $# -eq 4 ] || [ $# -eq 5 ]; then
    rect="[$(take_minus "$1" "$TAKE_FOCUS_DX"), $(take_minus "$2" "$TAKE_FOCUS_DY"), $3, $4]"; ease=${5:-}
  else
    take_die "take_focus full | <x> <y> <w> <h> [ease]"
  fi
  printf '{"t": %s, "rect": %s%s}\n' "$t" "$rect" "${ease:+, \"ease\": $ease}" >>"$TAKE_FOCUS"
}

