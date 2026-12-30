#!/bin/bash
# Release build → mac/dist/Transcriber.app, with whisper-cli and ffmpeg in
# Contents/Helpers, signed ad hoc with the hardened runtime.
set -euo pipefail

MAC_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ROOT_DIR="$(dirname "$MAC_DIR")"
APP="$MAC_DIR/dist/Transcriber.app"
ENTITLEMENTS="$MAC_DIR/Transcriber.entitlements"
VERSION="$(tr -d '[:space:]' < "$MAC_DIR/VERSION")"

for tool in whisper-cli ffmpeg; do
  if [ ! -x "$MAC_DIR/vendor/bin/$tool" ]; then
    echo "error: mac/vendor/bin/$tool is missing. Run mac/scripts/vendor.sh first." >&2
    exit 1
  fi
done

swift build -c release --arch arm64 --package-path "$MAC_DIR"
BIN_DIR="$(swift build -c release --arch arm64 --package-path "$MAC_DIR" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cp "$BIN_DIR/Transcriber" "$APP/Contents/MacOS/Transcriber"
cp "$MAC_DIR/vendor/bin/whisper-cli" "$MAC_DIR/vendor/bin/ffmpeg" "$APP/Contents/Helpers/"
cp "$ROOT_DIR/assets/icon.icns" "$APP/Contents/Resources/icon.icns"
sed "s/__VERSION__/$VERSION/g" "$MAC_DIR/Info.plist.template" > "$APP/Contents/Info.plist"
plutil -lint -s "$APP/Contents/Info.plist"

# Helpers first: the app's signature seals them.
sign() { codesign --force --options runtime --entitlements "$ENTITLEMENTS" -s - "$1"; }
sign "$APP/Contents/Helpers/whisper-cli"
sign "$APP/Contents/Helpers/ffmpeg"
sign "$APP"

echo "Built $APP ($VERSION)"
