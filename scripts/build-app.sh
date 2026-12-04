#!/usr/bin/env bash
# Builds "Whisper Tool.app" (Apple Silicon, macOS 14+), ad-hoc signs it and
# zips it for sharing. Output goes to ./dist.
#
#   scripts/build-app.sh              # build dist/Whisper Tool.app + zip
#   scripts/build-app.sh --install    # also copy it to /Applications
#
# Needs Xcode or the Command Line Tools (xcode-select --install) and cmake.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

[[ "$(uname -s)" == "Darwin" ]] || { echo "build-app.sh must run on macOS." >&2; exit 1; }
[[ "$(uname -m)" == "arm64" ]] || { echo "Whisper Tool targets Apple Silicon only." >&2; exit 1; }

APP_NAME="Whisper Tool"
EXECUTABLE="WhisperTool"
DIST="$ROOT/dist"
APP="$DIST/$APP_NAME.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' App/Info.plist)"

echo "==> Building whisper.cpp (Metal)"
scripts/build-whisper.sh

echo "==> Building $EXECUTABLE (release)"
swift build -c release --product "$EXECUTABLE"
BIN_DIR="$(swift build -c release --show-bin-path)"

echo "==> Assembling $APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$EXECUTABLE" "$APP/Contents/MacOS/$EXECUTABLE"
cp App/Info.plist "$APP/Contents/Info.plist"
if [[ -f App/AppIcon.icns ]]; then
  cp App/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
  /usr/libexec/PlistBuddy -c 'Add :CFBundleIconFile string AppIcon' "$APP/Contents/Info.plist"
fi

echo "==> Ad-hoc signing"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --verbose=1 "$APP"

echo "==> Zipping"
ZIP="$DIST/WhisperTool-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

if [[ "${1:-}" == "--install" ]]; then
  echo "==> Installing to /Applications"
  pkill -x "$EXECUTABLE" 2>/dev/null || true
  rm -rf "/Applications/$APP_NAME.app"
  cp -R "$APP" "/Applications/"
  echo "Installed. Launch it from /Applications."
fi

echo
echo "Built: $APP"
echo "Share: $ZIP"
