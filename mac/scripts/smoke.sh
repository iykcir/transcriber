#!/bin/bash
# Launches the bundled app against a throwaway data dir and fails unless it shows a window:
# a layer-0 window owned by the process with a non-zero size. Then captures it as a PNG.
# Usage: scripts/smoke.sh [datadir] [out.png]
set -u
cd "$(dirname "$0")/.."
APP=${APP:-dist/Transcriber.app/Contents/MacOS/Transcriber}
DATA=${1:-$(mktemp -d)}
OUT=${2:-$(mktemp -d)/window.png}
HELPER=$(mktemp -d)/win.swift
cat > "$HELPER" <<'SWIFT'
import CoreGraphics
import Foundation
let pid = Int32(CommandLine.arguments[1])!
let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
for w in list where (w[kCGWindowOwnerPID as String] as? Int32) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
    let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
    if (b["Width"] ?? 0) > 0 && (b["Height"] ?? 0) > 0 {
        print(w[kCGWindowNumber as String] as? Int ?? 0, Int(b["Width"]!), Int(b["Height"]!))
        exit(0)
    }
}
exit(1)
SWIFT
TRANSCRIBER_DATA_DIR="$DATA" "$APP" ${APP_ARGS:-} >/dev/null 2>&1 &
PID=$!
trap 'kill $PID 2>/dev/null' EXIT
FOUND=""
for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do
  sleep 1
  kill -0 $PID 2>/dev/null || { echo "FAIL: process exited"; exit 1; }
  FOUND=$(swift "$HELPER" $PID 2>/dev/null) && break
  FOUND=""
done
[ -n "$FOUND" ] || { echo "FAIL: no layer-0 window with non-zero size after 12 s (pid $PID)"; exit 1; }
set -- $FOUND
echo "OK: window $1 ${2}x${3}"
screencapture -x -o -l "$1" "$OUT" 2>/dev/null && echo "captured $OUT" || echo "screencapture unavailable"
