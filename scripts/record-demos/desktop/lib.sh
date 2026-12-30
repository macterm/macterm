# shellcheck shell=bash
# lib.sh: one take of a demo on the desktop, in a hermetic Debug app
# (design 012). A demo script sources it and calls, in this order:
#
#   desk_begin <name>                  the take folder, the lock, the EXIT trap
#   desk_pref <section.key> <value>    optional: a setting of the take app
#   desk_app <path/to/Macterm Debug.app>
#                                      a copy with its own bundle id, opened
#                                      with open -n; waits for a prompt
#   desk_window <x> <y> <w> <h>        put the window there (points); it is the
#                                      frame of the clip
#   desk_preflight                     stop unless the screen is ready
#   desk_rec_start                     capture at 60 fps, set the start mark
#   ... the steps: desk_key, desk_type, desk_line, desk_mouse, desk_cli,
#       desk_wait_prompt, take_focus before a step that matters ...
#   desk_rec_stop                      stop the capture, check the master and
#                                      the screen
#   desk_end                           quit the app; remove its copy, its
#                                      defaults and its folder; show the
#                                      desktop icons again (the EXIT trap too)
#   desk_encode <start s> <end s>      the zoom pass of vm/zoom.py, the strip
#                                      and the facts of the ui-review entry
#
# The take never touches the live app: the copy has the bundle id
# DESK_DOMAIN, so it has its own defaults domain and its own folder of
# sessions. Its HOME, data, runtime and zmx folders are in DESK_DIR. Every
# CLI call names the socket of the copy.

set -euo pipefail

DESK_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TAKE_LIB_DIR="$DESK_LIB_DIR/../vm"
# A fixed value, not a setting: desk_app and desk_end delete this domain.
readonly DESK_DOMAIN=com.thdxg.macterm.take
# The lock: a test gives another path. desk_unlock removes only its own
# pid file and the empty folder.
readonly DESK_LOCK=${DESK_LOCK:-/tmp/macterm-take.lock}
readonly DESK_FPS=60
DESK_NAME="" DESK_OUT=${DESK_OUT:-} DESK_DIR="" DESK_APP="" DESK_APP_REV="" DESK_BIN="" DESK_CLI=""
DESK_SOCKET="" DESK_PID="" DESK_REC_PID="" DESK_MASTER="" DESK_SCALE="" DESK_REGION="" DESK_SCREEN=""
DESK_PREFS=()
# More `--env NAME=value` for the copy and its panes, from the demo script.
DESK_ENV=(${DESK_ENV[@]+"${DESK_ENV[@]}"})

# shellcheck source-path=SCRIPTDIR source=../vm/common.sh
source "$TAKE_LIB_DIR/common.sh"

desk_begin() {
  DESK_NAME=${1:?desk_begin <name>}
  desk_lock
  trap desk_end EXIT
  trap 'exit 143' TERM
  trap 'exit 130' INT
  # A take that was killed left the desktop icons hidden: show them first.
  desk_icons_restore
  # /tmp, not TMPDIR: the sockets must fit sun_path (104 bytes).
  DESK_DIR=$(mktemp -d /tmp/mdt.XXXXXX)
  DESK_OUT=${DESK_OUT:-$HOME/Desktop/macterm-takes/$DESK_NAME-$(date +%Y%m%d-%H%M%S)}
  mkdir -p "$DESK_OUT"
  take_log "take $DESK_NAME: $DESK_OUT"
}

# One take at a time: all takes use the same defaults domain. The lock is a
# folder with the pid of its take. A lock with no pid is new for 5 s (its
# take writes the pid now), then stale.
desk_lock() {
  local owner i
  for i in 1 2 3 4 5 6; do
    if mkdir "$DESK_LOCK" 2>/dev/null; then echo $$ >"$DESK_LOCK/pid"; return 0; fi
    owner=$(cat "$DESK_LOCK/pid" 2>/dev/null || true)
    if [ -n "$owner" ]; then
      ! kill -0 "$owner" 2>/dev/null || take_die "another take runs (pid $owner): wait for it"
      break
    fi
    sleep 1
  done
  # Stale: the take is gone. Keep its file of the desktop icons.
  echo $$ >"$DESK_LOCK/pid"
}

desk_unlock() {
  [ "$(cat "$DESK_LOCK/pid" 2>/dev/null)" = "$$" ] || return 0
  rm -f "$DESK_LOCK/pid"
  rmdir "$DESK_LOCK" 2>/dev/null || true
}

# desk_pref <section.key> <value>: a key of the copy's settings.yaml, in
# YAML (true, 11, vim), before the app opens. The copy is a scripted run with
# a HOME of its own, so its file is in that HOME (SettingsFileLocation), never
# ~/.config/macterm of the user.
desk_pref() {
  case "$1" in *.*) ;; *) take_die "desk_pref <section.key> <value>: $1 has no section" ;; esac
  DESK_PREFS+=("$1" "${2:?desk_pref <section.key> <value>}")
}

# The copy's settings file, from DESK_PREFS, one block for each section.
desk_settings_write() {  # desk_settings_write <file>
  local sections=" " section i
  mkdir -p "$(dirname "$1")"
  {
    echo "version: 1"
    for ((i = 0; i < ${#DESK_PREFS[@]}; i += 2)); do
      section=${DESK_PREFS[i]%%.*}
      case "$sections" in *" $section "*) continue ;; esac
      sections+="$section "
      echo "$section:"
      local j; for ((j = i; j < ${#DESK_PREFS[@]}; j += 2)); do
        [ "${DESK_PREFS[j]%%.*}" = "$section" ] && echo "  ${DESK_PREFS[j]#*.}: ${DESK_PREFS[j + 1]}"
      done
    done
  } >"$1"
}

# The CLI of the copy, always with its socket right after the verb: after a
# `pane run` command, --socket is text that the pane gets, and the CLI then
# finds the live app (scripts/record-demos/AGENTS.md).
desk_cli() {
  local noun=${1:?desk_cli <noun> [verb] ...}; shift
  if [ $# -eq 0 ]; then "$DESK_CLI" "$noun" --socket "$DESK_SOCKET"; return; fi
  local verb=$1; shift
  "$DESK_CLI" "$noun" "$verb" --socket "$DESK_SOCKET" "$@"
}

# The pids of the processes whose command line starts with <path>. The live
# app and other builds have another path.
# /tmp is /private/tmp: ps shows one form for the app and the other for its
# server, so both sides drop the /private.
desk_pids_of() {  # desk_pids_of <path>
  local pid path=${1#/private}
  for pid in $(pgrep -f -- "$(printf '%s' "$path" | sed 's/[][\.*^$+?(){}|]/\\&/g')" || true); do
    case "$(ps -p "$pid" -o command= 2>/dev/null | sed 's#^/private/#/#')" in "$path"*) echo "$pid" ;; esac
  done
}

# The commit of the checkout that holds the app, with + when it has changes.
desk_rev() {  # desk_rev <dir>
  local rev
  rev=$(git -C "$1" rev-parse --short HEAD 2>/dev/null) || { echo unknown; return; }
  git -C "$1" diff --quiet HEAD 2>/dev/null || rev+="+"
  echo "$rev"
}

desk_app() {
  local src=${1:?desk_app <path/to/X.app>} before pid i
  src=$(cd "$src" 2>/dev/null && pwd -P) || take_die "not an app: $1"
  case "$src" in /Applications/*|"$HOME"/Applications/*) take_die "never an installed app: build the checkout (Debug)" ;; esac
  [ -f "$src/Contents/Info.plist" ] || take_die "not an app: $src"
  DESK_APP_REV=$(desk_rev "$src")
  DESK_APP="$DESK_DIR/Macterm Take.app"
  cp -cR "$src" "$DESK_APP" 2>/dev/null || cp -R "$src" "$DESK_APP"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $DESK_DOMAIN" "$DESK_APP/Contents/Info.plist"
  codesign --force --deep --preserve-metadata=entitlements --sign - "$DESK_APP" >/dev/null 2>&1 ||
    take_die "cannot sign the copy of the app"
  DESK_BIN="$DESK_APP/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$DESK_APP/Contents/Info.plist")"
  DESK_CLI="$DESK_APP/Contents/Resources/bin/macterm"
  [ -x "$DESK_CLI" ] || take_die "the app has no CLI: run mise run setup, then build"
  DESK_SOCKET="$DESK_DIR/run/.server"
  defaults delete "$DESK_DOMAIN" >/dev/null 2>&1 || true
  mkdir -p "$DESK_DIR/home"
  [ ${#DESK_PREFS[@]} -eq 0 ] || desk_settings_write "$DESK_DIR/home/.config/macterm/settings.yaml"
  before=" $(desk_pids_of "$DESK_BIN" | tr '\n' ' ') "
  # Not MACTERM_BENCHMARK: its Darwin notifications reach every bench app of
  # the user, and it turns off the user layer of the ghostty config.
  open -n --env "HOME=$DESK_DIR/home" --env "MACTERM_BENCHMARK_DATA_DIR=$DESK_DIR/data" \
    --env "MACTERM_RUNTIME_DIR=$DESK_DIR/run" --env "ZMX_DIR=$DESK_DIR/zmx" \
    --env "XDG_CONFIG_HOME=$DESK_DIR/home/.config" ${DESK_ENV[@]+"${DESK_ENV[@]}"} "$DESK_APP"
  for i in $(seq 1 80); do
    for pid in $(desk_pids_of "$DESK_BIN"); do
      case "$before" in *" $pid "*) ;; *) DESK_PID=$pid ;; esac
    done
    [ -n "$DESK_PID" ] && break
    sleep 0.25
  done
  [ -n "$DESK_PID" ] || take_die "the app did not start"
  take_log "app pid $DESK_PID, the Debug build of $DESK_APP_REV"
  take_until 60 desk_cli_up || take_die "the server of the app did not answer in 60 s"
  desk_activate
  # shellcheck disable=SC2119 # the active pane
  desk_wait_prompt
}

desk_cli_up() { desk_cli status >/dev/null 2>&1; }

# The pid of the frontmost app, from LaunchServices (no grant needed). The
# key is `"pid"=N` or `pid = N` in different macOS releases.
desk_front_pid() {
  local front
  front=$(lsappinfo front 2>/dev/null) || return 0
  [ -n "$front" ] || return 0
  lsappinfo info -only pid "$front" 2>/dev/null | sed -n 's/.*"\{0,1\}pid"\{0,1\} *= *\([0-9][0-9]*\).*/\1/p' | head -n 1
}

desk_is_front() { [ -n "$DESK_PID" ] && [ "$(desk_front_pid)" = "$DESK_PID" ]; }

desk_activate() {
  local i
  for i in 1 2 3 4 5 6 7 8; do
    osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $DESK_PID) to true" >/dev/null 2>&1 || true
    if take_until 2 desk_is_front; then return 0; fi
  done
  take_die "the take app is not the frontmost app"
}

# System Events does the check and the key in one script: no other app can
# come to the front between them. The script fails when the copy is not in
# front, and the take stops.
desk_events() {  # desk_events <AppleScript of System Events> [argv...]
  local body=$1; shift
  desk_is_front || take_die "the take app is not in front: no key"
  osascript -e 'on run argv' -e 'tell application "System Events"' \
    -e "if not frontmost of (first process whose unix id is $DESK_PID) then error \"the take app is not in front\"" \
    -e "$body" -e 'end tell' -e 'end run' "$@" >/dev/null || take_die "the take app is not in front: no key"
}

desk_key() {  # desk_key <key code> [command|shift|option|control ...]
  local code=${1:?desk_key <key code> [modifiers]} mods="" m; shift
  for m in "$@"; do mods+="${mods:+, }$m down"; done
  # Not ${mods:+ using {$mods}}: its first } ends the expansion.
  [ -z "$mods" ] || mods=" using {$mods}"
  desk_events "key code $code$mods"
}

desk_type() { desk_events 'keystroke (item 1 of argv)' "$1"; }  # desk_type <text>

desk_line() { desk_type "$1"; sleep 0.2; desk_key 36; }  # 36: Return

# Is the point inside the frame of the clip (the take window)?
desk_in_frame() {  # desk_in_frame <x> <y>
  local rx ry rw rh
  read -r rx ry rw rh <<<"$DESK_REGION"
  perl -e 'exit !($ARGV[0] >= $ARGV[2] && $ARGV[0] < $ARGV[2] + $ARGV[4] && $ARGV[1] >= $ARGV[3] && $ARGV[1] < $ARGV[3] + $ARGV[5])' \
    "$1" "$2" "$rx" "$ry" "$rw" "$rh"
}

# The pointer, eased on an arc (mouse.js): desk_mouse move|click|drag ...
# Each point of a move, a click or a drag must be in the frame, so that a
# click goes to the take window.
desk_mouse() {
  local action=${1:?desk_mouse move|click|drag ...}
  [ -n "$DESK_REGION" ] || take_die "desk_mouse before desk_window"
  case "$action" in
    move|click) desk_in_frame "$2" "$3" || take_die "the point $2,$3 is not in the frame" ;;
    drag) { desk_in_frame "$2" "$3" && desk_in_frame "$4" "$5"; } || take_die "the drag $2,$3 to $4,$5 is not in the frame" ;;
    *) take_die "desk_mouse: move, click or drag" ;;
  esac
  desk_is_front || take_die "the take app is not in front: no pointer"
  osascript -l JavaScript "$DESK_LIB_DIR/../mouse.js" "$@" >/dev/null
}

# Does the pane show a shell prompt now? The last line that is not empty
# ends in a prompt character of zsh, bash, sh or nushell.
desk_prompt_now() {
  local last
  last=$( { desk_cli pane dump "$@" 2>/dev/null || true; } | awk 'NF {l = $0} END {print l}')
  case "$last" in
    *'%'|*'% '|*'$'|*'$ '|*'#'|*'# '|*'>'|*'> '|*'❯'|*'❯ ') return 0 ;;
  esac
  return 1
}

# desk_wait_prompt [pane dump selectors...]: wait for a prompt, never for a
# delay. Fails after 90 s.
# shellcheck disable=SC2120 # a demo passes the selectors
desk_wait_prompt() {
  take_until 90 desk_prompt_now "$@" || take_die "no prompt after 90 s ($*)"
}

desk_screen() {  # screen.swift, compiled one time into the take folder
  if [ -z "$DESK_SCREEN" ]; then
    DESK_SCREEN="$DESK_DIR/screen"
    swiftc -O -o "$DESK_SCREEN" "$DESK_LIB_DIR/screen.swift" 2>/dev/null || take_die "cannot compile screen.swift"
  fi
  "$DESK_SCREEN" "$@"
}

desk_windows() { desk_screen windows; }
desk_grants() { desk_screen grants; }
desk_main_screen() { desk_screen main; }
# Can this process send keys through System Events (the Automation grant)?
desk_automation() { osascript -e 'tell application "System Events" to get name of first process' >/dev/null 2>&1; }
# The pids of the windows in the focused space of AeroSpace; nothing when
# AeroSpace does not run.
desk_aerospace_pids() {
  command -v aerospace >/dev/null || return 0
  aerospace list-windows --workspace focused --format '%{app-pid}' 2>/dev/null || true
}
# The other Macterm apps that run (the live app): their global keys take a
# chord before the copy does.
desk_other_apps() {
  local pid
  for pid in $(pgrep -x Macterm || true) $(pgrep -f 'Macterm Debug.app/Contents/MacOS/' || true); do
    [ "$pid" = "$DESK_PID" ] || ps -p "$pid" -o command= 2>/dev/null
  done
}

# desk_window <x> <y> <w> <h>: the take window at that rect (points), floating
# in AeroSpace. The rect is the frame of the clip; desk_faults checks that
# the window is there.
desk_window() {
  local x=${1:?desk_window <x> <y> <w> <h>} y=${2:?} w=${3:?} h=${4:?} id
  if command -v aerospace >/dev/null; then
    id=$(aerospace list-windows --all --format '%{window-id}|%{app-pid}' 2>/dev/null |
      awk -F'|' -v p="$DESK_PID" '$2 == p {print $1; exit}')
    [ -z "$id" ] || aerospace layout --window-id "$id" floating >/dev/null 2>&1 || true
  fi
  osascript -e "tell application \"System Events\" to tell (first process whose unix id is $DESK_PID)
      set position of window 1 to {$x, $y}
      set size of window 1 to {$w, $h}
    end tell" >/dev/null || take_die "cannot move the take window (the Automation grant for System Events?)"
  DESK_REGION="$x $y $w $h"
}

# desk_faults: what keeps the take from recording, one line each; nothing
# when the screen is ready. It reads desk_grants, desk_automation,
# desk_main_screen, desk_windows, desk_aerospace_pids and desk_front_pid,
# so a test gives it stub screens.
desk_faults() {
  local grants main windows
  grants=$(desk_grants || true)
  case "$grants" in *accessibility=1*) ;; *) echo "Accessibility is not granted to the app that runs the take" ;; esac
  case "$grants" in *screen=1*) ;; *) echo "Screen Recording is not granted to the app that runs the take" ;; esac
  desk_automation || echo "the app that runs the take cannot send keys through System Events (Automation)"
  if [ -z "$DESK_REGION" ]; then echo "no frame: call desk_window first"; return 0; fi
  main=$(desk_main_screen || true)
  windows=$(desk_windows || true)
  local rx ry rw rh
  read -r rx ry rw rh <<<"$DESK_REGION"
  awk -v m="$main" -v rx="$rx" -v ry="$ry" -v rw="$rw" -v rh="$rh" 'BEGIN {
      n = split(m, s, " ")
      if (n != 3 || s[1] < 1) { print "cannot read the main display"; exit }
      if (rx < 0 || ry < 0 || rx + rw > s[2] || ry + rh > s[3]) print "the frame is not inside the main display (" s[2] "x" s[3] ")"
    }'
  # The take window must be exactly the frame.
  awk -F'|' -v p="$DESK_PID" -v r="$rx|$ry|$rw|$rh" '
      $1 == p && $3 == 0 && $4 "|" $5 "|" $6 "|" $7 == r { found = 1 }
      END { if (!found) print "the take window is not at the frame " r }' <<<"$windows"
  desk_screen_faults "$windows"
  local pid others=""
  for pid in $(desk_aerospace_pids); do [ "$pid" = "$DESK_PID" ] || others+=" $pid"; done
  [ -z "$others" ] || echo "the focused space of AeroSpace has other windows (pids$others): use an empty one"
  [ "$(desk_front_pid)" = "$DESK_PID" ] || echo "the take app is not the frontmost app"
}

# What else is on the screen that must not be: also checked at the end.
desk_screen_faults() {  # desk_screen_faults <windows>
  local rx ry rw rh
  read -r rx ry rw rh <<<"$DESK_REGION"
  # A window of another app inside the frame. An overlap of less than 2
  # points does not count: AeroSpace keeps a hidden window 1 point on screen.
  awk -F'|' -v p="$DESK_PID" -v rx="$rx" -v ry="$ry" -v rw="$rw" -v rh="$rh" '
    function min(a, b) { return a < b ? a : b }
    function max(a, b) { return a > b ? a : b }
    $3 == 0 && $1 != p && $6 >= 4 && $7 >= 4 {
      ow = min($4 + $6, rx + rw) - max($4, rx); oh = min($5 + $7, ry + rh) - max($5, ry)
      if (ow >= 2 && oh >= 2) print "a window of " $2 " is in the frame: " $8
    }' <<<"$1"
  # A notification banner: a window of Notification Center above the
  # desktop that does not cover the whole screen (Notification Center always
  # has one that does).
  awk -F'|' -v m="$(desk_main_screen 2>/dev/null || true)" '
    BEGIN { split(m, s, " ") }
    $2 == "Notification Center" && $3 > 0 && $6 >= 4 && $7 >= 4 && ($6 < s[2] || $7 < s[3]) {
      print "a notification banner shows: close it"; exit }' <<<"$1"
}

# The desktop icons go away for the take. The old value is a file in the
# lock, so that a take that was killed is repaired by the next one.
desk_finder() { killall Finder 2>/dev/null || true; sleep 2.5; }
desk_icons_hide() {
  [ -f "$DESK_LOCK/icons" ] && return 0
  { defaults read com.apple.finder CreateDesktop 2>/dev/null || echo absent; } >"$DESK_LOCK/icons"
  defaults write com.apple.finder CreateDesktop -bool false
  desk_finder
}
desk_icons_restore() {
  [ -f "$DESK_LOCK/icons" ] || return 0
  case "$(cat "$DESK_LOCK/icons")" in
    absent) defaults delete com.apple.finder CreateDesktop 2>/dev/null || true ;;
    1|true|TRUE|YES|yes) defaults write com.apple.finder CreateDesktop -bool true || true ;;
    *) defaults write com.apple.finder CreateDesktop -bool false || true ;;
  esac
  rm -f "$DESK_LOCK/icons"
  desk_finder
}

desk_preflight() {
  local faults others
  command -v ffmpeg >/dev/null || take_die "ffmpeg is not installed"
  desk_icons_hide
  desk_activate
  faults=$(desk_faults)
  [ -z "$faults" ] || take_die "the screen is not ready:"$'\n'"$faults"
  others=$(desk_other_apps)
  [ -z "$others" ] || take_log "other Macterm apps run; a global key of theirs takes the chord first:"$'\n'"$others"
  take_log "preflight ok: leave the keyboard and the pointer alone"
}

# The avfoundation index of the main display (it moves when cameras come and go).
desk_screen_device() {
  { ffmpeg -hide_banner -f avfoundation -list_devices true -i "" 2>&1 || true; } |
    awk -F'[][]' '/Capture screen 0/ {print $4; exit}'
}

# The crop of the capture, in pixels: the region (points) times the scale.
desk_crop() {  # desk_crop <x> <y> <w> <h> <scale>
  echo "crop=$(($3 * $5)):$(($4 * $5)):$(($1 * $5)):$(($2 * $5))"
}

# The frames that ffmpeg has written: the last frame= of its progress file.
desk_progress_frames() {  # desk_progress_frames <file>
  awk -F= '$1 == "frame" { n = $2 } END { print n + 0 }' "$1" 2>/dev/null || echo 0
}

desk_first_frame() { [ "$(desk_progress_frames "$DESK_OUT/capture.progress")" -ge 1 ]; }

desk_rec_start() {
  [ -n "$DESK_REGION" ] || take_die "desk_rec_start before desk_window"
  local dev rx ry rw rh frames now
  read -r rx ry rw rh <<<"$DESK_REGION"
  dev=$(desk_screen_device)
  [ -n "$dev" ] || take_die "ffmpeg finds no screen to capture"
  DESK_SCALE=$(desk_main_screen | cut -d' ' -f1)
  [ "${DESK_SCALE:-0}" -ge 1 ] || take_die "cannot read the scale of the main display"
  DESK_MASTER="$DESK_OUT/take.mov"
  rm -f "$DESK_MASTER" "$DESK_OUT/capture.progress"
  desk_activate
  # A constant 60 fps (-fps_mode cfr): the master has a frame each 1/60 s,
  # also where the screen gave none (a copy of the frame before it).
  ffmpeg -hide_banner -nostdin -f avfoundation -capture_cursor 1 -framerate "$DESK_FPS" -i "$dev:none" \
    -vf "$(desk_crop "$rx" "$ry" "$rw" "$rh" "$DESK_SCALE")" -fps_mode cfr -r "$DESK_FPS" \
    -c:v h264_videotoolbox -b:v 40M -pix_fmt yuv420p \
    -progress "$DESK_OUT/capture.progress" -stats_period 0.05 "$DESK_MASTER" >"$DESK_OUT/capture.log" 2>&1 &
  DESK_REC_PID=$!
  take_until 15 desk_first_frame || { cat "$DESK_OUT/capture.log" >&2; take_die "the capture did not start"; }
  # The start mark: the time of frame 1, from the frames written by now.
  now=$(take_now)
  frames=$(desk_progress_frames "$DESK_OUT/capture.progress")
  TAKE_REC_MARK=$(perl -e 'printf "%.3f", $ARGV[0] - ($ARGV[1] - 1) / $ARGV[2]' "$now" "$frames" "$DESK_FPS")
  TAKE_FOCUS="$DESK_OUT/take.focus.jsonl"
  TAKE_FOCUS_DX=$rx TAKE_FOCUS_DY=$ry
  : >"$TAKE_FOCUS"
  take_log "recording ${rw}x${rh} at $rx,$ry (scale $DESK_SCALE), start mark $TAKE_REC_MARK"
  desk_activate
}

# The last progress line of ffmpeg's log: "<frames> <dup> <drop>".
desk_capture_counts() {  # desk_capture_counts <capture.log>
  tr '\r' '\n' <"$1" | awk '/frame=/ {
      line = $0; gsub(/= +/, "=", line); n = split(line, f, " ")
      fr = dup = drop = 0
      for (i = 1; i <= n; i++) {
        split(f[i], kv, "=")
        if (kv[1] == "frame") fr = kv[2]; else if (kv[1] == "dup") dup = kv[2]; else if (kv[1] == "drop") drop = kv[2]
      }
    } END { print fr + 0, dup + 0, drop + 0 }'
}

# desk_rate_faults <r_frame_rate> <frames> <seconds of the take>: what is
# wrong with a master, one line each. The seconds come from the clock, not
# from the master, so a capture that stopped early fails.
desk_rate_faults() {
  perl -e '
    my ($rate, $frames, $seconds, $fps) = @ARGV;
    print "the master is $rate fps, not $fps/1\n" if $rate ne "$fps/1";
    my $want = int($seconds * $fps + 0.5);
    printf "the master has %d frames, %d expected (%.1f s at %d fps)\n", $frames, $want, $seconds, $fps
      if abs($frames - $want) > $fps / 2;
  ' "$1" "$2" "$3" "$DESK_FPS"
}

desk_probe() {  # desk_probe <file> <entries>: one ffprobe value
  ffprobe -v error -select_streams v:0 -count_frames -show_entries "$2" -of default=nw=1:nk=1 "$1" | head -n 1
}

desk_rec_stop() {
  [ -n "$DESK_REC_PID" ] || take_die "desk_rec_stop before desk_rec_start"
  local stop rate frames counts faults
  stop=$(take_now)
  kill -INT "$DESK_REC_PID" 2>/dev/null || true
  wait "$DESK_REC_PID" 2>/dev/null || true
  DESK_REC_PID=""
  rate=$(desk_probe "$DESK_MASTER" stream=r_frame_rate)
  frames=$(desk_probe "$DESK_MASTER" stream=nb_read_frames)
  counts=$(desk_capture_counts "$DESK_OUT/capture.log")
  echo "$rate $frames $(perl -e 'printf "%.2f", $ARGV[0] - $ARGV[1]' "$stop" "$TAKE_REC_MARK") $counts" >"$DESK_OUT/master.facts"
  faults=$(desk_rate_faults "$rate" "$frames" "$(cut -d' ' -f3 "$DESK_OUT/master.facts")")
  faults+=$(desk_screen_faults "$(desk_windows || true)")
  [ -z "$faults" ] || take_die "the take is not good (the master stays in $DESK_OUT):"$'\n'"$faults"
}

# Quit the app (it saves and ends its server), then end what is left of the
# copy: its processes, its copy, its defaults, its folder. It goes on after
# an error: it is the EXIT trap.
desk_end() {
  set +e
  local pid left
  if [ -n "$DESK_REC_PID" ]; then kill -INT "$DESK_REC_PID" 2>/dev/null; wait "$DESK_REC_PID" 2>/dev/null; DESK_REC_PID=""; fi
  if [ -n "$DESK_PID" ]; then
    kill "$DESK_PID" 2>/dev/null
    take_until 20 desk_app_gone || kill -9 "$DESK_PID" 2>/dev/null
    DESK_PID=""
  fi
  if [ -n "$DESK_DIR" ]; then
    # The server and the sessions run from the copy, in the take folder.
    for pid in $(desk_pids_in "$DESK_DIR/"); do kill "$pid" 2>/dev/null; done
    take_until 10 desk_none_in "$DESK_DIR/"
    for pid in $(desk_pids_in "$DESK_DIR/"); do kill -9 "$pid" 2>/dev/null; done
    left=$(desk_pids_in "$DESK_DIR/")
    [ -z "$left" ] || take_log "these processes of the take did not stop: $left"
  fi
  if [ -n "$DESK_APP" ]; then
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$DESK_APP" >/dev/null 2>&1
    DESK_APP=""
  fi
  defaults delete "$DESK_DOMAIN" >/dev/null 2>&1
  desk_icons_restore
  if [ -n "$DESK_DIR" ]; then rm -rf "$DESK_DIR"; DESK_DIR=""; fi
  desk_unlock
  set -e
}
desk_app_gone() { [ -z "$(desk_pids_of "$DESK_BIN")" ]; }
# The processes with <dir> in their command line: the folder of the take
# (mktemp), so no process of another app.
desk_pids_in() {  # desk_pids_in <dir>
  local pid dir=${1#/private}
  for pid in $(pgrep -f -- "$(printf '%s' "$dir" | sed 's/[][\.*^$+?(){}|]/\\&/g')" || true); do
    [ "$pid" != "$$" ] || continue
    case "$(ps -p "$pid" -o command= 2>/dev/null | sed 's#/private/tmp/#/tmp/#g')" in *"$dir"*) echo "$pid" ;; esac
  done
}
desk_none_in() { [ -z "$(desk_pids_in "$1")" ]; }

# The six frames of the strip: frame i * (frames - 1) / 5.
desk_strip_select() {  # desk_strip_select <frames>
  local i sel=""
  for i in 0 1 2 3 4 5; do sel+="${sel:+"+"}eq(n\\,$((i * ($1 - 1) / 5)))"; done
  echo "$sel"
}

# desk_encode <start s> <end s>: the clip, through the zoom pass of the VM
# take (vm/zoom.py: 1120 px wide, 30 fps, the budget of 400 KB), then the
# strip and the facts. The start and the end are seconds of the master.
desk_encode() {
  local start=${1:?desk_encode <start s> <end s>} end=${2:?} clip="$DESK_OUT/clip.mp4" strip="$DESK_OUT/strip.png"
  local args=(--trim "$start" "$end") frames
  [ -f "$DESK_MASTER" ] || take_die "no master: desk_rec_stop first"
  if [ -s "$TAKE_FOCUS" ]; then args+=(--focus "$TAKE_FOCUS"); fi
  python3 "$TAKE_LIB_DIR/zoom.py" "$DESK_MASTER" "$clip" --scale "$DESK_SCALE" "${args[@]}"
  frames=$(desk_probe "$clip" stream=nb_read_frames)
  ffmpeg -nostdin -loglevel error -y -i "$clip" -vf "select='$(desk_strip_select "$frames")',scale=560:-2,tile=3x2" \
    -frames:v 1 -fps_mode vfr "$strip"
  desk_facts "$clip" "$strip" "$(perl -e 'print $ARGV[1] - $ARGV[0]' "$start" "$end")" "$frames" \
    "$(wc -c <"$clip" | tr -d ' ')" "$(cat "$DESK_OUT/master.facts" 2>/dev/null || true)"
}

# The facts of the ui-review entry (design 012 §6), from values only (a
# test gives it values): desk_facts <clip> <strip> <seconds of the trim>
# <frames of the clip> <bytes> <master facts>.
desk_facts() {
  perl -e '
    my ($clip, $strip, $seconds, $frames, $bytes, $master, $rev, $region, $scale) = @ARGV;
    my $want = int($seconds * 30 + 0.5);
    printf "Clip: %s\n", $clip;
    printf "Length: %.1f s. Size: %d KB (budget 400 KB).\n", $seconds, $bytes / 1024;
    printf "Frames: %d, %d expected (%.1f s at 30 fps)%s.\n", $frames, $want, $seconds,
      abs($frames - $want) <= 1 ? "" : ": FRAMES ARE MISSING";
    my ($rate, $mframes, $mseconds, $cframes, $dup, $drop) = split " ", $master;
    printf "Master: %s fps, %s frames in %s s of the clock. The screen gave no new frame for %s of them; the capture dropped %s.\n",
      $rate // "?", $mframes // "?", $mseconds // "?", $dup // "?", $drop // "?";
    printf "Frame: %s points at scale %s. App: the Debug build of %s.\n", $region, $scale, $rev;
    printf "Strip: %s\n", $strip;
  ' "$1" "$2" "$3" "$4" "$5" "$6" "$DESK_APP_REV" "$DESK_REGION" "$DESK_SCALE"
  echo "Focus timeline (seconds of the master, points of the frame):"
  if [ -s "$TAKE_FOCUS" ]; then sed 's/^/  /' "$TAKE_FOCUS"; else echo "  (none: the whole frame)"; fi
}
