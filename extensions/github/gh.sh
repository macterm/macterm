#!/bin/sh
# Runs gh with the arguments that it gets. When gh needs a login, it exits
# with 4 and prints two lines. The palette then shows one short line.
#
# With --card first, each likely error gives one short line, which a small
# card shows whole (short). Any other error stays as gh gives it.
card=false
if [ "${1-}" = --card ]; then
  card=true
  shift
fi

# The short line for the error of gh, or nothing for an error that it does
# not know. gh pr list and gh issue list start a line of GitHub with
# "GraphQL: ", and gh api with "gh: ".
short() {
  if has '^(error parsing "owner" value: )?(no git remotes found|none of the git remotes configured for this repository point to a known GitHub host)'; then
    echo "Not a GitHub repository"
  elif has '^(error connecting to |(Get|Post) "https?://)'; then
    # A failed request is: Post "https://...": <reason>
    echo "Cannot connect to GitHub"
  elif has 'HTTP 401'; then
    echo "GitHub refused the login. Run gh auth login"
  elif has 'Could not resolve to a Repository'; then
    # Also a private repository that the login cannot see.
    echo "Repository not found"
  elif has 'repository has disabled issues'; then
    echo "Issues are turned off"
  elif has '[Rr]ate limit'; then
    # Before HTTP 403, which GitHub can also give for it.
    echo "GitHub rate limit reached. Try again later"
  elif has 'SAML enforcement|access restrictions|not accessible by|HTTP 403'; then
    echo "No access to this repository"
  elif has 'HTTP 5[0-9][0-9]|Something went wrong while executing your query'; then
    echo "GitHub has a problem. Try again later"
  fi
}
has() { printf '%s\n' "$errors" | grep -qE "$1"; }

{ errors=$(gh "$@" 2>&1 >&3 3>&-); status=$?; } 3>&1
if [ "$status" -eq 4 ] && [ "$card" = true ]; then
  echo "Not logged in to GitHub. Run gh auth login" >&2
elif [ "$status" -eq 4 ]; then
  echo "Not logged in to GitHub. Run gh auth login in a terminal." >&2
elif [ -n "$errors" ]; then
  line=
  [ "$card" = false ] || [ "$status" -eq 0 ] || line=$(short)
  printf '%s\n' "${line:-$errors}" >&2
fi
exit "$status"
