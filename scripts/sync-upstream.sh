#!/usr/bin/env bash
# Pull latest Telegram (TelegramMessenger/Telegram-iOS master) into the `upstream` mirror branch,
# then merge it into a sync branch off `main` for review.
set -euo pipefail

git diff --quiet && git diff --cached --quiet || { echo "Working tree is dirty; commit or stash first." >&2; exit 1; }

git fetch upstream master --tags
git fetch origin

# Fast-forward the clean mirror branch (never commit to it by hand).
git checkout upstream
git merge --ff-only upstream/master
git push origin upstream

VERSION=$(git log -1 --format=%s upstream | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' || git rev-parse --short upstream)
BRANCH="sync/telegram-${VERSION}"

git checkout -B "$BRANCH" origin/main
if git merge --no-ff upstream -m "Merge Telegram ${VERSION}"; then
  # Submodule URLs/commits may have changed upstream.
  git submodule sync --recursive
  git submodule update --init --recursive
  echo "Merged cleanly into $BRANCH. Build, test, then: git push -u origin $BRANCH && open a PR into main."
else
  echo "Conflicts in $BRANCH. Resolve them (check .gitmodules too), 'git commit', then 'git submodule update --init --recursive', push and open a PR into main." >&2
  exit 1
fi
