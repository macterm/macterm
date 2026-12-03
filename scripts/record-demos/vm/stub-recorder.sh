#!/bin/sh
# stub-recorder.sh: stands in for `screencapture -v -V <seconds> <out.mov>` in
# a test of lib.sh, before the guest has the Screen Recording grant.
# It writes /tmp/stub.mov (00-stub.sh copies it there) to <out.mov>, then
# runs until <seconds> pass or SIGINT comes, as screencapture does.
[ "$1" = -v ] && [ "$2" = -V ] || { echo "stub-recorder: usage: -v -V <seconds> <out.mov>" >&2; exit 2; }
trap 'exit 0' INT
cp /tmp/stub.mov "$4" || exit 1
sleep "$3" &
wait
