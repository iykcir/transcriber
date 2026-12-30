#!/bin/bash
# Packs mac/dist/Transcriber.app into mac/dist/Transcriber-<version>.dmg, next to an
# Applications link so it installs by drag and drop, as 1.x's DMG did. Run bundle.sh first.
set -euo pipefail

MAC_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP="$MAC_DIR/dist/Transcriber.app"
VERSION="$(tr -d '[:space:]' < "$MAC_DIR/VERSION")"
DMG="$MAC_DIR/dist/Transcriber-$VERSION.dmg"

if [ -z "$VERSION" ]; then
  echo "error: mac/VERSION is empty." >&2
  exit 1
fi
if [ ! -d "$APP" ]; then
  echo "error: mac/dist/Transcriber.app is missing. Run mac/scripts/bundle.sh first." >&2
  exit 1
fi
BUNDLE_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
if [ "$BUNDLE_VERSION" != "$VERSION" ]; then
  echo "error: Transcriber.app is version $BUNDLE_VERSION but mac/VERSION says $VERSION. Run mac/scripts/bundle.sh again." >&2
  exit 1
fi

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Transcriber.app"
ln -s /Applications "$STAGE/Applications"

# hdiutil refuses to overwrite an existing image.
rm -f "$DMG"
hdiutil create -volname "Transcriber $VERSION" -srcfolder "$STAGE" -format ULFO "$DMG"

echo "Built $DMG"
