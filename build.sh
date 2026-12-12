#!/bin/bash
set -eu -o pipefail
cd "$(dirname "$0")"
export MACOSX_DEPLOYMENT_TARGET=14.0
export AIR_MODULES="${AIR_MODULES:-node_modules}"
if [ ! -x "$AIR_MODULES/.bin/esbuild" ]; then npm ci --no-audit --no-fund; fi
out="${1:-build}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/AirControl.XXXXXXXX")"
app="$scratch/AirControl.app"
resources="$app/Contents/Resources"
mkdir -p "$resources" "$app/Contents/MacOS" "$scratch/App.iconset"
bash bundle.sh "$resources/Site"
cp Host/Info.plist "$app/Contents/Info.plist"
xcrun swift Design/Icon.swift "$scratch/App.iconset"
iconutil -c icns "$scratch/App.iconset" -o "$resources/AirControl.icns"
archs="${AIR_ARCHS:-$(uname -m)}"
slices=()
for arch in $archs; do
  case "$arch" in
    arm64|x86_64) ;;
    *) echo "Unsupported architecture $arch" >&2; exit 1 ;;
  esac
  xcrun swiftc -O -swift-version 5 -target "$arch-apple-macosx14.0" -module-name AirControl Host/*.swift -o "$scratch/$arch"
  slices+=("$scratch/$arch")
done
xcrun lipo -create "${slices[@]}" -output "$app/Contents/MacOS/AirControl"
if [ -n "${SIGN_IDENTITY:-}" ]; then
  codesign --force --sign "$SIGN_IDENTITY" --options runtime --timestamp "$app"
else
  codesign --force --sign - --options runtime --timestamp=none "$app"
fi
codesign --verify --strict --deep "$app"
if [ -e "$out/AirControl.app" ]; then
    echo "Moving the previous build to $scratch/Previous.app"
    mv "$out/AirControl.app" "$scratch/Previous.app"
fi
mv "$app" "$out/AirControl.app"
echo "Built $out/AirControl.app"
