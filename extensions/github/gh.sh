#!/bin/sh
# Runs gh with the arguments that it gets. When gh needs a login, it exits
# with 4 and prints two lines. The palette then shows one short line.
#
# With --card first, a folder that has no GitHub repository gives one short
# line, which the card shows as its error. gh says so in one of two lines
# (no remote, or no remote on a GitHub host). gh api puts the field that
# needs the repository before the line.
card=false
if [ "${1-}" = --card ]; then
  card=true
  shift
fi
{ errors=$(gh "$@" 2>&1 >&3 3>&-); status=$?; } 3>&1
if [ "$status" -eq 4 ]; then
  echo "Not logged in to GitHub. Run gh auth login in a terminal." >&2
elif [ "$card" = true ] && printf '%s\n' "$errors" | grep -qE '^(error parsing "(owner|name)" value: )?(no git remotes found|none of the git remotes configured for this repository point to a known GitHub host)'; then
  echo "Not a GitHub repository" >&2
elif [ -n "$errors" ]; then
  printf '%s\n' "$errors" >&2
fi
exit "$status"
