#!/bin/bash
# Launches the bundled app against a throwaway data dir and fails unless it shows a window:
# an on-screen layer-0 window owned by the process with a non-zero size. Captures it as a PNG.
# With --frame it also moves and resizes the window, quits gracefully, relaunches on the same
# data dir and fails unless the frame is restored.
# Usage: scripts/smoke.sh [--frame] [out.png]
# Env: APP=<binary> (default dist/Transcriber.app/Contents/MacOS/Transcriber).
# Only its own pid is ever signalled; never the bundle id (the Electron app shares it).
set -u
cd "$(dirname "$0")/.."
FRAME=0; [ "${1:-}" = "--frame" ] && { FRAME=1; shift; }
APP=${APP:-dist/Transcriber.app/Contents/MacOS/Transcriber}
WORK=$(mktemp -d)
DATA=$WORK/data; mkdir -p "$DATA"
OUT=${1:-$WORK/window.png}
PID=""
cleanup() { [ -n "$PID" ] && kill "$PID" 2>/dev/null; rm -rf "$WORK"; } # a caller-given out.png lives outside $WORK and stays
trap cleanup EXIT

cat > "$WORK/win.swift" <<'SWIFT'
import AppKit
import CoreGraphics
// win find <pid>   → "number width height x y" of an on-screen layer-0 window, exit 1 if none
// win quit <pid>   → asks that process to terminate gracefully
let args = CommandLine.arguments
let pid = Int32(args[2])!
if args[1] == "quit" {
    NSRunningApplication(processIdentifier: pid)?.terminate()
    exit(0)
}
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
for w in list where (w[kCGWindowOwnerPID as String] as? Int32) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
    let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
    if (b["Width"] ?? 0) > 0 && (b["Height"] ?? 0) > 0 {
        print(w[kCGWindowNumber as String] as? Int ?? 0, Int(b["Width"]!), Int(b["Height"]!), Int(b["X"] ?? 0), Int(b["Y"] ?? 0))
        exit(0)
    }
}
exit(1)
SWIFT
swiftc -O "$WORK/win.swift" -o "$WORK/win" 2>/dev/null || { echo "FAIL: could not compile helper"; exit 1; }

launch() {
  TRANSCRIBER_DATA_DIR="$DATA" "$APP" >/dev/null 2>&1 &
  PID=$!
  FOUND=""
  for _ in $(seq 1 40); do
    sleep 0.5
    kill -0 $PID 2>/dev/null || { echo "FAIL: process exited"; exit 1; }
    FOUND=$("$WORK/win" find $PID) && return 0
  done
  echo "FAIL: no on-screen layer-0 window with non-zero size after 20 s (pid $PID)"; exit 1
}

quit_gracefully() {
  "$WORK/win" quit $PID
  for _ in $(seq 1 20); do kill -0 $PID 2>/dev/null || { PID=""; return; }; sleep 0.5; done
  kill $PID 2>/dev/null; PID=""
}

launch
set -- $FOUND
echo "OK: window $1 ${2}x${3} at $4,$5"
sleep 1
screencapture -x -o -l "$1" "$OUT" 2>/dev/null && echo "captured $OUT" || echo "screencapture unavailable"

if [ $FRAME = 1 ]; then
  osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID) to tell window 1
    set position to {160, 140}
    set size to {800, 620}
  end tell" >/dev/null 2>&1 || echo "note: could not move the window (Accessibility?)"
  sleep 1
  BEFORE=$("$WORK/win" find $PID | cut -d' ' -f2-)
  quit_gracefully
  launch
  AFTER=$(echo "$FOUND" | cut -d' ' -f2-)
  case "$BEFORE" in *" 160 140") ;; *) echo "FAIL: the window was not moved to 160,140 (got: $BEFORE), so the check proves nothing"; exit 1;; esac
  echo "frame before quit: $BEFORE; after relaunch: $AFTER"
  [ "$BEFORE" = "$AFTER" ] || { echo "FAIL: window frame was not restored"; exit 1; }
  echo "OK: frame restored"
fi
quit_gracefully
