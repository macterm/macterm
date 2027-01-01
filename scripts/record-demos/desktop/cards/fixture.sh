#!/bin/sh
# The made-up project of the Project cards clip (desktop/08-project-cards.sh):
# one repository and the Claude Code sessions of it. The cards of the clip
# tell one story: the branch feature/webhook-retries is pull request #412
# (cards/gh-data/prs.json), whose check passes during the take (cards/bin/gh).
# The other branches are the other pull requests and the Claude sessions.
#
#   cards/fixture.sh <repository folder> <HOME of the copy>
#
# No real account, host or person: the names are made up, and the upstream is
# a bare repository next to the repository.
set -eu
repo=${1:?fixture.sh <repository folder> <home>}
home=${2:?fixture.sh <repository folder> <home>}

export GIT_AUTHOR_NAME="Mira Chen" GIT_AUTHOR_EMAIL="mira@example.com"
export GIT_COMMITTER_NAME="Mira Chen" GIT_COMMITTER_EMAIL="mira@example.com"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
rm -rf "$repo" "$repo.git"
mkdir -p "$repo"
git init -q -b main "$repo"
cd "$repo"
commit() { # <seconds ago> <file> <message>
  d=$(($(date +%s) - $1))
  mkdir -p "$(dirname "$2")"
  printf '%s\n' "$3" >>"$2"
  git add "$2"
  GIT_AUTHOR_DATE="@$d" GIT_COMMITTER_DATE="@$d" git commit -q -m "$3"
}
commit 2592000 README.md "Start the API"
commit 1900000 src/server.go "Serve the health check"
commit 1200000 src/orders.go "List orders"
git clone -q --bare "$repo" "$repo.git"
git remote add origin "$repo.git"
# Enough branches to fill a Large Branches card.
for b in "release/1.14:900000" "feature/csv-export:540000" "feature/billing-migration:420000" \
  "fix/login-redirect:259200" "chore/go-1.24:180000" "feature/rate-limits:72000" \
  "feature/audit-log:36000" "fix/flaky-orders-test:14400" "feature/webhook-retries:10800"; do
  name=${b%%:*} age=${b##*:}
  git switch -q -c "$name" main
  commit "$age" "src/$(echo "$name" | tr / -).go" "Work on $name"
done
git push -q origin --all
git fetch -q origin
git switch -q main
commit 7200 src/orders.go "Page the order list"
git push -q origin main
for b in $(git for-each-ref --format='%(refname:lstrip=2)' refs/heads); do
  git branch -q -u "origin/$b" "$b"
done
# The branch of the clip: one commit that is not pushed, and two changed
# files.
git switch -q feature/webhook-retries
commit 1800 src/webhooks.go "Back off between retries"
printf 'changed\n' >>src/server.go
printf 'changed\n' >>src/orders.go

# The Claude Code sessions of the project, newest last.
dir=$home/.claude/projects/$(printf %s "$repo" | sed 's/[^A-Za-z0-9]/-/g')
rm -rf "$dir"
mkdir -p "$dir"
n=0
for s in "Review the billing migration|main|600000" \
  "Plan the CSV export|feature/csv-export|260000" \
  "Explain the rate limiter|feature/rate-limits|90000" \
  "Fix the flaky orders test|main|7200" \
  "Add retries to webhook delivery|feature/webhook-retries|600"; do
  n=$((n + 1))
  title=${s%%|*} rest=${s#*|} branch=${rest%%|*} age=${rest##*|}
  f="$dir/0f3c9a1e-5b7d-4e2a-9c8f-00000000000$n.jsonl"
  printf '{"type":"user","gitBranch":"%s","message":{"role":"user","content":"made-up"}}\n{"type":"ai-title","aiTitle":"%s"}\n' \
    "$branch" "$title" >"$f"
  touch -t "$(date -r $(($(date +%s) - age)) +%Y%m%d%H%M.%S)" "$f"
done
