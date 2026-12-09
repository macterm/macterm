#!/bin/bash
# shellcheck shell=bash
# host.sh: the remote host of a take in the VM. It is a podman container on
# this Mac (scripts/record-demos/remote/Containerfile: sshd, vim, the zmx of
# v1, no v2 server), published only on the address of the Mac on the VM's
# network, and an ssh alias in the guest that points at it.
#
# lib.sh sources it. After take_begin, a demo calls:
#
#   host_up [key|password]   start the container, write the alias in the
#                            guest, wait until the alias answers with the
#                            marker of the image
#   host_ssh <command>       run a command on the host from the guest, with the key
#   host_down                remove the alias from the guest and the container
#                            (take_end does it too)
#
# For a slot that a user agent claimed with `vm fresh`:
#
#   scripts/record-demos/vm/host.sh -s <slot> up [key|password]
#   scripts/record-demos/vm/host.sh -s <slot> down
#
# The guest has no podman (design 012 §2), so the container runs on the Mac.
# The guest reaches the Mac at its default gateway, which is the address of
# the Mac on Tart's bridge (192.168.64.1 by default). The container is
# published on that address only, never on all addresses, so no other
# machine on the network of the Mac can reach it.
#
# A take never trusts the alias by its name: host_up refuses to go on unless
# the alias answers with the marker of the image (/etc/macterm-demo), so a
# name collision can never point a take at a real machine.

HOST_ALIAS=${HOST_ALIAS:-demo-box}
HOST_USER=demo
HOST_PORT=${HOST_PORT:-2222}
HOST_CONTAINER=macterm-demo-vm
# The image and the password are the ones of record-demos.sh, so the two
# share one build.
HOST_IMAGE=macterm-demo-remote
HOST_PASSWORD=tidepool42lantern
HOST_MARKER=macterm-demo-container
# HOST_DIR: the build context (a test gives its own).
HOST_DIR=${HOST_DIR:-"$(cd "$(dirname "${BASH_SOURCE[0]}")/../remote" && pwd)"}
HOST_KEY="$HOST_DIR/id_ed25519"
# The key and the alias block in the guest.
HOST_GUEST_KEY=".ssh/$HOST_ALIAS-macterm-take"
HOST_BLOCK_START="# >>> $HOST_ALIAS (macterm take) >>>"
HOST_BLOCK_END="# <<< $HOST_ALIAS (macterm take) <<<"
HOST_UP=""
HOST_ADDRESS=""

# podman of the podman installer, when podman is not on PATH.
command -v podman >/dev/null 2>&1 || PATH="/opt/podman/bin:$PATH"

# The address of the Mac on the VM's network: the guest's default gateway.
host_address() {
  local gw
  gw=$(take_ssh "route -n get default" | awk '$1 == "gateway:" {print $2}')
  [[ "$gw" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || take_die "the guest has no IPv4 default gateway: '$gw'"
  echo "$gw"
}

# Fail closed: publish only on an address of a bridge of this Mac (Tart's
# network), never on an address of another network.
host_bridge_check() {
  local ip=$1 iface
  iface=$(ifconfig -a | awk -v ip="$ip" '/^[^ \t]/ {i = $1} $1 == "inet" && $2 == ip {print i}')
  [[ "$iface" == bridge* ]] || take_die "$ip is not the address of a bridge of this Mac ('$iface'): no container is published there"
}

host_podman_ready() {
  command -v podman >/dev/null || take_die "podman not found (/opt/podman/bin)"
  podman info >/dev/null 2>&1 && return 0
  take_log "starting the podman machine"
  podman machine start >/dev/null 2>&1 || true
  take_until 90 podman info >/dev/null 2>&1 || take_die "the podman machine did not come up"
}

# The ssh options that force the key, whatever the alias's block says (an
# option on the command line wins over ~/.ssh/config).
HOST_KEY_OPTS="-o BatchMode=yes -o ConnectTimeout=3 -o PubkeyAuthentication=yes -o PreferredAuthentications=publickey -o IdentityFile=~/$HOST_GUEST_KEY -o IdentitiesOnly=yes"

host_ssh() {
  local args="" a
  for a in "$@"; do args+=" $(printf '%q' "$a")"; done
  take_ssh "ssh $HOST_KEY_OPTS $HOST_USER@$HOST_ALIAS$args"
}

host_answers() { host_ssh true >/dev/null 2>&1; }

# The alias block for the guest's ~/.ssh/config. It goes first, because ssh
# keeps the first value that it finds for each keyword.
host_block() {
  local auth=$1
  echo "$HOST_BLOCK_START"
  echo "Host $HOST_ALIAS"
  echo "  HostName $HOST_ADDRESS"
  echo "  Port $HOST_PORT"
  echo "  User $HOST_USER"
  if [ "$auth" = password ]; then
    # The pane must get the login: no key, no agent.
    echo "  PubkeyAuthentication no"
    echo "  PreferredAuthentications password"
  else
    echo "  IdentityFile ~/$HOST_GUEST_KEY"
    echo "  IdentitiesOnly yes"
  fi
  # Each container has a new host key.
  echo "  StrictHostKeyChecking no"
  echo "  UserKnownHostsFile /dev/null"
  echo "  LogLevel ERROR"
  echo "$HOST_BLOCK_END"
  echo
}

# Removes the block from the guest's config: the lines from the start mark
# to the end mark.
HOST_UNBLOCK="f=~/.ssh/config; if [ -f \$f ]; then awk -v s=\"$HOST_BLOCK_START\" -v e=\"$HOST_BLOCK_END\" '\$0 == s {skip = 1} !skip {print} \$0 == e {skip = 0}' \$f > \$f.new && mv \$f.new \$f && chmod 600 \$f; fi"

host_up() {
  local auth=${1:-key}
  case "$auth" in key|password) ;; *) take_die "host_up [key|password]" ;; esac
  [ -n "${TAKE_SLOT:-}" ] || take_die "host_up before take_begin: the host needs the VM's network"
  HOST_ADDRESS=$(host_address)
  host_bridge_check "$HOST_ADDRESS"
  host_podman_ready
  [ -f "$HOST_DIR/Containerfile" ] || take_die "missing $HOST_DIR/Containerfile"
  if [ ! -f "$HOST_KEY" ]; then
    ssh-keygen -q -t ed25519 -N "" -C "$HOST_ALIAS" -f "$HOST_KEY"
  fi
  chmod 600 "$HOST_KEY"
  cp "$HOST_KEY.pub" "$HOST_DIR/authorized_keys"
  take_log "building $HOST_IMAGE (the first build downloads its packages)"
  podman build -q --build-arg DEMO_PASSWORD="$HOST_PASSWORD" -t "$HOST_IMAGE" \
    -f "$HOST_DIR/Containerfile" "$HOST_DIR" >/dev/null || take_die "podman build failed"
  podman rm -f "$HOST_CONTAINER" >/dev/null 2>&1 || true
  HOST_UP=1
  # The prompt in a pane shows the name of the alias.
  podman run -d --name "$HOST_CONTAINER" --hostname "$HOST_ALIAS" \
    -p "$HOST_ADDRESS:$HOST_PORT:22" "$HOST_IMAGE" >/dev/null || take_die "podman run failed"

  take_ssh "mkdir -p ~/.ssh && chmod 700 ~/.ssh && cat > ~/$HOST_GUEST_KEY && chmod 600 ~/$HOST_GUEST_KEY" <"$HOST_KEY"
  host_block "$auth" |
    take_ssh "$HOST_UNBLOCK; f=~/.ssh/config; touch \$f; { cat; cat \$f; } > \$f.new && mv \$f.new \$f && chmod 600 \$f"

  take_until 30 host_answers || take_die "$HOST_ALIAS did not answer ssh in 30 s"
  # Never go on against something that is not the container: the alias can
  # have the name of a real host.
  local marker
  marker=$(host_ssh cat /etc/macterm-demo 2>/dev/null || true)
  [ "$marker" = "$HOST_MARKER" ] || take_die "$HOST_USER@$HOST_ALIAS is not the demo container (marker '$marker')"
  take_log "host up: $HOST_USER@$HOST_ALIAS = $HOST_ADDRESS:$HOST_PORT, $auth login, $(host_ssh zmx version 2>/dev/null | head -1)"
}

host_down() {
  [ -n "$HOST_UP" ] || return 0
  if [ -n "${TAKE_SLOT:-}" ]; then
    take_ssh "$HOST_UNBLOCK; rm -f ~/$HOST_GUEST_KEY" >/dev/null 2>&1 || true
  fi
  podman rm -f "$HOST_CONTAINER" >/dev/null 2>&1 || true
  HOST_UP=""
  take_log "host down"
}

# The command line, for a slot that a user agent claimed.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -euo pipefail
  VM="${MACTERM_VM:-$(dirname "${BASH_SOURCE[0]}")/../../vm/vm}"
  take_die() { echo "host: $*" >&2; exit 1; }
  take_log() { echo "host: $*" >&2; }
  take_ssh() { "$VM" -s "$TAKE_SLOT" ssh "$@"; }
  take_until() {
    local limit=$1 start=$SECONDS; shift
    until "$@"; do
      [ $((SECONDS - start)) -lt "$limit" ] || return 1
      sleep 0.5
    done
  }
  usage="host.sh -s <slot> up [key|password] | down"
  [ "${1:-}" = -s ] && [ -n "${2:-}" ] || take_die "$usage"
  TAKE_SLOT=$2
  case "${3:-}" in
    up)
      # A failure removes what it made.
      trap 'host_down' EXIT
      host_up "${4:-key}"
      trap - EXIT
      ;;
    down) HOST_UP=1; host_down ;;
    *) take_die "$usage" ;;
  esac
fi
