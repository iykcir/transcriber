#!/bin/bash
# Builds the app bundle, then opens it.
set -euo pipefail

MAC_DIR="$(cd "$(dirname "$0")/.." && pwd)"
"$MAC_DIR/scripts/bundle.sh"
open "$MAC_DIR/dist/Transcriber.app"
