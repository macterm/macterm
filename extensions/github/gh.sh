#!/bin/sh
# Runs gh with the arguments that it gets. When gh needs a login, it exits
# with 4 and prints two lines. The palette then shows one short line.
{ errors=$(gh "$@" 2>&1 >&3 3>&-); status=$?; } 3>&1
if [ "$status" -eq 4 ]; then
  echo "Not logged in to GitHub. Run gh auth login in a terminal." >&2
elif [ -n "$errors" ]; then
  printf '%s\n' "$errors" >&2
fi
exit "$status"
