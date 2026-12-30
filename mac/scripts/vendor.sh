#!/bin/bash
# Builds whisper-cli and fetches ffmpeg into mac/vendor/bin (git-ignored).
# Idempotent: a binary that already exists is skipped.
set -euo pipefail

MAC_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR="$MAC_DIR/vendor"
BIN="$VENDOR/bin"

WHISPER_TAG="v1.9.1"
WHISPER_REPO="https://github.com/ggml-org/whisper.cpp"
FFMPEG_URL="https://github.com/eugeneware/ffmpeg-static/releases/download/b6.1.1/ffmpeg-darwin-arm64.gz"
# SHA-256 of the gunzipped binary; identical to node_modules/ffmpeg-static/ffmpeg used by the Electron app.
FFMPEG_SHA256="a90e3db6a3fd35f6074b013f948b1aa45b31c6375489d39e572bea3f18336584"

mkdir -p "$BIN"

if [ ! -x "$BIN/whisper-cli" ]; then
  if [ ! -d "$VENDOR/whisper.cpp" ]; then
    git clone --depth 1 --branch "$WHISPER_TAG" "$WHISPER_REPO" "$VENDOR/whisper.cpp"
  fi
  (
    cd "$VENDOR/whisper.cpp"
    cmake -B build -DBUILD_SHARED_LIBS=OFF -DGGML_METAL_EMBED_LIBRARY=ON -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0
    cmake --build build --config Release -j
  )
  cp "$VENDOR/whisper.cpp/build/bin/whisper-cli" "$BIN/whisper-cli"
else
  echo "whisper-cli already present, skipping"
fi

if [ ! -x "$BIN/ffmpeg" ]; then
  tmp="$BIN/ffmpeg.download.gz"
  curl -fsSL --retry 3 -o "$tmp" "$FFMPEG_URL"
  gunzip -c "$tmp" > "$BIN/ffmpeg"
  rm -f "$tmp"
  actual="$(shasum -a 256 "$BIN/ffmpeg" | awk '{print $1}')"
  if [ "$actual" != "$FFMPEG_SHA256" ]; then
    rm -f "$BIN/ffmpeg"
    echo "ffmpeg SHA-256 mismatch: expected $FFMPEG_SHA256, got $actual" >&2
    exit 1
  fi
  chmod 755 "$BIN/ffmpeg"
else
  echo "ffmpeg already present, skipping"
fi
