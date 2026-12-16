#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
testdir="$(mktemp -d "${TMPDIR:-/tmp}/PhoneMicTest.XXXXXXXX")"
if [ -n "${1:-}" ]; then
  package="$1"
else
  bash Tools/PhoneMic/build.sh "$testdir/pkg" "$testdir/build" - --timestamp=none "$(uname -m)"
  package="$testdir/pkg/AirControlMic.pkg"
fi
pkgutil --expand-full "$package" "$testdir/unpacked"
plugin="$(find "$testdir/unpacked" -name AirControlMic.driver -type d -print -quit)"
test -d "$plugin"
codesign --verify --strict --all-architectures "$plugin"
xcrun clang++ -std=c++17 Tests/PhoneMic.cpp -framework CoreFoundation -framework CoreAudio -o "$testdir/check"
"$testdir/check" "$plugin/Contents/MacOS/AirControlMic"
