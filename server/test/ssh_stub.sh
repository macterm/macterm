#!/bin/bash
# A stand-in for ssh on the local server's PATH (test/forward_v2.bats). It
# logs each call to $T/ssh.log. A master is up when a file is at its path.
#
# - `-G`: a config for `me@box:22`, with `controlpath $STUB_CONTROLPATH`
#   when that is set.
# - `-O check -S <path>`: exit 0 when the master is up, else ssh's error
#   and 255.
# - A channel (`-S <path> ... -- <host> <command>`): 255 when the master is
#   down; else a line of noise, as a shell rc file can write, then the
#   command, run with the host's home folder and runtime folder.
printf '%s\n' "$*" >>"$T/ssh.log"
path=""
prev=""
for a in "$@"; do
  [[ "$prev" == "-S" ]] && path="$a"
  prev="$a"
done
for a in "$@"; do
  case "$a" in
    -G)
      printf 'user me\nhostname box\nport 22\n'
      [[ -n "${STUB_CONTROLPATH:-}" ]] && printf 'controlpath %s\n' "$STUB_CONTROLPATH"
      exit 0
      ;;
    check)
      if [[ -e "$path" ]]; then
        echo "Master running (pid=1)" >&2
        exit 0
      fi
      echo "Control socket connect($path): No such file or directory" >&2
      exit 255
      ;;
  esac
done
if [[ ! -e "$path" ]]; then
  echo "Connection closed by UNKNOWN port 65535" >&2
  exit 255
fi
echo "Welcome to box"
exec env -u MACTERM_STATE_DIR HOME="$HOST_HOME" MACTERM_RUNTIME_DIR="$HOST_RT" /bin/sh -c "${@: -1}"
