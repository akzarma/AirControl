#!/bin/bash
set -eu -o pipefail
# Input-only AudioServerPlugIn. Distribution builds may sign the installer
# with a Developer ID Installer identity separate from the application.
cd "$(dirname "$0")"
out="$1"
scratch="$2"
identity="$3"
timestamp="$4"
shift 4
mkdir -p "$scratch" "$out"
revision=47f688ed6bb637ab8b7f4b36864734b2b1f69b6b
sha=6ea01e80b4413881e47975b5bff3dba03deb8b841b077c222c7b54cdc5dcd5d2
cache="${AIRCONTROL_BUILD_CACHE:-$HOME/Library/Caches/AirControlBuild}"
archive="$cache/libaspl-$revision.tar.gz"
mkdir -p "$cache"
if ! test -s "$archive"; then
  curl -fLSs --retry 3 --max-time 75 "https://codeload.github.com/gavv/libASPL/tar.gz/$revision" -o "$scratch/source.tar.gz"
  test "$(shasum -a 256 "$scratch/source.tar.gz" | cut -d' ' -f1)" = "$sha"
  cp "$scratch/source.tar.gz" "$archive"
fi
test "$(shasum -a 256 "$archive" | cut -d' ' -f1)" = "$sha"
lib="$scratch/libaspl"
plugin="$scratch/root/AirControlMic.driver"
mkdir -p "$plugin/Contents/MacOS" "$lib"
tar -xzf "$archive" --strip-components=1 -C "$lib"
cat "$lib"/LICENSE* > "$out/PhoneMic-Licenses.txt"
cp Info.plist "$plugin/Contents/"
archs=()
for arch in "$@"; do archs+=(-arch "$arch"); done
compiler="$(xcrun --find clang++)"
export compiler lib scratch SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
printf '%s\0' "$lib"/src/*.cpp "$PWD/PhoneMic.cpp" | xargs -0 -n 1 -P 4 bash -c '
  file="${!#}"
  "$compiler" -std=c++17 -mmacosx-version-min=14.0 -fvisibility=hidden -Wno-reorder-init-list \
    -O2 -I"$lib/include" "${@:1:$#-1}" -c "$file" -o "$scratch/$(basename "$file").o"
' -- "${archs[@]}"
"$compiler" -bundle -mmacosx-version-min=14.0 "${archs[@]}" -framework CoreFoundation -framework CoreAudio \
  "$scratch"/*.o -o "$plugin/Contents/MacOS/AirControlMic"
codesign --force --sign "$identity" --options runtime "$timestamp" "$plugin"
codesign --verify --strict --all-architectures "$plugin"
sign=()
if [ -n "${INSTALLER_IDENTITY:-}" ]; then sign+=(--sign "$INSTALLER_IDENTITY" --timestamp); fi
pkgbuild --root "$scratch/root" --identifier app.aircontrol.skydive.driver.pkg --version 1.0 \
  --ownership recommended --install-location /Library/Audio/Plug-Ins/HAL \
  ${sign[@]+"${sign[@]}"} "$out/AirControlMic.pkg"
