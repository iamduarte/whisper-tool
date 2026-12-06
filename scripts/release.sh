#!/usr/bin/env bash
# Starts a release: sets the version in App/Info.plist, commits, tags
# v<version> and pushes. The tag starts .github/workflows/release.yml, which
# builds, signs and publishes the app on GitHub Releases.
#
#   scripts/release.sh 0.2.0
#
# Run from an up-to-date, clean master. Works on macOS and Linux.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

VERSION="${1:-}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "usage: scripts/release.sh <major.minor.patch>, e.g. 0.2.0" >&2; exit 2; }
TAG="v$VERSION"
PLIST="App/Info.plist"

BRANCH="$(git rev-parse --abbrev-ref HEAD)"
[[ "$BRANCH" == "master" ]] || { echo "Release from master (you're on $BRANCH)." >&2; exit 1; }
[[ -z "$(git status --porcelain)" ]] || { echo "Commit or stash your changes first." >&2; exit 1; }
git fetch --quiet origin master --tags
[[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/master)" ]] \
  || { echo "master isn't in sync with origin/master. Pull or push first." >&2; exit 1; }
! git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || { echo "$TAG already exists." >&2; exit 1; }

# The value line follows its key line in Info.plist. perl -0 edits the same
# way on macOS and Linux (sed -i doesn't).
current_build="$(perl -0ne 'print $1 if /<key>CFBundleVersion<\/key>\s*<string>(\d+)<\/string>/' "$PLIST")"
[[ -n "$current_build" ]] || { echo "Couldn't read CFBundleVersion from $PLIST." >&2; exit 1; }
build=$((current_build + 1))
perl -0pi -e "s|(<key>CFBundleShortVersionString</key>\\s*<string>)[^<]*(</string>)|\${1}$VERSION\${2}|" "$PLIST"
perl -0pi -e "s|(<key>CFBundleVersion</key>\\s*<string>)[^<]*(</string>)|\${1}$build\${2}|" "$PLIST"
grep -q "<string>$VERSION</string>" "$PLIST" || { echo "Couldn't set the version in $PLIST." >&2; exit 1; }

git commit --quiet -m "Release $VERSION" -- "$PLIST"
git tag -a "$TAG" -m "Whisper Tool $VERSION"
git push --quiet origin master "$TAG"

REPO_URL="$(git remote get-url origin | sed -E 's#^git@github.com:#https://github.com/#; s#\.git$##')"
echo "Pushed $TAG (build $build). GitHub is building and publishing it:"
echo "  $REPO_URL/actions"
echo "When it's done: $REPO_URL/releases/tag/$TAG"
