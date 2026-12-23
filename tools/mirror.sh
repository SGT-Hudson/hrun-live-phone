#!/usr/bin/env bash
# Publishes a snapshot of phone/ (this commit, tracked files only) to the public repo
# SGT-Hudson/hrun-live-phone, whose only job is to build the iPhone app on GitHub's Macs: GitHub
# builds public repos for free, and this account's private repos are blocked by billing.
#
#   phone/tools/mirror.sh            # from anywhere inside the hrun-live checkout
#
# What goes: `git archive HEAD:phone` (every file in git under phone/ is public from then on), plus
# .github/workflows/ios.yml from tools/mirror-ios.yml, minus the script that builds and signs the APK, which
# is for this machine. One commit per snapshot, no history of
# hrun-live. Commits are authored with GitHub's no-reply address, never a personal one. The mirror is deleted or made private after the race.
set -euo pipefail

REPO=SGT-Hudson/hrun-live-phone
AUTHOR_NAME=SGT-Hudson
AUTHOR_EMAIL=103969415+SGT-Hudson@users.noreply.github.com

top=$(git rev-parse --show-toplevel)
sha=$(git -C "$top" rev-parse --short HEAD)
if [ -n "$(git -C "$top" status --porcelain -- phone)" ]; then
  echo "phone/ tiene cambios sin commit: el espejo solo publica lo que está en un commit." >&2
  exit 1
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
gh repo clone "$REPO" "$work/repo" -- --quiet
find "$work/repo" -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
git -C "$top" archive "HEAD:phone" | tar -x -C "$work/repo"
rm "$work/repo/tools/build-apk.sh"
mkdir -p "$work/repo/.github/workflows"
cp "$top/phone/tools/mirror-ios.yml" "$work/repo/.github/workflows/ios.yml"

cd "$work/repo"
git add -A
if git diff --cached --quiet; then
  echo "Nada nuevo que publicar (hrun-live $sha)."
  exit 0
fi
git -c user.name="$AUTHOR_NAME" -c user.email="$AUTHOR_EMAIL" commit --quiet -m "build: hrun-live $sha"
git push --quiet origin HEAD:main
echo "Publicado hrun-live $sha en $REPO; la compilación arranca sola: gh run list -R $REPO"
