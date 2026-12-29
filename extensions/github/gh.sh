#!/bin/sh
# Runs gh with the arguments that it gets. When gh needs a login, it exits
# with 4 and prints two lines. The palette then shows one short line.
#
# With --card first, the usual errors give one short line, which a small card
# shows whole:
# - No login, and a login that GitHub refuses (HTTP 401).
# - No connection. gh gives a failed request as Post "https://...": <reason>.
# - A folder that has no GitHub repository. gh says so in one of two lines
#   (no remote, or no remote on a GitHub host). gh api starts the line with
#   error parsing "owner" value:.
card=false
if [ "${1-}" = --card ]; then
  card=true
  shift
fi
has() { printf '%s\n' "$errors" | grep -qE "$1"; }
{ errors=$(gh "$@" 2>&1 >&3 3>&-); status=$?; } 3>&1
if [ "$status" -eq 4 ] && [ "$card" = true ]; then
  echo "Not logged in to GitHub. Run gh auth login" >&2
elif [ "$status" -eq 4 ]; then
  echo "Not logged in to GitHub. Run gh auth login in a terminal." >&2
elif [ "$card" = true ] && has '^(error parsing "owner" value: )?(no git remotes found|none of the git remotes configured for this repository point to a known GitHub host)'; then
  echo "Not a GitHub repository" >&2
elif [ "$card" = true ] && has 'HTTP 401'; then
  echo "GitHub refused the login. Run gh auth login" >&2
elif [ "$card" = true ] && has '^(error connecting to |(Get|Post) "https?://)'; then
  echo "Cannot connect to GitHub" >&2
elif [ -n "$errors" ]; then
  printf '%s\n' "$errors" >&2
fi
exit "$status"
