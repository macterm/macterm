#!/bin/bash
# setup.sh: make the machine state of the macterm VM tool (README.md).
#
#   scripts/vm/setup.sh
#
# It makes, when they are not there:
#   - the state folder ($MACTERM_VM_HOME, default ~/.local/share/macterm-vm)
#     and its run/ folder;
#   - venv/: Python 3.9 with vncdotool 1.4.2;
#   - id_ed25519: the ssh key of the VM. A new key works only after its
#     public half is in admin's authorized_keys of macterm-base (README.md,
#     "The base image").
#   - README.md: a copy of the README of this folder, which the skill of the
#     user agent names. Setup writes it again when it is not the same.
# It changes nothing else that is already there, and it starts no VM.
# MACTERM_VM_HOME is only for a test of this script: `vm` always uses the
# default folder.
set -euo pipefail

STATE="${MACTERM_VM_HOME:-$HOME/.local/share/macterm-vm}"
PYTHON=/usr/bin/python3
VNCDOTOOL=1.4.2

mkdir -p "$STATE/run"
chmod 700 "$STATE/run"

if "$STATE/venv/bin/python" -c "import vncdotool" 2>/dev/null \
   && [ "$("$STATE/venv/bin/pip" show vncdotool 2>/dev/null | sed -n 's/^Version: //p')" = "$VNCDOTOOL" ]; then
  echo "venv: ok"
else
  [ ! -e "$STATE/venv" ] || { echo "setup: $STATE/venv is there but has no vncdotool $VNCDOTOOL; remove it and run again" >&2; exit 1; }
  version=$("$PYTHON" -c 'import sys; print("%d.%d" % sys.version_info[:2])')
  [ "$version" = 3.9 ] || echo "setup: $PYTHON is Python $version, not 3.9 (tested on 3.9)" >&2
  "$PYTHON" -m venv "$STATE/venv"
  "$STATE/venv/bin/pip" install --quiet "vncdotool==$VNCDOTOOL"
  echo "venv: made"
fi

if [ -f "$STATE/id_ed25519" ]; then
  echo "key: ok"
else
  ssh-keygen -q -t ed25519 -N "" -C macterm-vm -f "$STATE/id_ed25519"
  echo "key: made. Add this line to /Users/admin/.ssh/authorized_keys in macterm-base:"
  cat "$STATE/id_ed25519.pub"
fi

[ -x "$HOME/.local/bin/tart" ] || echo "setup: no ~/.local/bin/tart (README.md, \"Parts\")" >&2

if cmp -s "$(dirname "$0")/README.md" "$STATE/README.md"; then
  echo "README: ok"
else
  cp "$(dirname "$0")/README.md" "$STATE/.README.md.new"
  mv "$STATE/.README.md.new" "$STATE/README.md"
  echo "README: copied"
fi
