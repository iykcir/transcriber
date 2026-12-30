#!/bin/bash
# Runs `swift test` from mac/. With only the Command Line Tools selected,
# adds the flags that let the compiler find Testing.framework.
set -euo pipefail
cd "$(dirname "$0")/.."

extra=()
if [ "$(xcode-select -p)" = "/Library/Developer/CommandLineTools" ]; then
  F=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
  extra=(-Xswiftc "-F$F" -Xlinker -rpath -Xlinker "$F")
fi

exec swift test ${extra[@]+"${extra[@]}"} "$@"
