#!/bin/bash
# 02-remote-host.sh: demo 2 of design 012 §5, on the desktop. A remote host
# needs no set-up and one login: New Remote Project, the host, one login
# sheet, and the panes open on the host. Keys only.
#
#   scripts/record-demos/desktop/02-remote-host.sh <path/to/Macterm Debug.app>
#
# Writes take.mov, take.focus.jsonl, clip.mp4 and strip.png to DESK_OUT, and
# prints the facts of the ui-review entry. Positions are points of the screen.
# TRIAL=1 stops after the first screen of the palette and takes a picture
# (trial.png), to place the focus regions. TRIAL=2 goes on to the login sheet.
APP=${1:?02-remote-host.sh <path/to/X.app>}
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "$(dirname "$0")/lib.sh"

# The frame of the clip (the take window) and the regions that the zoom shows.
FX=${FX:-420} FY=${FY:-120} FW=${FW:-1120} FH=${FH:-700}
# The login sheet, in the middle of the palette.
LX=${LX:-719} LY=${LY:-308} LW=${LW:-520} LH=${LH:-325}
# The sidebar with the new project, and the panes.
SX=${SX:-$FX} SY=${SY:-$((FY + 40))} SW=${SW:-560} SH=${SH:-350}

# The host: a podman container with sshd and zmx (remote/Containerfile). The
# take runs it on a port of 127.0.0.1 and adds a marked `Host` block at the
# start of ~/.ssh/config: ssh reads the passwd home, not $HOME, so the copy
# of the app cannot have a config of its own. The block and the container
# are removed at the end (the EXIT trap too).
HOST_ALIAS=demo-box
HOST_USER=demo
HOST_PORT=${HOST_PORT:-2232}
HOST_PASSWORD=tidepool42lantern
HOST_MARKER=macterm-demo-container
HOST_IMAGE=macterm-demo-remote
HOST_CONTAINER=macterm-demo-desktop
HOST_DIR="$DESK_LIB_DIR/../remote"
HOST_MARK="macterm take 0832"
HOST_UP=""
SSH_CONFIG="$HOME/.ssh/config"
command -v podman >/dev/null 2>&1 || PATH="/opt/podman/bin:$PATH"

host_block() {
  echo "# >>> $HOST_ALIAS ($HOST_MARK) >>>"
  echo "Host $HOST_ALIAS"
  echo "  HostName localhost"
  echo "  AddressFamily inet"
  echo "  Port $HOST_PORT"
  echo "  User $HOST_USER"
  # The pane must get the login: no key, no agent, no shared connection.
  echo "  PubkeyAuthentication no"
  echo "  PreferredAuthentications password"
  echo "  StrictHostKeyChecking no"
  echo "  UserKnownHostsFile /dev/null"
  echo "  LogLevel ERROR"
  echo "# <<< $HOST_ALIAS ($HOST_MARK) <<<"
}

# Remove the block of this take from a config file.
host_unblock() {  # host_unblock <file>
  [ -f "$1" ] || return 0
  grep -qF "($HOST_MARK)" "$1" || return 0
  awk -v s="# >>> $HOST_ALIAS ($HOST_MARK) >>>" -v e="# <<< $HOST_ALIAS ($HOST_MARK) <<<" '
    $0 == s {skip = 1}
    skip {if ($0 == e) {skip = 0; blank = 1}; next}
    blank && $0 == "" {blank = 0; next}
    {blank = 0; print}' "$1" >"$1.take-new" && cat "$1.take-new" >"$1" && rm -f "$1.take-new"
}

# The key of the check: always the key, whatever the block says.
host_ssh() {
  ssh -F /dev/null -p "$HOST_PORT" -o BatchMode=yes -o ConnectTimeout=3 -o StrictHostKeyChecking=no \
    -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o PubkeyAuthentication=yes \
    -o PreferredAuthentications=publickey -o IdentityFile="$HOST_DIR/id_ed25519" -o IdentitiesOnly=yes \
    "$HOST_USER@localhost" "$@"
}

host_up() {
  local i marker
  podman info >/dev/null 2>&1 || {
    take_log "starting the podman machine"
    podman machine start >/dev/null 2>&1 || true
    take_until 90 podman info >/dev/null 2>&1 || take_die "the podman machine did not come up"
  }
  [ -f "$HOST_DIR/id_ed25519" ] || ssh-keygen -q -t ed25519 -N "" -C "$HOST_ALIAS" -f "$HOST_DIR/id_ed25519"
  chmod 600 "$HOST_DIR/id_ed25519"
  cp "$HOST_DIR/id_ed25519.pub" "$HOST_DIR/authorized_keys"
  take_log "building $HOST_IMAGE"
  podman build -q --build-arg DEMO_PASSWORD="$HOST_PASSWORD" -t "$HOST_IMAGE" \
    -f "$HOST_DIR/Containerfile" "$HOST_DIR" >/dev/null || take_die "podman build failed"
  podman rm -f "$HOST_CONTAINER" >/dev/null 2>&1 || true
  HOST_UP=1
  podman run -d --name "$HOST_CONTAINER" --hostname "$HOST_ALIAS" -p "127.0.0.1:$HOST_PORT:22" "$HOST_IMAGE" >/dev/null ||
    take_die "podman run failed"
  mkdir -p "$HOME/.ssh"
  touch "$SSH_CONFIG"
  chmod 600 "$SSH_CONFIG"
  host_unblock "$SSH_CONFIG"
  { host_block; echo; cat "$SSH_CONFIG"; } >"$SSH_CONFIG.take-new" && cat "$SSH_CONFIG.take-new" >"$SSH_CONFIG" && rm -f "$SSH_CONFIG.take-new"
  # The palette of the copy lists the hosts of its own $HOME.
  mkdir -p "$DESK_DIR/home/.ssh"
  host_block >"$DESK_DIR/home/.ssh/config"
  take_until 30 host_ssh true >/dev/null 2>&1 || take_die "$HOST_ALIAS did not answer ssh in 30 s"
  # Never go on against something that is not the container.
  marker=$(host_ssh cat /etc/macterm-demo 2>/dev/null || true)
  [ "$marker" = "$HOST_MARKER" ] || take_die "$HOST_USER@$HOST_ALIAS is not the demo container (marker '$marker')"
  i=$(ssh -G "$HOST_ALIAS" | awk '$1 == "hostname" {print $2}')
  [ "$i" = localhost ] || take_die "ssh resolves $HOST_ALIAS to '$i', not localhost"
  take_log "host up: $HOST_USER@$HOST_ALIAS = localhost:$HOST_PORT, password login"
}

# The container first, then the block.
host_down() {
  [ -n "$HOST_UP" ] || return 0
  podman rm -f "$HOST_CONTAINER" >/dev/null 2>&1 || true
  host_unblock "$SSH_CONFIG"
  HOST_UP=""
  take_log "host down"
}

# The key codes of the keys that the take presses.
K_P=35 K_RETURN=36
# `pane dump` does not read a remote pane in this build (it looks for a local
# zmx session: no zmx session named "macterm-demobox-..."), so the wait is on
# `pane list`: the shell has reported its title (the host and the folder) and
# the pane is idle. A remote pane starts blank, because the shell printed its
# prompt before the session had a client. Ctrl-L, after the login, asks it
# for a new one.
remote_idle() { desk_cli pane list 2>/dev/null | grep -Eq "bash +$HOST_ALIAS:~ +idle"; }
remote_prompt() {
  take_until 90 remote_idle || take_die "the remote pane is not idle in 90 s"
  desk_cli pane key ctrl+l >/dev/null 2>&1 || true
  sleep 0.8 # the new prompt is drawn
}
# The project list has a line that matches.
listed() { desk_cli project list 2>/dev/null | grep -Eq "$1"; }

desk_begin 02-remote-host
# The EXIT trap of the library ends the app first, then the host.
trap 'desk_end; host_down' EXIT
desk_app "$APP"
take_log "server: $(desk_cli status | tr '\n' ' ')"
# The first picture: a clean screen in a short path, with no welcome text of
# the shell and no path of the take folder.
desk_cli pane run "cd /Users/Shared; clear" >/dev/null
sleep 1
desk_wait_prompt
host_up
desk_window "$FX" "$FY" "$FW" "$FH"
sleep 2 # the window settles
desk_preflight

# Off camera: the palette on its first screen.
if [ -n "${TRIAL:-}" ]; then
  desk_key $K_P command
  sleep 0.6
  desk_type "New Remote Project"
  sleep 0.6
  desk_key $K_RETURN
  sleep 0.8
  desk_type "$HOST_ALIAS"
  sleep 0.6
  screencapture -x "$DESK_OUT/trial-host.png"
  desk_key $K_RETURN
  sleep 0.8
  screencapture -x "$DESK_OUT/trial-folder.png"
  desk_key $K_RETURN
  sleep 3
  screencapture -x "$DESK_OUT/trial-login.png"
  take_log "trial pictures in $DESK_OUT"
  if [ "$TRIAL" = 2 ]; then
    desk_type "$HOST_PASSWORD"
    sleep 0.3
    desk_key $K_RETURN
    for i in 1 2 3 4 5 6; do sleep 4; screencapture -x "$DESK_OUT/trial-after-$i.png"; done
  fi
  exit 0
fi

desk_rec_start
sleep 0.8 # a beat on the first picture
START=$(perl -e 'printf "%.2f", $ARGV[0] - $ARGV[1]' "$(take_now)" "$TAKE_REC_MARK")

# The palette has no CLI view, so its steps take short beats. The zoom goes to
# the sheets while ssh connects, so that it has arrived when a sheet shows.
take_focus full
desk_key $K_P command
sleep 0.5 # the palette opens
desk_type "New Remote Project"
sleep 0.5
desk_key $K_RETURN
sleep 0.7
desk_type "$HOST_ALIAS"
sleep 0.5
desk_key $K_RETURN # the host: step 2, its folder
sleep 0.5
take_focus "$LX" "$LY" "$LW" "$LH"
desk_key $K_RETURN # New Project "demo-box:~": ssh asks for the password
sleep 2 # the login sheet shows, and the zoom has arrived
desk_type "$HOST_PASSWORD"
sleep 0.3
desk_key $K_RETURN # the login
sleep 2.5 # the question before the install of the server
desk_key $K_RETURN # Install (the default button)
take_until 120 listed " $HOST_ALIAS|demo " || take_die "the project did not appear"
remote_prompt
take_focus full
sleep 2 # the zoom out arrives; the sidebar and the pane show
END=$(perl -e 'printf "%.2f", $ARGV[0] - $ARGV[1]' "$(take_now)" "$TAKE_REC_MARK")
take_log "$(desk_cli project list | tr '\n' ';')"

desk_rec_stop
desk_end
host_down
desk_encode "$START" "$END"
