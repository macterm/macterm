# shellcheck shell=bash
# lib.sh: one take of a demo on the desktop, in a hermetic Debug app
# (issue 0842, design 012). A demo script sources it and calls, in this order:
#
#   desk_begin <name>                  the take folder, the lock, the EXIT trap
#   desk_pref <key> <type> <value>     optional: a preference of the take app
#   desk_app <path/to/Macterm Debug.app>
#                                      a copy with its own bundle id, opened
#                                      with open -n; waits for a prompt
#   desk_window <x> <y> <w> <h>        put the window there (points); it is the
#                                      frame of the clip
#   desk_preflight                     stop unless the screen is ready
#   desk_rec_start                     capture at 60 fps, set the start mark
#   ... the steps: desk_key, desk_type, desk_line, desk_mouse, desk_cli,
#       desk_wait_prompt, take_focus before a step that matters ...
#   desk_rec_stop                      stop the capture, check the master
#   desk_end                           quit the app, remove its copy, its
#                                      defaults and its sessions, show the
#                                      desktop icons again (the EXIT trap too)
#   desk_encode [<start s> <end s>]    the zoom pass of vm/zoom.py, the strip
#                                      and the facts of the ui-review entry
#
# The take never touches the live app: the copy has the bundle id
# DESK_DOMAIN, so it has its own defaults domain and its own folder of
# sessions, and its HOME, data, runtime and zmx folders are in DESK_DIR.
# Every CLI call names the socket of the copy.

set -euo pipefail

DESK_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TAKE_LIB_DIR="$DESK_LIB_DIR/../vm"
DESK_DOMAIN=${DESK_DOMAIN:-com.thdxg.macterm.take}
DESK_LOCK=${DESK_LOCK:-/tmp/macterm-take.lock}
DESK_FPS=60
# The most of the master's frames that may be copies of the frame before it.
# More means that the screen did not give a frame each 1/60 s: the content
# steps (the zoom does not, because zoom.py has an output frame for each).
DESK_DUP_MAX=${DESK_DUP_MAX:-10}
# The capture starts to write about this many seconds after its first frame.
# Not measured: the first take measures it (design 012).
DESK_REC_LAG=${DESK_REC_LAG:-0}
DESK_NAME="" DESK_OUT="" DESK_DIR="" DESK_APP="" DESK_APP_SRC="" DESK_BIN="" DESK_CLI=""
DESK_SOCKET="" DESK_PID="" DESK_REC_PID="" DESK_MASTER="" DESK_SCALE=""
DESK_REGION="" DESK_ICONS_WAS="" DESK_SCREEN=""
DESK_PREFS=()
# More `--env NAME=value` for the app (and its panes), from the demo script.
DESK_ENV=(${DESK_ENV[@]+"${DESK_ENV[@]}"})

take_die() { echo "take: $*" >&2; exit 1; }
take_log() { echo "take: $*" >&2; }
# shellcheck source-path=SCRIPTDIR source=../vm/focus.sh
source "$TAKE_LIB_DIR/focus.sh"

# A poll with a deadline: take_until <seconds> <command...>
take_until() {
  local limit=$1 start=$SECONDS; shift
  until "$@"; do
    [ $((SECONDS - start)) -lt "$limit" ] || return 1
    sleep 0.25
  done
}

desk_begin() {
  DESK_NAME=${1:?desk_begin <name>}
  # One take at a time: the copy's defaults domain is the same for all.
  if ! mkdir "$DESK_LOCK" 2>/dev/null; then
    local owner; owner=$(cat "$DESK_LOCK/pid" 2>/dev/null || true)
    if [ -n "$owner" ] && kill -0 "$owner" 2>/dev/null; then
      take_die "another take runs (pid $owner): wait for it"
    fi
    rm -rf "$DESK_LOCK"; mkdir "$DESK_LOCK"
  fi
  echo $$ >"$DESK_LOCK/pid"
  trap desk_end EXIT
  trap 'exit 143' TERM
  trap 'exit 130' INT
  # /tmp, not TMPDIR: the sockets must fit sun_path (104 bytes).
  DESK_DIR=$(mktemp -d /tmp/mdt.XXXXXX)
  DESK_OUT=${DESK_OUT:-$HOME/Desktop/macterm-takes/$DESK_NAME-$(date +%Y%m%d-%H%M%S)}
  mkdir -p "$DESK_OUT"
  take_log "take $DESK_NAME: $DESK_OUT"
}

# desk_pref <key> <type> <value>: `defaults write` in the copy's domain,
# before the app opens (type: -bool, -int, -float, -string).
desk_pref() { DESK_PREFS+=("$1" "$2" "$3"); }

# The CLI of the copy, always with its socket right after the verb: after a
# `pane run` command, --socket is text that the pane gets, and the CLI then
# finds the live app (scripts/record-demos/AGENTS.md).
desk_cli() {
  local noun=${1:?desk_cli <noun> [verb] ...}; shift
  if [ $# -eq 0 ]; then "$DESK_CLI" "$noun" --socket "$DESK_SOCKET"; return; fi
  local verb=$1; shift
  "$DESK_CLI" "$noun" "$verb" --socket "$DESK_SOCKET" "$@"
}

# The pids of the copy's own app binary: a command line that starts with
# its path. The live app and other Debug builds have another path.
desk_app_pids() {
  local pid
  for pid in $(pgrep -f -- "$(printf '%s' "$DESK_BIN" | sed 's/[][\.*^$+?(){}|]/\\&/g')" || true); do
    case "$(ps -p "$pid" -o command= 2>/dev/null)" in "$DESK_BIN"*) echo "$pid" ;; esac
  done
}

desk_app() {
  local src=${1:?desk_app <path/to/X.app>} i before pid
  [ -f "$src/Contents/Info.plist" ] || take_die "not an app: $src"
  case "$src" in /Applications/*) take_die "never the installed app: build the checkout (Debug)" ;; esac
  DESK_APP_SRC=$src
  DESK_APP="$DESK_DIR/Macterm Take.app"
  cp -cR "$src" "$DESK_APP" 2>/dev/null || cp -R "$src" "$DESK_APP"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $DESK_DOMAIN" "$DESK_APP/Contents/Info.plist"
  codesign --force --deep --sign - "$DESK_APP" >/dev/null 2>&1 || take_die "cannot sign the copy of the app"
  DESK_BIN="$DESK_APP/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$DESK_APP/Contents/Info.plist")"
  DESK_CLI="$DESK_APP/Contents/Resources/bin/macterm"
  [ -x "$DESK_CLI" ] || take_die "the app has no CLI: run mise run setup, then build"
  DESK_SOCKET="$DESK_DIR/run/.server"
  defaults delete "$DESK_DOMAIN" >/dev/null 2>&1 || true
  for ((i = 0; i < ${#DESK_PREFS[@]}; i += 3)); do
    defaults write "$DESK_DOMAIN" "${DESK_PREFS[i]}" "${DESK_PREFS[i + 1]}" "${DESK_PREFS[i + 2]}"
  done
  mkdir -p "$DESK_DIR/home"
  before=" $(desk_app_pids | tr '\n' ' ') "
  # Not MACTERM_BENCHMARK: its Darwin notifications reach every bench app of
  # the user, and it turns off the user layer of the ghostty config.
  open -n --env "HOME=$DESK_DIR/home" --env "MACTERM_BENCHMARK_DATA_DIR=$DESK_DIR/data" \
    --env "MACTERM_RUNTIME_DIR=$DESK_DIR/run" --env "ZMX_DIR=$DESK_DIR/zmx" \
    --env "XDG_CONFIG_HOME=$DESK_DIR/home/.config" ${DESK_ENV[@]+"${DESK_ENV[@]}"} "$DESK_APP"
  for _ in $(seq 1 80); do
    for pid in $(desk_app_pids); do
      case "$before" in *" $pid "*) ;; *) DESK_PID=$pid ;; esac
    done
    [ -n "$DESK_PID" ] && break
    sleep 0.25
  done
  [ -n "$DESK_PID" ] || take_die "the app did not start"
  take_log "app pid $DESK_PID, $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$DESK_APP/Contents/Info.plist")"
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
    take_until 2 desk_is_front && return 0
    [ "$i" -lt 8 ] || break
  done
  take_die "the take app is not the frontmost app"
}

# Keys go to the frontmost app: every key checks it first. A take never
# types into another app.
desk_key() {  # desk_key <key code> [command|shift|option|control ...]
  local code=${1:?desk_key <key code> [modifiers]} mods="" m; shift
  for m in "$@"; do mods+="${mods:+, }$m down"; done
  desk_is_front || take_die "the take app is not in front: no key (key code $code)"
  osascript -e "tell application \"System Events\" to key code $code${mods:+ using {$mods}}" >/dev/null
}

desk_type() {  # desk_type <text>
  desk_is_front || take_die "the take app is not in front: no text"
  osascript -e 'on run argv' -e 'tell application "System Events" to keystroke (item 1 of argv)' -e 'end run' "$1" >/dev/null
}

desk_line() { desk_type "$1"; sleep 0.2; desk_key 36; }  # 36: Return

# The pointer, eased on an arc (mouse.js): desk_mouse move|click|drag ...
desk_mouse() {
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
# The pids of the windows in the focused space of AeroSpace; nothing when
# AeroSpace does not run.
desk_aerospace_pids() {
  command -v aerospace >/dev/null || return 0
  aerospace list-windows --workspace focused --format '%{app-pid}' 2>/dev/null || true
}

# desk_window <x> <y> <w> <h>: the take window at that rect (points), floating
# in AeroSpace. The rect is the frame of the clip.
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
    end tell" >/dev/null
  DESK_REGION="$x $y $w $h"
}

# desk_faults: what keeps the take from recording, one line each; nothing
# when the screen is ready. It reads desk_grants, desk_windows,
# desk_aerospace_pids and desk_front_pid, so a test gives it stub screens.
desk_faults() {
  local grants
  grants=$(desk_grants)
  case "$grants" in *accessibility=1*) ;; *) echo "Accessibility is not granted to the app that runs the take" ;; esac
  case "$grants" in *screen=1*) ;; *) echo "Screen Recording is not granted to the app that runs the take" ;; esac
  if [ -z "$DESK_REGION" ]; then echo "no frame: call desk_window first"; return 0; fi
  local rx ry rw rh
  read -r rx ry rw rh <<<"$DESK_REGION"
  # A window of another app inside the frame. An overlap of less than 2
  # points does not count: AeroSpace keeps a hidden window 1 point on screen.
  desk_windows | awk -F'|' -v p="$DESK_PID" -v rx="$rx" -v ry="$ry" -v rw="$rw" -v rh="$rh" '
    function min(a, b) { return a < b ? a : b }
    function max(a, b) { return a > b ? a : b }
    $3 == 0 && $1 != p && $6 >= 4 && $7 >= 4 {
      ow = min($4 + $6, rx + rw) - max($4, rx); oh = min($5 + $7, ry + rh) - max($5, ry)
      if (ow >= 2 && oh >= 2) print "a window of " $2 " is in the frame: " $8
    }'
  # A notification banner. Notification Center always has a window over the
  # whole screen; a banner is a narrow one.
  desk_windows | awk -F'|' '$2 == "Notification Center" && $3 > 0 && $6 >= 4 && $6 < 800 && $7 >= 4 {
      print "a notification banner shows: close it"; exit }'
  local pid others=""
  for pid in $(desk_aerospace_pids); do [ "$pid" = "$DESK_PID" ] || others+=" $pid"; done
  [ -z "$others" ] || echo "the focused space of AeroSpace has other windows (pids$others): use an empty one"
  [ "$(desk_front_pid)" = "$DESK_PID" ] || echo "the take app is not the frontmost app"
}

# The desktop icons go away for the take; desk_end shows them again.
desk_finder() { killall Finder 2>/dev/null || true; sleep 2.5; }
desk_icons_hide() {
  [ -z "$DESK_ICONS_WAS" ] || return 0
  DESK_ICONS_WAS=$(defaults read com.apple.finder CreateDesktop 2>/dev/null || echo absent)
  defaults write com.apple.finder CreateDesktop -bool false
  desk_finder
}
desk_icons_restore() {
  [ -n "$DESK_ICONS_WAS" ] || return 0
  if [ "$DESK_ICONS_WAS" = absent ]; then defaults delete com.apple.finder CreateDesktop 2>/dev/null || true
  else defaults write com.apple.finder CreateDesktop -bool "$([ "$DESK_ICONS_WAS" = 1 ] && echo true || echo false)"; fi
  DESK_ICONS_WAS=""
  desk_finder
}

desk_preflight() {
  local faults
  command -v ffmpeg >/dev/null || take_die "ffmpeg is not installed"
  desk_icons_hide
  desk_activate
  faults=$(desk_faults)
  [ -z "$faults" ] || take_die "the screen is not ready:"$'\n'"$faults"
  take_log "preflight ok: leave the keyboard and the pointer alone"
}

# The avfoundation index of the main screen (it moves when cameras come and go).
desk_screen_device() {
  { ffmpeg -hide_banner -f avfoundation -list_devices true -i "" 2>&1 || true; } |
    awk -F'[][]' '/Capture screen 0/ {print $4; exit}'
}

# The crop of the capture, in pixels: the region (points) times the scale.
desk_crop() {  # desk_crop <x> <y> <w> <h> <scale>
  echo "crop=$(($3 * $5)):$(($4 * $5)):$(($1 * $5)):$(($2 * $5))"
}

desk_rec_start() {
  [ -n "$DESK_REGION" ] || take_die "desk_rec_start before desk_window"
  local dev rx ry rw rh
  read -r rx ry rw rh <<<"$DESK_REGION"
  dev=$(desk_screen_device)
  [ -n "$dev" ] || take_die "ffmpeg finds no screen to capture"
  DESK_SCALE=$(desk_screen scale)
  DESK_MASTER="$DESK_OUT/take.mov"
  rm -f "$DESK_MASTER"
  desk_activate
  # A constant 60 fps (-fps_mode cfr): the master has a frame each 1/60 s,
  # also where the screen gave none (a copy of the frame before it).
  ffmpeg -hide_banner -f avfoundation -capture_cursor 1 -framerate "$DESK_FPS" -i "$dev:none" \
    -vf "$(desk_crop "$rx" "$ry" "$rw" "$rh" "$DESK_SCALE")" -fps_mode cfr -r "$DESK_FPS" \
    -c:v h264_videotoolbox -b:v 40M -pix_fmt yuv420p "$DESK_MASTER" </dev/null >"$DESK_OUT/capture.log" 2>&1 &
  DESK_REC_PID=$!
  take_until 15 test -s "$DESK_MASTER" || { cat "$DESK_OUT/capture.log" >&2; take_die "the capture did not start"; }
  TAKE_REC_MARK=$(perl -e 'printf "%.3f", $ARGV[0] - $ARGV[1]' "$(take_now)" "$DESK_REC_LAG")
  TAKE_FOCUS="$DESK_OUT/take.focus.jsonl"
  TAKE_FOCUS_DX=$rx TAKE_FOCUS_DY=$ry
  : >"$TAKE_FOCUS"
  take_log "recording ${rw}x${rh} at $rx,$ry (scale $DESK_SCALE), start mark $TAKE_REC_MARK"
  desk_activate
}

# The last progress line of ffmpeg: "<frames> <dup> <drop>".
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

# desk_rate_faults <r_frame_rate> <frames> <duration s> <dup>: what is wrong
# with a master, one line each.
desk_rate_faults() {
  perl -e '
    my ($rate, $frames, $duration, $dup, $fps, $max) = @ARGV;
    print "the master is $rate fps, not $fps/1\n" if $rate ne "$fps/1";
    my $want = int($duration * $fps + 0.5);
    print "the master has $frames frames, $want expected ($duration s at $fps fps)\n" if abs($frames - $want) > 2;
    printf "%.0f %% of the frames are copies (more than %d %%): the screen gave fewer frames\n", 100 * $dup / $frames, $max
      if $frames > 0 && 100 * $dup / $frames > $max;
  ' "$1" "$2" "$3" "$4" "$DESK_FPS" "$DESK_DUP_MAX"
}

desk_probe() {  # desk_probe <file> <entries>: one ffprobe value
  ffprobe -v error -select_streams v:0 -count_frames -show_entries "$2" -of default=nw=1:nk=1 "$1" | head -n 1
}

desk_rec_stop() {
  [ -n "$DESK_REC_PID" ] || take_die "desk_rec_stop before desk_rec_start"
  kill -INT "$DESK_REC_PID" 2>/dev/null || true
  wait "$DESK_REC_PID" 2>/dev/null || true
  DESK_REC_PID=""
  local rate frames duration counts faults
  rate=$(desk_probe "$DESK_MASTER" stream=r_frame_rate)
  frames=$(desk_probe "$DESK_MASTER" stream=nb_read_frames)
  duration=$(ffprobe -v error -show_entries format=duration -of default=nw=1:nk=1 "$DESK_MASTER")
  counts=$(desk_capture_counts "$DESK_OUT/capture.log")
  faults=$(desk_rate_faults "$rate" "$frames" "$duration" "$(cut -d' ' -f2 <<<"$counts")")
  echo "$rate $frames $duration $counts" >"$DESK_OUT/master.facts"
  [ -z "$faults" ] || take_log "the master: $faults"
}

# Quit the app (it saves and ends its server), then end what is left of the
# copy: its sessions, its copy, its defaults, its folder.
desk_end() {
  local pid
  if [ -n "$DESK_REC_PID" ]; then kill -INT "$DESK_REC_PID" 2>/dev/null || true; wait "$DESK_REC_PID" 2>/dev/null || true; DESK_REC_PID=""; fi
  if [ -n "$DESK_PID" ]; then
    kill "$DESK_PID" 2>/dev/null || true
    take_until 20 desk_app_gone || kill -9 "$DESK_PID" 2>/dev/null || true
    DESK_PID=""
  fi
  if [ -n "$DESK_APP" ]; then
    # The server and the sessions run from the copy's bundle.
    for pid in $(pgrep -f -- "$DESK_DIR/" || true); do
      case "$(ps -p "$pid" -o command= 2>/dev/null)" in *"$DESK_DIR/"*) kill "$pid" 2>/dev/null || true ;; esac
    done
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$DESK_APP" >/dev/null 2>&1 || true
    defaults delete "$DESK_DOMAIN" >/dev/null 2>&1 || true
    DESK_APP=""
  fi
  desk_icons_restore
  if [ -n "$DESK_DIR" ]; then rm -rf "$DESK_DIR"; DESK_DIR=""; fi
  if [ "$(cat "$DESK_LOCK/pid" 2>/dev/null)" = "$$" ]; then rm -rf "$DESK_LOCK"; fi
}
desk_app_gone() { [ -z "$(desk_app_pids)" ]; }

# The six frames of the strip: frame i * (frames - 1) / 5.
desk_strip_select() {  # desk_strip_select <frames>
  local i sel=""
  for i in 0 1 2 3 4 5; do sel+="${sel:+"+"}eq(n\\,$((i * ($1 - 1) / 5)))"; done
  echo "$sel"
}

# desk_encode [<start s> <end s>]: the clip, through the zoom pass of the VM
# take (vm/zoom.py: 1120 px wide, 30 fps, the budget of 400 KB), then the
# strip and the facts. The start and the end are seconds of the master.
desk_encode() {
  local clip="$DESK_OUT/clip.mp4" strip="$DESK_OUT/strip.png" args=() frames
  [ -f "$DESK_MASTER" ] || take_die "no master: desk_rec_stop first"
  if [ $# -ge 2 ]; then args+=(--trim "$1" "$2"); fi
  if [ -s "$TAKE_FOCUS" ]; then args+=(--focus "$TAKE_FOCUS"); fi
  python3 "$TAKE_LIB_DIR/zoom.py" "$DESK_MASTER" "$clip" --scale "$DESK_SCALE" ${args[@]+"${args[@]}"}
  frames=$(desk_probe "$clip" stream=nb_read_frames)
  ffmpeg -nostdin -loglevel error -y -i "$clip" -vf "select='$(desk_strip_select "$frames")',scale=560:-2,tile=3x2" \
    -frames:v 1 -fps_mode vfr "$strip"
  desk_report "$clip" "$strip"
}

# The facts of the ui-review entry (design 012 §6), from the files.
desk_report() {  # desk_report <clip> <strip>
  local clip=$1 strip=$2 duration frames bytes src_rev
  duration=$(ffprobe -v error -show_entries format=duration -of default=nw=1:nk=1 "$clip")
  frames=$(desk_probe "$clip" stream=nb_read_frames)
  bytes=$(wc -c <"$clip" | tr -d ' ')
  src_rev=$(git -C "$(dirname "$DESK_APP_SRC")" rev-parse --short HEAD 2>/dev/null || echo unknown)
  desk_facts "$clip" "$strip" "$duration" "$frames" "$bytes" "$(cat "$DESK_OUT/master.facts" 2>/dev/null)" "$src_rev"
}

# desk_facts <clip> <strip> <duration> <frames> <bytes> <master facts> <rev>:
# the text, from values only (a test gives it values).
desk_facts() {
  local clip=$1 strip=$2 duration=$3 frames=$4 bytes=$5 master=$6 rev=$7
  perl -e '
    my ($clip, $strip, $duration, $frames, $bytes, $master, $rev, $region, $scale) = @ARGV;
    my $want = int($duration * 30 + 0.5);
    printf "Clip: %s\n", $clip;
    printf "Length: %.1f s. Size: %d KB (budget 400 KB).\n", $duration, $bytes / 1024;
    printf "Frames: %d, %d expected (%.1f s at 30 fps)%s.\n", $frames, $want, $duration,
      abs($frames - $want) <= 1 ? "" : ": FRAMES ARE MISSING";
    my ($rate, $mframes, $mduration, $cframes, $dup, $drop) = split " ", $master;
    printf "Master: %s fps, %s frames in %.1f s; the capture copied %s frames and dropped %s.\n",
      $rate // "?", $mframes // "?", $mduration // 0, $dup // "?", $drop // "?";
    printf "Frame: %s points at scale %s. App: the Debug build of %s.\n", $region, $scale, $rev;
    printf "Strip: %s\n", $strip;
  ' "$clip" "$strip" "$duration" "$frames" "$bytes" "$master" "$rev" "$DESK_REGION" "$DESK_SCALE"
  echo "Focus timeline (seconds of the master, points of the frame):"
  if [ -s "$TAKE_FOCUS" ]; then sed 's/^/  /' "$TAKE_FOCUS"; else echo "  (none: the whole frame)"; fi
}
