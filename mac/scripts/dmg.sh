#!/bin/bash
# Packs mac/dist/Transcriber.app into mac/dist/Transcriber-<version>.dmg. Run bundle.sh first.
set -euo pipefail

MAC_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP="$MAC_DIR/dist/Transcriber.app"
VERSION="$(tr -d '[:space:]' < "$MAC_DIR/VERSION")"
DMG="$MAC_DIR/dist/Transcriber-$VERSION.dmg"

if [ ! -d "$APP" ]; then
  echo "error: mac/dist/Transcriber.app is missing. Run mac/scripts/bundle.sh first." >&2
  exit 1
fi

# hdiutil refuses to overwrite an existing image.
rm -f "$DMG"
hdiutil create -volname "Transcriber $VERSION" -srcfolder "$APP" -format ULFO "$DMG"

echo "Built $DMG"
